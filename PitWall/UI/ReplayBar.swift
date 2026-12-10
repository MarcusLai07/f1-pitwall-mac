import SwiftUI

/// Replay controls: play/pause, ±10 s, seek, speed, and back to live
struct ReplayBar: View {
    let store: PitwallStore

    var body: some View {
        HStack(spacing: 12) {
            if let replay = store.replay {
                if let progress = replay.loadProgress {
                    LoadingTrack(name: replay.name, progress: progress)
                        .transition(.opacity)
                } else {
                    controls(replay)
                        .transition(.opacity)
                }
            } else if store.status == .error {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(hex: "f87171"))
                Text(store.error ?? "Couldn't load the session").font(.f1(size: 12.5, weight: .semibold)).foregroundStyle(Color(hex: "f87171"))
                Spacer()
            } else {
                PulseDot(color: Theme.amber, size: 6).frame(width: 14, height: 14)
                Text("Loading…").font(.f1(size: 12.5, weight: .semibold)).foregroundStyle(Theme.muted)
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
        .background(LinearGradient(colors: [Color(hex: "0f0f11"), Color(hex: "141417")], startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        .animation(Theme.fade, value: store.replay?.loadProgress == nil)
    }

    @ViewBuilder private func controls(_ replay: ReplayInfo) -> some View {
        HStack(spacing: 4) {
            Button { store.skip(by: -10) } label: { Image(systemName: "gobackward.10") }
                .buttonStyle(IconButtonStyle(size: 30))
                .help("Back 10 seconds (←)")
            Button { store.togglePlaying() } label: {
                Image(systemName: replay.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .contentTransition(.symbolEffect(.replace.downUp))
                    .foregroundStyle(.black)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Theme.text))
                    .shadow(color: .white.opacity(0.12), radius: 6)
            }
            .buttonStyle(PressScale())
            .help("Play or pause (space)")
            Button { store.skip(by: 10) } label: { Image(systemName: "goforward.10") }
                .buttonStyle(IconButtonStyle(size: 30))
                .help("Forward 10 seconds (→)")
        }

        // Only this follows the playhead, so the rest of the bar stays put while it moves
        Scrubber(store: store, start: replay.start, end: replay.end)

        Text(Format.duration(replay.end - replay.start))
            .font(.timing(12.5, weight: .semibold)).foregroundStyle(Theme.dim)
            .frame(width: 58, alignment: .leading)

        SpeedPicker(speed: replay.speed) { store.setSpeed($0) }

        Button("Go live") { store.startLive() }
            .buttonStyle(PillButtonStyle())
            .help("Leave the replay and follow the live session")
    }
}

/// Presses in a little
private struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(Theme.snappy, value: configuration.isPressed)
    }
}

/// 1× to 16×, on a pill that slides to the one picked
private struct SpeedPicker: View {
    let speed: Double
    let set: (Double) -> Void
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 0) {
            ForEach([1.0, 2, 4, 8, 16], id: \.self) { s in
                let on = s == speed
                Button { withAnimation(Theme.snappy) { set(s) } } label: {
                    Text("\(Int(s))×")
                        .font(.timing(12, weight: .bold))
                        .foregroundStyle(on ? Color.white : Theme.dim)
                        .frame(width: 32, height: 24)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Theme.red.opacity(0.9))
                                    .matchedGeometryEffect(id: "speed", in: pill)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Play at \(Int(s))× speed")
            }
        }
        .padding(2)
        .background(Theme.secondary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .animation(Theme.snappy, value: speed)
    }
}

/// Elapsed time and the seek bar: it thickens under the pointer, shows the time there, and
/// seeks when you let go
private struct Scrubber: View {
    let store: PitwallStore
    let start: Double
    let end: Double
    @State private var scrub: Double?
    @State private var hoverX: CGFloat?

    var body: some View {
        let span = max(end - start, 1)
        let at = scrub ?? store.replayAt
        Text(Format.duration(at - start))
            .font(.timing(13, weight: .bold)).foregroundStyle(Theme.text)
            .frame(width: 62, alignment: .trailing)

        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let fraction = min(max((at - start) / span, 0), 1)
            let active = hoverX != nil || scrub != nil
            let thickness: CGFloat = active ? 6 : 4
            let knob: CGFloat = scrub != nil ? 16 : active ? 14 : 11
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.1)).frame(height: thickness)
                if let hoverX, scrub == nil {
                    Capsule().fill(Color.white.opacity(0.12)).frame(width: max(0, min(hoverX, width)), height: thickness)
                }
                Capsule()
                    .fill(LinearGradient(colors: [Color(hex: "b30500"), Theme.red, Color(hex: "ff3b30")], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(thickness, width * fraction), height: thickness)
                Circle()
                    .fill(.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .offset(x: width * fraction - knob / 2)
            }
            .frame(width: width, height: geo.size.height)
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                if let x = hoverX ?? scrub.map({ CGFloat(($0 - start) / span) * width }) {
                    let t = start + Double(min(max(x / width, 0), 1)) * span
                    Text(Format.duration(t - start))
                        .font(.timing(11.5, weight: .bold))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color(hex: "27272a"), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                        .fixedSize()
                        .offset(x: min(max(x - 24, 0), width - 48), y: -22)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hoverX = p.x
                case .ended: hoverX = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        scrub = start + Double(min(max(g.location.x / width, 0), 1)) * span
                    }
                    .onEnded { _ in
                        if let s = scrub { store.seek(to: s) }
                        scrub = nil
                    }
            )
            .animation(Theme.snappy, value: active)
            .animation(Theme.snappy, value: scrub != nil)
        }
        .frame(height: 24)
    }
}

/// The session loading, with a beam of light running along the bar
private struct LoadingTrack: View {
    let name: String
    let progress: Double

    var body: some View {
        HStack(spacing: 12) {
            PulseDot(color: Theme.amber, size: 6).frame(width: 14, height: 14)
            Text("Loading \(name)")
                .font(.f1(size: 12.5, weight: .semibold)).foregroundStyle(Theme.muted)
                .lineLimit(1)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(LinearGradient(colors: [Color(hex: "b30500"), Theme.red], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(5, geo.size.width * progress))
                        .overlay(LightSweep(color: .white, period: 1.6).clipShape(Capsule()))
                }
                .frame(height: 5)
                .frame(maxHeight: .infinity)
                .animation(.easeOut(duration: 0.4), value: progress)
            }
            Text("\(Int(progress * 100))%")
                .font(.timing(12.5, weight: .bold))
                .contentTransition(.numericText(value: progress * 100))
                .animation(Theme.snappy, value: Int(progress * 100))
                .frame(width: 40, alignment: .trailing)
        }
    }
}
