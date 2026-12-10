import AppKit
import SwiftUI

/// The board: timing tower on the left; the map over telemetry and race control on the right.
/// Native split views, so every divider drags.
struct ContentView: View {
    let store: PitwallStore
    @State private var showSessions = false
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            TopBar(store: store, showSessions: $showSessions)

            HSplitView {
                // Left: the tower over the drawer (race control and the session's records)
                VSplitView {
                    TimingTower(store: store)
                        .frame(minHeight: 260, maxHeight: .infinity)
                        .padding(6)
                    RaceControlPanel(store: store)
                        .frame(minHeight: 140, idealHeight: 240, maxHeight: 560)
                        .padding(6)
                }
                .frame(minWidth: 360, idealWidth: 620, maxWidth: 980)

                // Right: the map over telemetry, the sector leaderboard and team radio
                VSplitView {
                    Panel("Track") {
                        TrackMapView(store: store)
                            .overlay(alignment: .top) { MapBannerView(store: store) }
                            .animation(.easeOut(duration: 0.25), value: store.banners.current)
                    }
                    .frame(minHeight: 240, maxHeight: .infinity)
                    .padding(6)

                    HSplitView {
                        TelemetryPanel(store: store)
                            .frame(minWidth: 300, maxWidth: .infinity)
                            .padding(6)
                        VSplitView {
                            SectorLeaderboard(store: store)
                                .frame(minHeight: 110, idealHeight: 150, maxHeight: .infinity)
                                .padding(6)
                            TeamRadioPanel(store: store)
                                .frame(minHeight: 110, idealHeight: 200, maxHeight: .infinity)
                                .padding(6)
                        }
                        .frame(minWidth: 240, idealWidth: 340, maxWidth: 560)
                    }
                    .frame(minHeight: 230, idealHeight: 360, maxHeight: 640)
                }
                .frame(minWidth: 480)
            }
            .background(Theme.background)

            if store.source == .replay {
                ReplayBar(store: store)
            }
        }
        .background(Theme.background)
        // The header shares the title bar's row, beside the window buttons
        .ignoresSafeArea(.container, edges: .top)
        .overlay {
            if store.source == .none {
                StartCard(store: store, showSessions: $showSessions)
            }
        }
        .sheet(isPresented: $showSessions) {
            SessionPicker(store: store, isPresented: $showSessions)
        }
        .onAppear {
            installKeys()
            autoplay()
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        }
    }

    /// For profiling: launched with `-PitWallReplay '<SessionRef as JSON>'`, load that replay and play it
    private func autoplay() {
        // Read raw: as a launch default, JSON would be parsed as a property list
        let args = CommandLine.arguments
        guard store.source == .none,
              let i = args.firstIndex(of: "-PitWallReplay"), i + 1 < args.count,
              let session = try? JSONDecoder().decode(SessionRef.self, from: Data(args[i + 1].utf8))
        else { return }
        store.startReplay(session)
        Task { @MainActor in
            while store.source == .replay, store.replay?.loadProgress != nil || store.status == .loading {
                try? await Task.sleep(for: .milliseconds(250))
            }
            if store.replay?.playing == false { store.togglePlaying() }
        }
    }

    /// Space plays and pauses, ← → skip 10 s — except while typing in a text field
    private func installKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  store.replay != nil,
                  !(event.window?.firstResponder is NSText),
                  event.window?.attachedSheet == nil
            else { return event }
            switch event.keyCode {
            case 49: store.togglePlaying() // space
            case 123: store.skip(by: -10) // ←
            case 124: store.skip(by: 10) // →
            default: return event
            }
            return nil
        }
    }
}

/// With nothing playing: follow live or pick a session
private struct StartCard: View {
    let store: PitwallStore
    @Binding var showSessions: Bool

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(Theme.red).frame(width: 5, height: 24)
                Text("PIT WALL").font(.system(size: 24, weight: .heavy)).tracking(1.5)
            }
            Text("F1 live timing, track map and telemetry")
                .font(.system(size: 13)).foregroundStyle(Theme.muted)
            HStack(spacing: 10) {
                Button {
                    store.startLive()
                } label: {
                    Label("Follow live", systemImage: "dot.radiowaves.left.and.right").padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.red)
                Button {
                    showSessions = true
                } label: {
                    Label("Replay a session…", systemImage: "play.rectangle").padding(.horizontal, 6)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            if !store.account.isSignedIn {
                Text("Replays work without an account, from OpenF1. Sign in to F1 TV (in Sessions) for cars and telemetry live.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.dim)
            }
        }
        .padding(28)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.border))
        .shadow(color: .black.opacity(0.5), radius: 30)
    }
}
