import AppKit
import SwiftUI

/// Team radio clips up to the board's time, newest first: driver, track time and length, a play
/// button, and a transcript under each when transcripts are on. A port of the extension's
/// src/widgets/TeamRadio.tsx.
struct TeamRadioPanel: View {
    let store: PitwallStore

    var body: some View {
        let model = store.radio
        Panel("Team radio", accessory: { TranscriptSwitch(transcripts: model.transcripts) }) {
            RadioList(store: store, model: model, player: model.player, transcripts: model.transcripts)
        }
        .onDisappear { model.player.stop() }
    }
}

private struct RadioList: View {
    let store: PitwallStore
    let model: TeamRadioModel
    let player: RadioPlayer
    let transcripts: RadioTranscripts

    var body: some View {
        // The clips are the source's that's showing, and none while a replay loads
        let current = TeamRadioModel.Origin(source: store.source, session: store.session?.key)
        let clips = model.origin == current && store.status != .loading ? model.clips : []
        if clips.isEmpty {
            Text(emptyText)
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .padding()
        } else {
            let playing = player.playing
            let queued = transcripts.enabled ? Set(transcripts.queue) : []
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(clips) { clip in
                        let isPlaying = playing == clip.url
                        ClipRow(
                            clip: clip,
                            length: model.lengths[clip.url],
                            isPlaying: isPlaying,
                            cantPlay: player.failed.contains(clip.url),
                            line: transcripts.enabled ? line(clip.url, queued: queued) : nil,
                            progress: isPlaying ? player.progress : nil,
                            toggle: { player.toggle(clip.url) }
                        )
                        .equatable()
                        .onAppear { model.wantLength(clip.url) }
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private var emptyText: String {
        if store.source == .none { return "No session" }
        // F1's free feed has no radio
        if store.source == .live && store.feed?.withToken != true { return "Team radio comes with your F1 TV sign-in (Sessions → Sign in)" }
        return "No team radio yet"
    }

    private func line(_ url: URL, queued: Set<URL>) -> TranscriptLine {
        if let text = transcripts.texts[url] { return text.isEmpty ? .noSpeech : .text(text) }
        if transcripts.failed.contains(url) { return .failed }
        if transcripts.working == url { return .working }
        if queued.contains(url) { return .waiting }
        return .none
    }
}

/// What shows under a clip when transcripts are on
private enum TranscriptLine: Equatable {
    case none, text(String), noSpeech, failed, working, waiting

    var label: String? {
        switch self {
        case .none: nil
        case .text(let t): "“\(t)”"
        case .noSpeech: "No speech"
        case .failed: "Couldn't transcribe"
        case .working: "Transcribing…"
        case .waiting: "Waiting to transcribe"
        }
    }
}

private struct ClipRow: View, Equatable {
    let clip: RadioClip
    let length: Double?
    let isPlaying: Bool
    let cantPlay: Bool
    let line: TranscriptLine?
    let progress: RadioPlayer.Progress?
    let toggle: () -> Void

    static func == (a: ClipRow, b: ClipRow) -> Bool {
        a.clip == b.clip && a.length == b.length && a.isPlaying == b.isPlaying && a.cantPlay == b.cantPlay
            && a.line == b.line && a.progress == b.progress
    }

    private static let new = Color(hex: "38bdf8")

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button(action: toggle) {
                    Image(systemName: cantPlay ? "xmark" : isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(cantPlay ? Color(hex: "52525b") : isPlaying ? .white : Color(hex: "e4e4e7"))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(cantPlay ? Color(hex: "18181b") : isPlaying ? Theme.red : Theme.border))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(cantPlay)
                .help(cantPlay ? "Couldn't load this clip" : isPlaying ? "Pause radio" : "Play radio")

                DriverBadge(tla: clip.tla, colorHex: clip.colorHex, size: 11)
                    .frame(width: 40, alignment: .leading)
                Text(clip.time)
                    .font(.timing(12, weight: .regular))
                    .foregroundStyle(Theme.muted)
                if let length {
                    Text(Self.length(length))
                        .font(.timing(11, weight: .regular))
                        .foregroundStyle(Theme.dim)
                        .help("Length")
                }
                Spacer(minLength: 0)
                if clip.isNew {
                    Circle().fill(Self.new).frame(width: 8, height: 8).help("New")
                }
            }
            if let label = line?.label {
                let quoted: Bool = { if case .text = line { return true } else { return false } }()
                Text(label)
                    .font(.system(size: 12.5))
                    .italic(!quoted)
                    .foregroundStyle(quoted ? Color(hex: "f4f4f5") : Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 32)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isPlaying ? Theme.border.opacity(0.6) : .clear)
        .overlay(alignment: .bottom) {
            if let progress {
                ClipProgressBar(progress: progress).frame(height: 2)
            } else {
                Theme.border.opacity(0.5).frame(height: 1)
            }
        }
    }

    /// 14.2 → "0:14"
    static func length(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// The transcripts switch and what transcription is up to, in the panel's header
private struct TranscriptSwitch: View {
    let transcripts: RadioTranscripts

    var body: some View {
        HStack(spacing: 8) {
            if let status {
                Text(status.text)
                    .font(.system(size: 10.5))
                    .foregroundStyle(status.isError ? Color(hex: "f87171") : Theme.dim)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(status.tip)
            }
            Toggle("Transcripts", isOn: Binding(get: { transcripts.enabled }, set: { transcripts.setEnabled($0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.muted)
                .help("Transcribes radio on this Mac with Apple's speech recognition. The speech model downloads once.")
        }
    }

    private var status: (text: String, tip: String, isError: Bool)? {
        switch transcripts.status {
        case .off:
            return nil
        case .preparing(let fraction):
            guard let fraction else { return ("Loading speech model", "", false) }
            return ("Downloading speech model · \(Int(fraction * 100))%", "", false)
        case .ready:
            let pending = transcripts.pending
            return (pending > 0 ? "\(pending) to go" : "Up to date", "", false)
        case .denied:
            return ("Speech recognition is off", "Allow Pit Wall in System Settings → Privacy & Security → Speech Recognition, then switch transcripts off and on.", true)
        case .unavailable:
            return ("Not available on this Mac", "This Mac has no on-device speech recognition for English.", true)
        case .failed(let error):
            return ("Speech model failed to load", error, true)
        }
    }
}

/// The playing clip's progress: a line Core Animation draws and moves on its own, so playback
/// never redraws SwiftUI. It's told only where playback stood at its last event.
private struct ClipProgressBar: NSViewRepresentable {
    let progress: RadioPlayer.Progress

    func makeNSView(context: Context) -> ProgressLineView { ProgressLineView() }

    func updateNSView(_ view: ProgressLineView, context: Context) {
        view.progress = progress
    }
}

private final class ProgressLineView: NSView {
    var progress: RadioPlayer.Progress? {
        didSet { if progress != oldValue { restart() } }
    }

    private let fill = CALayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(Theme.border).cgColor
        fill.backgroundColor = NSColor(Theme.red).cgColor
        fill.anchorPoint = .zero
        layer?.addSublayer(fill)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        restart()
    }

    /// Puts the line where playback is now and, while it plays, runs it to the end in the clip's time
    private func restart() {
        guard let progress else { return }
        let width = bounds.width
        let now = CACurrentMediaTime()
        let fraction = progress.fraction(at: now)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.removeAllAnimations()
        fill.frame = CGRect(x: 0, y: 0, width: width * fraction, height: bounds.height)
        CATransaction.commit()
        guard progress.running, let duration = progress.duration, fraction < 1 else { return }
        let run = CABasicAnimation(keyPath: "bounds.size.width")
        run.fromValue = width * fraction
        run.toValue = width
        run.duration = (1 - fraction) * duration
        run.fillMode = .forwards
        run.isRemovedOnCompletion = false
        fill.add(run, forKey: "progress")
    }
}
