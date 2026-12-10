import AVFoundation
import Foundation
import Speech

/// Transcribes team radio clips on this Mac, in English: Apple's SpeechAnalyzer where there is one
/// (macOS 26 and later), otherwise SFSpeechRecognizer held to on-device recognition. Nothing is sent
/// anywhere. Takes the extension's Whisper worker's place (src/radio/transcribe.worker.ts).
actor RadioSpeech {
    enum Failure: LocalizedError {
        case denied
        case unavailable
        case clip(Int)

        var errorDescription: String? {
            switch self {
            case .denied: "Speech recognition isn't allowed for Pit Wall"
            case .unavailable: "On-device speech recognition isn't available on this Mac"
            case .clip(let code): "The clip didn't load (\(code))"
            }
        }
    }

    /// Team radio is mostly British English; US English where that's all there is
    private static let locales = [Locale(identifier: "en_GB"), Locale(identifier: "en_US")]

    private let locale: Locale
    private let usesAnalyzer: Bool
    private let recognizer: SFSpeechRecognizer?
    private let net: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    private init(locale: Locale, usesAnalyzer: Bool, recognizer: SFSpeechRecognizer?) {
        self.locale = locale
        self.usesAnalyzer = usesAnalyzer
        self.recognizer = recognizer
    }

    /// Gets speech recognition ready: on macOS 26, downloads the speech model if it isn't on this
    /// Mac yet (`progress` gets 0...1); before that, asks for permission to use speech recognition.
    static func make(progress: @escaping @Sendable (Double) -> Void) async throws -> RadioSpeech {
        if #available(macOS 26, *), SpeechTranscriber.isAvailable {
            var found: Locale?
            for l in locales where found == nil { found = await SpeechTranscriber.supportedLocale(equivalentTo: l) }
            if let locale = found {
                try await installModel(locale, progress: progress)
                return RadioSpeech(locale: locale, usesAnalyzer: true, recognizer: nil)
            }
        }
        try await authorize()
        for l in locales {
            if let r = SFSpeechRecognizer(locale: l), r.supportsOnDeviceRecognition {
                return RadioSpeech(locale: l, usesAnalyzer: false, recognizer: r)
            }
        }
        throw Failure.unavailable
    }

    @available(macOS 26, *)
    private static func installModel(_ locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        let module = SpeechTranscriber(locale: locale, preset: .transcription)
        switch await AssetInventory.status(forModules: [module]) {
        case .installed:
            return
        case .unsupported:
            throw Failure.unavailable
        default:
            break
        }
        if await !AssetInventory.reservedLocales.contains(where: { $0.identifier == locale.identifier }) {
            _ = try? await AssetInventory.reserve(locale: locale)
        }
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else { return }
        let watch = request.progress.observe(\.fractionCompleted) { p, _ in progress(p.fractionCompleted) }
        defer { watch.invalidate() }
        try await request.downloadAndInstall()
    }

    /// Asks once for permission to use speech recognition (the system shows its dialog)
    private static func authorize() async throws {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return
        case .notDetermined:
            let status = await withCheckedContinuation { done in
                SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) }
            }
            guard status == .authorized else { throw Failure.denied }
        default:
            throw Failure.denied
        }
    }

    // MARK: Transcribing

    /// A clip's words ("" if there's no speech in it)
    func transcribe(_ clip: URL) async throws -> String {
        let file = try await download(clip)
        defer { try? FileManager.default.removeItem(at: file) }
        if usesAnalyzer, #available(macOS 26, *) {
            do {
                return try await analyze(file)
            } catch {
                // In case SpeechAnalyzer wants the speech recognition permission after all: ask once
                // (it's asked for only after transcripts were switched on), and try again
                switch SFSpeechRecognizer.authorizationStatus() {
                case .notDetermined:
                    try await Self.authorize()
                    return try await analyze(file)
                case .denied, .restricted:
                    throw Failure.denied
                default:
                    throw error
                }
            }
        }
        return try await recognize(file)
    }

    /// The clip, saved to a temporary file (both speech APIs read files)
    private func download(_ clip: URL) async throws -> URL {
        let (data, response) = try await net.data(from: clip)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, !data.isEmpty else { throw Failure.clip(code) }
        let ext = clip.pathExtension.isEmpty ? "mp3" : clip.pathExtension
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("radio-\(UUID().uuidString).\(ext)")
        try data.write(to: file)
        return file
    }

    @available(macOS 26, *)
    private func analyze(_ file: URL) async throws -> String {
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        // The model stays loaded for a while between clips
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .utility, modelRetention: .lingering))
        let words = Task { () throws -> String in
            var parts: [String] = []
            for try await result in transcriber.results where result.isFinal {
                parts.append(String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return parts.filter { !$0.isEmpty }.joined(separator: " ")
        }
        do {
            let audio = try AVAudioFile(forReading: file)
            if let end = try await analyzer.analyzeSequence(from: audio) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            words.cancel()
            throw error
        }
        return Self.clean(try await words.value)
    }

    private func recognize(_ file: URL) async throws -> String {
        guard let recognizer, recognizer.isAvailable else { throw Failure.unavailable }
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let once = Once()
        var task: SFSpeechRecognitionTask?
        let text: String = try await withCheckedThrowingContinuation { done in
            task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    if once.claim() { done.resume(returning: result.bestTranscription.formattedString) }
                } else if let error {
                    guard once.claim() else { return }
                    // "No speech detected"
                    let ns = error as NSError
                    if ns.domain == "kAFAssistantErrorDomain" && ns.code == 1110 {
                        done.resume(returning: "")
                    } else {
                        done.resume(throwing: error)
                    }
                }
            }
        }
        // Kept until it has answered
        withExtendedLifetime(task) {}
        return Self.clean(text)
    }

    /// Nothing but punctuation counts as no speech
    private static func clean(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) ? t : ""
    }
}

/// Lets a callback that can fire more than once resume its continuation only the first time
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
