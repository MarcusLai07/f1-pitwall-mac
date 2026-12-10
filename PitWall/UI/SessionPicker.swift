import SwiftUI

/// Every session of a season, with Replay for each (from F1's archive when signed in, otherwise
/// from OpenF1), Follow live, and the F1 TV sign-in.
struct SessionPicker: View {
    let store: PitwallStore
    @Binding var isPresented: Bool

    private static let thisYear = Calendar.current.component(.year, from: Date())
    @State private var year = SessionPicker.thisYear
    @State private var meetings: [Meeting] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Sessions").font(.system(size: 17, weight: .bold))
                Spacer()
                Picker("Season", selection: $year) {
                    ForEach((Self.thisYear - 2)...Self.thisYear, id: \.self) { Text(String($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Button("Done") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            // Live picks up a new sign-in (car data, radio) by reconnecting
            SignInSection(account: store.account) {
                if store.source == .live { store.startLive() }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            HStack {
                Button {
                    store.startLive()
                    isPresented = false
                } label: {
                    Label("Follow live", systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.red)
                Text("F1's live feed, for whatever session is running now")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            Divider()

            Group {
                if loading && meetings.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error, meetings.isEmpty {
                    Text(error).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center).padding(30)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if meetings.isEmpty {
                    Text("No sessions in F1's archive for \(String(year)) yet")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let started = meetings.filter { $0.sessions.contains { $0.phase() != .upcoming } }
                        .sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) }
                    let upcoming = meetings.filter { $0.sessions.allSatisfy { $0.phase() == .upcoming } }
                        .sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
                    List {
                        Section {
                            ForEach(started) { row($0) }
                        }
                        if !upcoming.isEmpty {
                            Section("Coming up") {
                                ForEach(upcoming) { row($0) }
                            }
                        }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: 620, height: 640)
        .background(Theme.panel)
        .task(id: year) { await load() }
    }

    private func row(_ meeting: Meeting) -> some View {
        MeetingRow(meeting: meeting, current: store.session?.key) { session in
            if session.phase() == .live { store.startLive() } else { store.startReplay(session) }
            isPresented = false
        }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            meetings = try await Catalog.meetings(year: year, account: store.account)
        } catch {
            meetings = []
            self.error = error.localizedDescription
        }
    }
}

private struct MeetingRow: View {
    let meeting: Meeting
    let current: Int?
    /// Replays a past session, follows a live one
    let open: (SessionRef) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(meeting.name).font(.system(size: 13.5, weight: .semibold))
                Text(meeting.location).font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                Spacer()
                if let start = meeting.start {
                    Text(start.formatted(.dateTime.day().month(.abbreviated))).font(.system(size: 11)).foregroundStyle(Theme.dim)
                }
            }
            HStack(spacing: 6) {
                ForEach(meeting.sessions.sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }) { s in
                    let phase = s.phase()
                    Button { open(s) } label: {
                        HStack(spacing: 4) {
                            if phase == .live { Circle().fill(Theme.red).frame(width: 6, height: 6) }
                            Text(short(s.name))
                                .font(.system(size: 11.5, weight: s.isRace ? .bold : .medium))
                        }
                        .padding(.horizontal, 4)
                    }
                    .buttonStyle(.bordered)
                    .tint(s.key == current || phase == .live ? Theme.red : nil)
                    .disabled(phase == .upcoming)
                    .help(help(s, phase))
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func help(_ s: SessionRef, _ phase: SessionPhase) -> String {
        switch phase {
        case .live: "Follow \(s.name) live"
        case .past: "Replay \(s.name)"
        case .upcoming: s.start.map { "\(s.name) starts \($0.formatted(date: .abbreviated, time: .shortened))" } ?? s.name
        }
    }

    private func short(_ name: String) -> String {
        switch name {
        case "Practice 1": "FP1"
        case "Practice 2": "FP2"
        case "Practice 3": "FP3"
        case "Sprint Qualifying", "Sprint Shootout": "Sprint Quali"
        default: name
        }
    }
}

/// F1 TV sign-in. The password goes only to F1 and isn't kept; the token goes in the Keychain.
private struct SignInSection: View {
    let account: F1Account
    var onChange: () -> Void = {}
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Group {
            if account.isSignedIn {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.green)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Signed in to F1 TV").font(.system(size: 12.5, weight: .semibold))
                        Text([account.email, account.expires.map { "until \($0.formatted(date: .abbreviated, time: .omitted))" }].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("Sign out") {
                        account.signOut()
                        onChange()
                    }
                    .controlSize(.small)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let problem = account.problem {
                        Text(problem).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.amber)
                    }
                    Text("Replays work without signing in, from OpenF1. Sign in to F1 TV for cars and telemetry live, and F1's fuller archive for replays. Your password goes only to F1.")
                        .font(.system(size: 11.5)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        TextField("Email", text: $email)
                            .textContentType(.username)
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .onSubmit(signIn)
                        Button(action: signIn) {
                            if busy { ProgressView().controlSize(.small) } else { Text("Sign in") }
                        }
                        .disabled(busy || email.isEmpty || password.isEmpty)
                    }
                    .textFieldStyle(.roundedBorder)
                    if let error {
                        Text(error).font(.system(size: 11.5)).foregroundStyle(Color(hex: "f87171"))
                    }
                }
            }
        }
        .padding(12)
        .background(Theme.secondary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
    }

    private func signIn() {
        guard !busy, !email.isEmpty, !password.isEmpty else { return }
        busy = true
        error = nil
        Task {
            do {
                try await account.signIn(email: email, password: password)
                password = ""
                onChange()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
