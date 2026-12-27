import SwiftUI

/**
 * Signing in: one card that grows. It asks for one thing at a time, and what
 * is settled stays above as a line that can be changed. The server is asked
 * for a sign of life before anybody types a password. Also used to add a
 * second server, or to sign back in to a saved one.
 */
struct LoginScreen: View {
    private enum Step: Hashable {
        case server, user, password, code
    }

    private enum Field: Hashable {
        case server, user, password, label
    }

    @Environment(\.kultr) private var theme
    var title = "Sign in to Kultr"
    var prefillUrl = ""
    var prefillUser = ""
    var prefillLabel = ""
    var cancelTitle = "Cancel"
    var onCancel: (() -> Void)?
    var onDone: () -> Void = {}

    @State private var step = Step.server
    @State private var url = ""
    @State private var found: FoundServer?
    @State private var user = ""
    @State private var password = ""
    @State private var label = ""
    @State private var plain = false
    @State private var showPassword = false
    @State private var advanced = false
    @State private var busy = false
    @State private var problem: (step: Step, text: String)?
    @State private var filled = false
    /** The server a code brought, while its login is tried. */
    @State private var codeHost: String?
    @State private var codeProblem: String?
    @FocusState private var field: Field?

    var body: some View {
        let c = theme.colors
        ZStack {
            PlainBackdrop()
            ScrollView {
                VStack(spacing: 0) {
                    KMark(size: 58)
                        .padding(.top, 12)
                    Text(title)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(c.ink)
                        .multilineTextAlignment(.center)
                        .padding(.top, 16)
                        .padding(.bottom, 22)
                    card
                    if let onCancel {
                        Button(action: onCancel) {
                            Text(cancelTitle)
                                .font(KFont.labelLarge)
                                .foregroundStyle(c.ink2)
                                .padding(.vertical, 10)
                                .padding(.horizontal, 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle())
                        .padding(.top, 12)
                    }
                }
                .frame(maxWidth: 460)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear(perform: fill)
        // With the step, not with the page that shows it: that one is still
        // fading out when somebody comes straight back.
        .onChange(of: step) { old, new in
            if new == .code { showCode() } else if old == .code { hideCode() }
        }
        .onDisappear { if step == .code { hideCode() } }
        #if DEBUG
        .task(id: ScreenshotState.shared.signIn?.step) { await pose() }
        #endif
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: theme.radii.lg, style: .continuous)
        return VStack(spacing: 0) {
            Settled(
                shown: found != nil && (step == .user || step == .password),
                text: ServerAddress.spoken(found?.url ?? ""), hint: found?.about ?? ""
            ) { go(.server) }
            Settled(shown: step == .password, text: user.trimmingCharacters(in: .whitespaces), hint: "Username") { go(.user) }
            Fold(open: step == .server) { server }
            Fold(open: step == .user) { username }
            Fold(open: step == .password) { secret }
            Fold(open: step == .code) {
                if step == .code {
                    SignInCode(host: codeHost, failed: codeProblem, onNew: showCode) { go(.server) }
                        .padding(20)
                }
            }
        }
        .background(shape.fill(theme.colors.elevated))
        .clipShape(shape)
        .overlay(shape.strokeBorder(theme.colors.line, lineWidth: 1))
    }

    // ------------------------------------------------------------ questions --

    private var server: some View {
        Question("What’s your server’s address?") {
            Box {
                TextField("", text: $url, prompt: Text("music.example.com").foregroundStyle(theme.colors.ink3))
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .submitLabel(.continue)
                    .focused($field, equals: .server)
                    .onSubmit(submit)
                    .accessibilityLabel("Server address")
            }
            wrong(.server)
            Go(title: "Continue", busy: busy, doing: "Looking for it…", action: submit)
            LinkButton("Signed in on another device? Use a code") { go(.code) }
        }
    }

    private var username: some View {
        Question("Who’s listening?") {
            Box {
                TextField("", text: $user, prompt: Text("Username").foregroundStyle(theme.colors.ink3))
                    .textContentType(.username)
                    .submitLabel(.continue)
                    .focused($field, equals: .user)
                    .onSubmit(submit)
                    .accessibilityLabel("Username")
            }
            wrong(.user)
            Go(title: "Continue", action: submit)
        }
    }

    private var secret: some View {
        Question("Your password") {
            Box {
                Group {
                    if showPassword {
                        TextField("", text: $password, prompt: Text("Password").foregroundStyle(theme.colors.ink3))
                    } else {
                        SecureField("", text: $password, prompt: Text("Password").foregroundStyle(theme.colors.ink3))
                    }
                }
                .textContentType(.password)
                .submitLabel(.go)
                .focused($field, equals: .password)
                .onSubmit(submit)
                .accessibilityLabel("Password")
                Button(showPassword ? "Hide" : "Show") {
                    let typing = field == .password
                    showPassword.toggle()
                    // The field is another one now.
                    if typing { Task { field = .password } }
                }
                .font(KFont.labelLarge)
                .foregroundStyle(theme.colors.accent)
                .accessibilityLabel(showPassword ? "Hide password" : "Show password")
            }
            wrong(.password)
            Go(title: "Sign in", busy: busy, doing: "Signing in…", action: submit)
            Small("Your password stays on this iPhone, sealed in the iOS Keychain, and is only ever sent to your own server.")
            Button {
                withAnimation(theme.spring) { advanced.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("Advanced options")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(advanced ? 180 : 0))
                }
                .font(KFont.labelLarge)
                .foregroundStyle(theme.colors.ink2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(advanced ? "Open" : "Closed")
            if advanced {
                Box {
                    TextField("", text: $label, prompt: Text("Name for this server, optional").foregroundStyle(theme.colors.ink3))
                        .focused($field, equals: .label)
                        .accessibilityLabel("Name for this server, optional")
                }
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Send the password in plain form").foregroundStyle(theme.colors.ink)
                        Small("Only needed if your server has token authentication disabled. Use HTTPS if you turn this on.")
                    }
                    Spacer(minLength: 0)
                    KultrSwitch(isOn: plain) { plain = $0 }
                        .accessibilityLabel("Send the password in plain form")
                }
            }
        }
    }

    @ViewBuilder private func wrong(_ at: Step) -> some View {
        if let problem, problem.step == at {
            Text(problem.text)
                .font(KFont.bodyMedium)
                .foregroundStyle(theme.colors.danger)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // ---------------------------------------------------------------- steps --

    /** Signing back in to a saved server only takes the password. */
    private func fill() {
        guard !filled else { return }
        filled = true
        url = prefillUrl
        user = prefillUser
        label = prefillLabel
        guard !prefillUrl.isEmpty else { return }
        found = FoundServer(url: normalizeServerUrl(prefillUrl))
        step = prefillUser.isEmpty ? .user : .password
        Task {
            // What it is, for the line that names it.
            if let server = try? await AppGraph.shared.auth.findServer(prefillUrl), found?.url == server.url { found = server }
        }
    }

    private func go(_ next: Step) {
        withAnimation(theme.spring) {
            problem = nil
            step = next
        }
        // In the same moment, so the keyboard stays where it is.
        switch next {
        case .server: field = .server
        case .user: field = .user
        case .password: field = .password
        case .code: field = nil
        }
    }

    private func fail(_ at: Step, _ text: String) {
        withAnimation(theme.ease) { problem = (at, text) }
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func submit() {
        guard !busy else { return }
        problem = nil
        switch step {
        case .server:
            if url.trimmingCharacters(in: .whitespaces).isEmpty { return fail(.server, "Type your server’s address.") }
            busy = true
            Task {
                do {
                    found = try await AppGraph.shared.auth.findServer(url)
                    busy = false
                    // Unless a code was asked for meanwhile.
                    if step == .server { go(.user) }
                } catch {
                    busy = false
                    fail(.server, describeError(error))
                }
            }
        case .user:
            if user.trimmingCharacters(in: .whitespaces).isEmpty { return fail(.user, "Type your username.") }
            go(.password)
        case .password:
            busy = true
            Task {
                let input = AuthRepository.LoginInput(serverUrl: found?.url ?? url, username: user, password: password, label: label, authMode: plain ? .plain : .token)
                let wrong = await signIn(input)
                busy = false
                if let wrong { fail(.password, wrong) }
            }
        case .code: break
        }
    }

    /** Shows a new code, and tries the login that comes for it. */
    private func showCode() {
        codeHost = nil
        codeProblem = nil
        // An iPhone that goes to sleep takes the code with it.
        UIApplication.shared.isIdleTimerDisabled = true
        AppGraph.shared.devices.logins.show { login in
            codeHost = ServerAddress.spoken(login.url)
            codeProblem = await signIn(.init(
                serverUrl: login.url, username: login.user, password: login.pass,
                label: login.name ?? "", authMode: login.auth == "plain" ? .plain : .token
            ))
            return codeProblem == nil
        }
    }

    private func hideCode() {
        UIApplication.shared.isIdleTimerDisabled = false
        AppGraph.shared.devices.logins.hide()
    }

    /** What went wrong, or nil: then this page is done, and Kultr says welcome. */
    private func signIn(_ input: AuthRepository.LoginInput) async -> String? {
        let graph = AppGraph.shared
        if let wrong = await graph.auth.login(input) { return wrong }
        field = nil
        Haptics.success()
        graph.ui.greeting = input.username.trimmingCharacters(in: .whitespaces)
        graph.sync.startFirstSyncIfNeeded()
        onDone()
        return nil
    }

    #if DEBUG
    /** For CI's pictures: one of the steps, as if somebody had got there. */
    private func pose() async {
        guard let pose = ScreenshotState.shared.signIn, prefillUrl.isEmpty else { return }
        try? await Task.sleep(nanoseconds: 300_000_000)
        url = pose.url
        user = pose.user
        switch pose.step {
        case "server": if step != .server { go(.server) }
        case "code": go(.code)
        default:
            found = try? await AppGraph.shared.auth.findServer(pose.url)
            go(pose.step == "user" ? .user : .password)
        }
    }
    #endif
}

// ----------------------------------------------------------- the card's parts --

/**
 * Keeps what is in it while it is closed: a password manager fills in both
 * fields at once, and the keyboard can move on without going down.
 */
private struct Fold<Content: View>: View {
    let open: Bool
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: open ? nil : 0, alignment: .top)
            .clipped()
            .opacity(open ? 1 : 0)
            .allowsHitTesting(open)
            .accessibilityHidden(!open)
    }
}

private struct Question<Content: View>: View {
    @Environment(\.kultr) private var theme
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(KFont.titleLarge)
                .foregroundStyle(theme.colors.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(20)
    }
}

/** A finished step: what it was answered with, and a tap to change it. */
private struct Settled: View {
    @Environment(\.kultr) private var theme
    let shown: Bool
    let text: String
    let hint: String
    let onChange: () -> Void

    var body: some View {
        let c = theme.colors
        Fold(open: shown) {
            VStack(spacing: 0) {
                Button {
                    Haptics.tap()
                    onChange()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(c.accent)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(text)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(c.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            // Two lines, so "not encrypted" at its end is never cut off.
                            Text(hint)
                                .font(.footnote)
                                .foregroundStyle(c.ink3)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text("Change")
                            .font(KFont.labelLarge)
                            .foregroundStyle(c.accent)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                Rule()
            }
        }
    }
}

/** The box around a text field; nothing typed in it is corrected or capitalised. */
private struct Box<Content: View>: View {
    @Environment(\.kultr) private var theme
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 10) { content }
            .font(.body)
            .foregroundStyle(theme.colors.ink)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .background(RoundedRectangle(cornerRadius: theme.radii.sm, style: .continuous).fill(theme.colors.sand))
    }
}

/** The one button that leads on; while it works it says at what. */
private struct Go: View {
    @Environment(\.kultr) private var theme
    let title: String
    var busy = false
    var doing = ""
    let action: () -> Void

    var body: some View {
        let c = theme.colors
        let shape = RoundedRectangle(cornerRadius: theme.radii.sm, style: .continuous)
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 10) {
                if busy { ProgressView().tint(c.onAccent) }
                Text(busy ? doing : title)
            }
            .font(.headline)
            .foregroundStyle(c.onAccent)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 50)
            .background(shape.fill(c.accent))
            .contentShape(shape)
        }
        .buttonStyle(PressScaleStyle())
        .disabled(busy)
    }
}

