import SwiftUI

/**
 * Settings → Song editing: how Kultr reaches the server's music files to
 * save edited songs (Navidrome can't write them itself), and the originals
 * kept on this iPhone for a week.
 */
struct EditingSettings: View {
    @Environment(\.kultr) private var theme
    @State private var draft = FileConnection()
    @State private var password = ""
    @State private var testing = false
    @State private var result: String?
    @State private var confirmRemove = false
    @State private var restoreTarget: EditBackup?
    @State private var restoring: String?
    @State private var restoreProblem: String?

    init() {}

    var body: some View {
        let graph = AppGraph.shared
        let editing = graph.editing
        Form {
            if !graph.isLocal {
                connectionSections(editing)
            }
            originals(editing)
        }
        .navigationTitle("Song editing")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .kultrScreen()
        .onAppear { draft = editing.connection ?? suggestion() }
        .confirmationDialog("Remove the connection?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                editing.forgetConnection()
                draft = suggestion()
                password = ""
                result = nil
            }
        } message: {
            Text("Kultr forgets the login and can't save edited songs to the server until it is set up again.")
        }
        .confirmationDialog(
            "Put the original back?",
            isPresented: Binding(get: { restoreTarget != nil }, set: { if !$0 { restoreTarget = nil } }),
            titleVisibility: .visible,
            presenting: restoreTarget
        ) { backup in
            Button("Put it back") { restore(backup) }
        } message: { backup in
            Text("“\(backup.title)” goes back to how it was before the edit; the edited version is replaced.")
        }
    }

    // ------------------------------------------------------- connection --

    @ViewBuilder
    private func connectionSections(_ editing: EditingCenter) -> some View {
        let saved = editing.connection
        Section {
            Picker("Connect with", selection: $draft.kind) {
                ForEach(FileConnection.Kind.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
            if draft.kind == .sftp {
                row("Server") {
                    TextField("name.example.com", text: $draft.host).keyboardType(.URL)
                }
                row("Port") {
                    TextField("22", value: $draft.port, format: .number.grouping(.never)).keyboardType(.numberPad)
                }
            } else {
                row("Address") {
                    TextField("https://example.com/files/", text: $draft.host).keyboardType(.URL)
                }
            }
            row("User") {
                TextField("Login name", text: $draft.username).textContentType(.username)
            }
            row("Password") {
                SecureField(editing.hasPassword ? "Saved" : "Password", text: $password).textContentType(.password)
            }
            row("Music folder") {
                TextField("Kultr finds it", text: $draft.musicFolder)
            }
        } header: {
            Text("Your server's music files")
        } footer: {
            Text("Navidrome doesn't change music files itself, so Kultr saves edited songs straight into the music folder with this login (your seedbox's SFTP or WebDAV login, for example) and then asks Navidrome to scan. The login stays on this iPhone, the password in the Keychain, and never goes into a settings export.")
        }
        Section {
            Button {
                editing.save(draft, password: password)
                password = ""
                draft = editing.connection ?? draft
                test(editing)
            } label: {
                Text(saved == nil ? "Save and test" : "Save changes and test")
            }
            .disabled(!draft.isComplete || (password.isEmpty && (!editing.hasPassword || draft.sameSettings(as: saved))))
            Button {
                test(editing)
            } label: {
                HStack {
                    Text("Test")
                    Spacer()
                    if testing { ProgressView() }
                }
            }
            .disabled(saved?.isComplete != true || testing)
            if let result {
                Text(result).font(.footnote).foregroundStyle(theme.colors.ink2)
            }
        } footer: {
            Text("The test signs in and looks for one of your songs in the music folder.")
        }
        if let saved {
            Section {
                if saved.hostKey != nil {
                    Button("Forget the server's key") { editing.forgetHostKey() }
                }
                Button("Remove the connection", role: .destructive) { confirmRemove = true }
            } footer: {
                if saved.hostKey != nil {
                    Text("Kultr trusts the SFTP server's key from the first connection and stops if it ever changes. Forget it only when you know the server got a new key.")
                }
            }
        }
    }

    private func row<Field: View>(_ label: String, @ViewBuilder field: () -> Field) -> some View {
        LabeledContent(label) {
            field()
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    /** A first guess: SFTP on the music server's own host (port 2222 on seedboxes.cc). */
    private func suggestion() -> FileConnection {
        var connection = FileConnection()
        if let profile = AppGraph.shared.auth.active, let host = URL(string: profile.serverUrl)?.host {
            connection.host = host
            if host.hasSuffix("seedboxes.cc") { connection.port = 2222 }
        }
        return connection
    }

    private func test(_ editing: EditingCenter) {
        testing = true
        result = nil
        Task {
            result = await editing.test()
            testing = false
        }
    }

    // -------------------------------------------------------- originals --

    @ViewBuilder
    private func originals(_ editing: EditingCenter) -> some View {
        let backups = editing.backups
        Section {
            if backups.items.isEmpty {
                Text("None right now.").foregroundStyle(theme.colors.ink3)
            }
            ForEach(backups.items, id: \.id) { backup in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(backup.title).lineLimit(1)
                        Text([backup.artist, Format.bytes(backup.size), "kept until \(backup.expiryText(backups))"].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(theme.colors.ink3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if restoring == backup.id {
                        ProgressView()
                    } else {
                        Menu {
                            Button { restoreTarget = backup } label: { Label("Put the original back", systemImage: "arrow.uturn.backward") }
                            Button(role: .destructive) { backups.remove(backup) } label: { Label("Delete it now", systemImage: "trash") }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title3)
                        }
                        .accessibilityLabel("Options for \(backup.title)")
                    }
                }
            }
            if let restoreProblem {
                Text(restoreProblem).font(.footnote).foregroundStyle(theme.colors.danger)
            }
        } header: {
            Text("Originals on this iPhone")
        } footer: {
            Text("Before a song is saved over, Kultr keeps its original here for \(EditBackups.keepDays) days and then deletes it. Put one back if an edit went wrong.")
        }
    }

    private func restore(_ backup: EditBackup) {
        restoring = backup.id
        restoreProblem = nil
        Task {
            do {
                try await AppGraph.shared.editing.restore(backup)
                AppGraph.shared.messages.success("Put back “\(backup.title)”.")
            } catch {
                restoreProblem = error.localizedDescription
            }
            restoring = nil
        }
    }
}

private extension EditBackup {
    @MainActor
    func expiryText(_ backups: EditBackups) -> String {
        backups.expiry(self).formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}
