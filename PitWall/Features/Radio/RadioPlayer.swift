import AVFoundation
import Foundation
import Observation
import QuartzCore

/// Plays team radio, one clip at a time, streamed from its URL. SwiftUI hears about play, pause,
/// loading and the end, never about time passing: the progress bar animates itself between those
/// (see `ClipProgressBar`).
@MainActor
@Observable
final class RadioPlayer {
    /// Where playback stood when last measured; the bar runs on from there while `running`
    struct Progress: Equatable {
        var fraction: Double = 0
        /// CACurrentMediaTime() when `fraction` was measured
        var at: CFTimeInterval = 0
        /// Seconds, once the clip has loaded
        var duration: Double?
        var running = false

        /// The fraction played at media time `now`
        func fraction(at now: CFTimeInterval) -> Double {
            guard running, let duration, duration > 0 else { return fraction }
            return min(1, fraction + (now - at) / duration)
        }
    }

    /// The clip playing, or loading to play
    private(set) var playing: URL?
    private(set) var progress = Progress()
    /// Clips that couldn't be loaded, this session
    private(set) var failed: Set<URL> = []

    /// Told a clip's length once it has loaded
    @ObservationIgnored var onLength: ((URL, Double) -> Void)?

    /// Made on first play
    @ObservationIgnored private(set) var player: AVPlayer?
    @ObservationIgnored private var playerWatch: NSKeyValueObservation?
    @ObservationIgnored private var itemWatch: NSKeyValueObservation?
    @ObservationIgnored private var itemNotes: [NSObjectProtocol] = []

    /// The player, made the first time it's needed
    func ensurePlayer() -> AVPlayer {
        if let player { return player }
        let p = AVPlayer()
        p.actionAtItemEnd = .pause
        // Playing, paused or waiting for data: the bar stops while it waits
        playerWatch = p.observe(\.timeControlStatus) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.measure() } }
        }
        player = p
        return p
    }

    /// Plays a clip, or pauses it if it's the one playing. Pausing drops it: playing it again
    /// starts it over, as in the extension.
    func toggle(_ url: URL) {
        let p = ensurePlayer()
        if playing == url {
            stop()
            return
        }
        p.pause()
        dropItem()
        playing = url
        let item = AVPlayerItem(url: url)
        watch(item, url)
        p.replaceCurrentItem(with: item)
        p.play()
        measure()
    }

    func stop() {
        guard playing != nil || player?.currentItem != nil else { return }
        player?.pause()
        dropItem()
        player?.replaceCurrentItem(with: nil)
        playing = nil
        measure()
    }

    private func watch(_ item: AVPlayerItem, _ url: URL) {
        itemWatch = item.observe(\.status) { [weak self] item, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.statusChanged(item, url) } }
        }
        let center = NotificationCenter.default
        itemNotes = [
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finished(url) }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.fail(url) }
            },
        ]
    }

    private func dropItem() {
        itemWatch?.invalidate()
        itemWatch = nil
        for note in itemNotes { NotificationCenter.default.removeObserver(note) }
        itemNotes = []
    }

    private func statusChanged(_ item: AVPlayerItem, _ url: URL) {
        guard playing == url, player?.currentItem === item else { return }
        switch item.status {
        case .failed:
            fail(url)
        case .readyToPlay:
            let seconds = item.duration.seconds
            if seconds.isFinite, seconds > 0 { onLength?(url, seconds) }
            measure()
        default:
            break
        }
    }

    private func finished(_ url: URL) {
        if playing == url { stop() }
    }

    private func fail(_ url: URL) {
        failed.insert(url)
        if playing == url { stop() }
    }

    /// Measures where playback is. Runs on events only (start, pause, stall, load, end).
    private func measure() {
        var next = Progress(at: CACurrentMediaTime())
        if playing != nil, let p = player, let item = p.currentItem {
            let duration = item.duration.seconds
            if duration.isFinite, duration > 0 {
                next.duration = duration
                next.fraction = max(0, min(1, p.currentTime().seconds / duration))
            }
            next.running = p.timeControlStatus == .playing
        }
        // Nothing playing: one value for all of that, so the view doesn't redraw for it
        if playing == nil { next.at = 0 }
        if next != progress { progress = next }
    }
}
