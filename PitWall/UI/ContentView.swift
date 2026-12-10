import AppKit
import SwiftUI

/// The board: the timing tower over the drawer on the left; the map over telemetry, the sector
/// leaderboard and team radio on the right. Native split views, so every divider drags, and the
/// View menu shows or hides the optional panels.
struct ContentView: View {
    let store: PitwallStore
    @State private var showSessions = false
    @State private var keyMonitor: Any?
    // Which panels are on the board (View menu)
    @AppStorage(BoardPanel.drawer.key) private var showDrawer = true
    @AppStorage(BoardPanel.telemetry.key) private var showTelemetry = true
    @AppStorage(BoardPanel.sectors.key) private var showSectors = true
    @AppStorage(BoardPanel.radio.key) private var showRadio = true

    var body: some View {
        VStack(spacing: 0) {
            TopBar(store: store, showSessions: $showSessions)

            HSplitView {
                // Left: the tower over the drawer (race control and the session's records)
                VSplitView {
                    TimingTower(store: store)
                        .frame(minHeight: 260, maxHeight: .infinity)
                        .padding(6)
                        // New race control messages pop up over the tower's foot, above the drawer
                        .overlay(alignment: .bottomLeading) {
                            RaceControlToasts(store: store).padding(14)
                        }
                    if showDrawer {
                        DrawerPanel(store: store)
                            .frame(minHeight: 160, idealHeight: 300, maxHeight: 640)
                            .padding(6)
                    }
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

                    if showTelemetry || showSectors || showRadio {
                        HSplitView {
                            if showTelemetry {
                                TelemetryPanel(store: store)
                                    .frame(minWidth: 300, maxWidth: .infinity)
                                    .padding(6)
                            }
                            if showSectors || showRadio {
                                VSplitView {
                                    if showSectors {
                                        SectorLeaderboard(store: store)
                                            .frame(minHeight: 110, idealHeight: 150, maxHeight: .infinity)
                                            .padding(6)
                                    }
                                    if showRadio {
                                        TeamRadioPanel(store: store)
                                            .frame(minHeight: 110, idealHeight: 200, maxHeight: .infinity)
                                            .padding(6)
                                    }
                                }
                                .frame(minWidth: 240, idealWidth: 340, maxWidth: showTelemetry ? 560 : .infinity)
                            }
                        }
                        .frame(minHeight: 230, idealHeight: 360, maxHeight: 640)
                    }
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

/// The panels the View menu can hide, and where their setting is kept
enum BoardPanel: String, CaseIterable {
    case drawer, telemetry, sectors, radio

    var key: String { "panel.\(rawValue)" }

    var title: String {
        switch self {
        case .drawer: "Drawer"
        case .telemetry: "Telemetry"
        case .sectors: "Sector Leaderboard"
        case .radio: "Team Radio"
        }
    }
}

/// View ▸ panel toggles
struct PanelCommands: Commands {
    @AppStorage(BoardPanel.drawer.key) private var drawer = true
    @AppStorage(BoardPanel.telemetry.key) private var telemetry = true
    @AppStorage(BoardPanel.sectors.key) private var sectors = true
    @AppStorage(BoardPanel.radio.key) private var radio = true

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Toggle(BoardPanel.drawer.title, isOn: $drawer).keyboardShortcut("1", modifiers: [.command, .option])
            Toggle(BoardPanel.telemetry.title, isOn: $telemetry).keyboardShortcut("2", modifiers: [.command, .option])
            Toggle(BoardPanel.sectors.title, isOn: $sectors).keyboardShortcut("3", modifiers: [.command, .option])
            Toggle(BoardPanel.radio.title, isOn: $radio).keyboardShortcut("4", modifiers: [.command, .option])
            Divider()
        }
    }
}
