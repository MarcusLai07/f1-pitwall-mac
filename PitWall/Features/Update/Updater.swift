import AppKit
import CryptoKit
import Observation
import Security

/// Updates from this repo's GitHub releases. A release is tagged vX.Y.Z and carries a zip of
/// PitWall.app (Scripts/release.sh makes both). Pit Wall looks for a newer one a few seconds after
/// launch and every few hours, and from Pit Wall → Check for Updates…; the header then shows an
/// Update button. Installing downloads the zip, checks it (GitHub's checksum, the version, and a
/// signature from the same developer team as this copy), swaps it in for this copy and relaunches.
@MainActor @Observable
final class Updater {
    static let shared = Updater()
    static let repo = "MarcusLai07/f1-pitwall-mac"

    struct Release: Equatable {
        var version: String
        var notes: String
        var page: URL
        var asset: URL
        /// "sha256:…", from GitHub
        var digest: String?
    }

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available
        case downloading(Double)
        case installing
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var release: Release?
    /// Opens the header's update popover (after Check for Updates… finds one)
    var presenting = false

    let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"

    private var started = false
    private var download: URLSessionDownloadTask?
    private var progress: NSKeyValueObservation?

    /// Where releases are read from: GitHub, or PITWALL_UPDATE_FEED (a file or URL in the same
    /// shape as GitHub's latest-release JSON) to try an update without publishing one
    private var feed: URL {
        if let custom = ProcessInfo.processInfo.environment["PITWALL_UPDATE_FEED"], let url = URL(string: custom) { return url }
        return URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!
    }