private struct LinkButton: View {
    @Environment(\.kultr) private var theme
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(KFont.labelLarge)
                .foregroundStyle(theme.colors.accent)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}

/** The code another Kultr types in or scans to pass its login on. */
private struct SignInCode: View {
    @Environment(\.kultr) private var theme
    /** The server that came with a login, while it is tried. */
    let host: String?
    let failed: String?
    let onNew: () -> Void
    let onPassword: () -> Void
    /** The last code there was: this page still fades out when it is gone. */
    @State private var last = ""

    var body: some View {
        let c = theme.colors
        let logins = AppGraph.shared.devices.logins
        VStack(spacing: 14) {
            Text("Sign in with a code")
                .font(KFont.titleLarge)
                .foregroundStyle(c.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            if let problem = failed ?? Self.say(logins.over) {
                Text(problem)
                    .font(KFont.bodyMedium)
                    .foregroundStyle(c.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Go(title: "New code", action: onNew)
            } else if let waiting = host.map({ "Signing in to \($0)…" }) ?? logins.from.map({ "Now say yes on “\($0)”." }) {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(waiting)
                        .foregroundStyle(c.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
            } else {
                let code = logins.code ?? last
                QrCode(text: ConnectCrypto.address(ofLoginCode: code))
                    .frame(maxWidth: 200)
                Big(ConnectCrypto.showCode(code))
                Text("In a Kultr that is signed in, open Konnekt, choose “Enter a code” and scan or type this.")
                    .font(KFont.bodyMedium)
                    .foregroundStyle(c.ink2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LinkButton("Use a password instead", action: onPassword)
        }
        .animation(theme.ease, value: logins.from)
        .onChange(of: logins.code, initial: true) { _, new in if let new { last = new } }
    }

    private static func say(_ over: LoginCodes.Over?) -> String? {
        switch over {
        case .refused: return "The other device said no."
        case .old: return "The code was only good for ten minutes."
        case nil: return nil
        }
    }
}
