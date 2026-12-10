import SwiftUI

/// Replay controls: play/pause, ±10 s, seek, speed, and back to live
struct ReplayBar: View {
    let store: PitwallStore
    @State private var scrub: Double?

    var body: some View {
        HStack(spacing: 12) {
            if let replay = store.replay {
                if let progress = replay.loadProgress {
                    ProgressView(value: progress) {
                        Text("Loading \(replay.name)…").font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                    }
                    .progressViewStyle(.linear)
                    .tint(Theme.red)
                } else {
                    controls(replay)
                }
            } else if store.status == .error {
                Text(store.error ?? "Couldn't load the session").font(.system(size: 12)).foregroundStyle(Color(hex: "f87171"))
                Spacer()
            } else {
                ProgressView().controlSize(.small)
                Text("Loading…").font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    @ViewBuilder private func controls(_ replay: ReplayInfo) -> some View {
        Button { store.skip(by: -10) } label: { Image(systemName: "gobackward.10") }
            .buttonStyle(.borderless).help("Back 10 seconds (←)")
        Button { store.togglePlaying() } label: {
            Image(systemName: replay.playing ? "pause.fill" : "play.fill").font(.system(size: 15)).frame(width: 20)
        }
        .buttonStyle(.borderless).help("Play or pause (space)")
        Button { store.skip(by: 10) } label: { Image(systemName: "goforward.10") }
            .buttonStyle(.borderless).help("Forward 10 seconds (→)")

        Text(Format.duration((scrub ?? replay.at) - replay.start))
            .font(.timing(12)).foregroundStyle(Theme.muted)
            .frame(width: 58, alignment: .trailing)

        Slider(
            value: Binding(get: { scrub ?? replay.at }, set: { scrub = $0 }),
            in: replay.start...max(replay.end, replay.start + 1),
            onEditingChanged: { editing in
                if !editing, let s = scrub {
                    store.seek(to: s)
                    scrub = nil
                }
            }
        )
        .tint(Theme.red)
        .controlSize(.small)

        Text(Format.duration(replay.end - replay.start))
            .font(.timing(12)).foregroundStyle(Theme.dim)
            .frame(width: 58, alignment: .leading)

        Menu {
            ForEach([1.0, 2, 4, 8, 16], id: \.self) { s in
                Button("\(Int(s))×") { store.setSpeed(s) }
            }
        } label: {
            Text("\(Int(replay.speed))×").font(.timing(12, weight: .semibold))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()

        Button("Go live") { store.startLive() }
            .buttonStyle(.bordered)
            .controlSize(.small)
    }
}