    /// Checks soon after launch, then every six hours. Not for runs that open a replay straight
    /// away (tools, tests): they'd spend GitHub's 60 requests an hour.
    func start() {
        guard !started else { return }
        started = true
        guard UserDefaults.standard.string(forKey: "PitWallReplay") == nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                await check(quietly: true)
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    private var busy: Bool {
        switch phase {
        case .checking, .downloading, .installing: true
        default: false
        }
    }

    /// `quietly` (the timed checks): only a newer release changes what's on screen
    func check(quietly: Bool) async {
        guard !busy else { return }
        if !quietly { phase = .checking }
        do {
            var request = URLRequest(url: feed, timeoutInterval: 20)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("PitWall/\(current)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            // 404: nothing published yet
            guard status == 200 || status == 404 else { throw Failure("GitHub answered \(status).") }
            let found = status == 404 ? nil : try Self.parse(data)
            if let found, Self.isNewer(found.version, than: current) {
                release = found
                phase = .available
                // For trying an update end to end with a test feed, without a click
                if ProcessInfo.processInfo.environment["PITWALL_UPDATE_FEED"] != nil,
                   ProcessInfo.processInfo.environment["PITWALL_UPDATE_INSTALL"] == "1" {
                    install()
                }
            } else {
                release = nil
                phase = quietly ? (phase == .available ? .idle : phase) : .upToDate
            }
        } catch {
            if !quietly { phase = .failed("Couldn't check for updates: \(error.localizedDescription)") }
        }
    }

    /// After Check for Updates… has said its piece
    func settle() {
        if phase == .upToDate || phase == .checking { phase = .idle }
        if case .failed = phase, release == nil { phase = .idle }
    }

    /// Downloads, checks and installs the release, then relaunches
    func install() {
        guard let release else { return }
        switch phase {
        case .downloading, .installing: return
        default: break
        }
        let app = Bundle.main.bundleURL
        if app.path.contains("/AppTranslocation/") {
            phase = .failed("Move Pit Wall into your Applications folder, open it from there, then update.")
            return
        }
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            phase = .failed("Pit Wall can't replace itself in \(app.deletingLastPathComponent().path). Download the new version from the release page instead.")
            return
        }
        phase = .downloading(0)
        let task = URLSession.shared.downloadTask(with: release.asset) { [weak self] file, response, error in
            // The file only lasts until this returns: move it somewhere of ours first
            var kept: URL?
            if let file, error == nil, (response as? HTTPURLResponse).map({ $0.statusCode == 200 }) ?? true {
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("PitWall-\(release.version)-\(UUID().uuidString).zip")
                if (try? FileManager.default.moveItem(at: file, to: dest)) != nil { kept = dest }
            }
            let message = error?.localizedDescription
            Task { @MainActor in
                guard let self else { return }
                self.progress = nil
                guard let kept else {
                    self.phase = .failed("The download didn't finish\(message.map { ": \($0)" } ?? ".")")
                    return
                }
                self.phase = .installing
                do {
                    try await Self.installZip(kept, release: release, replacing: app)
                    Self.relaunch(app)
                } catch {
                    self.phase = .failed(error.localizedDescription)
                }
                try? FileManager.default.removeItem(at: kept)
            }
        }
        progress = task.progress.observe(\.fractionCompleted) { [weak self] p, _ in
            let done = p.fractionCompleted
            Task { @MainActor in
                if case .downloading = self?.phase { self?.phase = .downloading(done) }
            }
        }
        download = task
        task.resume()
    }

    func dismissFailure() {
        if case .failed = phase { phase = release == nil ? .idle : .available }
    }

    // MARK: - Installing

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Checks the zip and swaps the app in it for `app`. The work runs off the main thread.
    private static func installZip(_ zip: URL, release: Release, replacing app: URL) async throws {
        let team = runningTeam()
        try await Task.detached(priority: .userInitiated) {
            if let digest = release.digest, digest.hasPrefix("sha256:") {
                let data = try Data(contentsOf: zip, options: .mappedIfSafe)
                let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard "sha256:\(sum)" == digest.lowercased() else { throw Failure("The download doesn't match GitHub's checksum.") }
            }
            // Unpacked next to the app, on the same disk, so the swap is a rename
            let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
            defer { try? FileManager.default.removeItem(at: work) }
            try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
            guard let new = try FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" }), let bundle = Bundle(url: new)
            else { throw Failure("The download has no app in it.") }
            guard bundle.bundleIdentifier == Bundle.main.bundleIdentifier else { throw Failure("The download is a different app.") }
            guard (bundle.infoDictionary?["CFBundleShortVersionString"] as? String) == release.version else {
                throw Failure("The download isn't version \(release.version).")
            }
            try checkSignature(new, team: team)
            _ = try FileManager.default.replaceItemAt(app, withItemAt: new)
        }.value
    }

    /// The developer team that signed this copy, if any
    private static func runningTeam() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// The new app must be intact and, when this copy has a team, signed by the same team
    nonisolated private static func checkSignature(_ app: URL, team: String?) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw Failure("The new version's signature can't be read.")
        }
        var requirement: SecRequirement?
        if let team {
            let text = "identifier \"\(Bundle.main.bundleIdentifier ?? "")\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
            guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else {
                throw Failure("The signature check couldn't be set up.")
            }
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw Failure("The new version isn't signed by Pit Wall's developer, so it wasn't installed.")
        }
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure("The download couldn't be unpacked.") }
    }

    /// Opens the new copy once this one has quit
    private static func relaunch(_ app: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // A test install (PITWALL_UPDATE_INSTALL) reopens in the background
        let open = ProcessInfo.processInfo.environment["PITWALL_UPDATE_INSTALL"] == "1" ? "/usr/bin/open -g" : "/usr/bin/open"
        process.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; \(open) \"$2\"", "sh", String(pid), app.path]
        try? process.run()
        NSApp.terminate(nil)
    }

    // MARK: - Releases

    /// GitHub's latest release: its tag, notes, page and zip
    nonisolated static func parse(_ data: Data) throws -> Release? {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
            let digest: String?
        }
        struct Payload: Decodable {
            let tag_name: String
            let body: String?
            let html_url: URL
            let draft: Bool?
            let prerelease: Bool?
            let assets: [Asset]
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard payload.draft != true, payload.prerelease != true,
              let zip = payload.assets.first(where: { $0.name.hasPrefix("PitWall") && $0.name.hasSuffix(".zip") })
        else { return nil }
        let version = payload.tag_name.hasPrefix("v") ? String(payload.tag_name.dropFirst()) : payload.tag_name
        return Release(version: version, notes: payload.body ?? "", page: payload.html_url, asset: zip.browser_download_url, digest: zip.digest)
    }

    /// 0.10.0 is newer than 0.9.2
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}
