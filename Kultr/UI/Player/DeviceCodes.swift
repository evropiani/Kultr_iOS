import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI

/* Konnekt's codes: showing one, typing one in, and reading one with the camera. */

/** The number to compare, or a code to type in. */
struct Big: View {
    @Environment(\.kultr) private var theme
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 32, weight: .bold, design: .monospaced))
            .foregroundStyle(theme.colors.ink)
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .textSelection(.enabled)
    }
}

/** For somebody else's device: to scan, or to type in. */
struct VisitCode: View {
    @Environment(\.kultr) private var theme
    let code: String

    var body: some View {
        let devices = AppGraph.shared.devices
        VStack(alignment: .leading, spacing: 14) {
            Text("On the other device, scan this, or open Konnekt in Kultr, choose “Enter a code” and type it. It works once, for ten minutes, while this stays open.")
                .foregroundStyle(theme.colors.ink2)
            QrCode(text: ConnectCrypto.address(ofCode: code))
                .frame(maxWidth: 240)
                .frame(maxWidth: .infinity)
            Big(ConnectCrypto.showCode(code))
            Pill("Done") { devices.visits.hideCode() }
        }
        // The other person needs a moment, and an iPhone that goes to sleep takes the code with it.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            // Only this one: another may be on the screen already.
            if devices.visits.code == code { devices.visits.hideCode() }
        }
    }
}

/** Dark on white in every theme: not every camera reads it the other way round. */
struct QrCode: View {
    @Environment(\.kultr) private var theme
    let text: String
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.white
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .padding(14)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: theme.radii.md, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("QR code")
        .accessibilityAddTraits(.isImage)
        .task(id: text) { image = Self.draw(text) }
    }

    private static func draw(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        // One dot for each square: SwiftUI makes it larger without a blur.
        guard let small = filter.outputImage, let drawn = CIContext().createCGImage(small, from: small.extent) else { return nil }
        return UIImage(cgImage: drawn)
    }
}

/** What both devices agree to with a visitor's code. */
private let visitAgreement = "Both devices can then play their music on the other one and control what plays there, until one of you disconnects. For the music itself the two may connect directly, and then see each other's internet address."

/** For every kind of code: how long it is says which one it is. */
struct CodeEntry: View {
    @Environment(\.kultr) private var theme
    let onScan: () -> Void
    /** Whether it ended with another device connected. */
    let onDone: (Bool) -> Void
    @State private var before: Set<String>?
    @FocusState private var typing: Bool

    var body: some View {
        let devices = AppGraph.shared.devices
        let signedIn = AppGraph.shared.auth.active != nil
        let code = ConnectCrypto.readCode(devices.typedCode ?? "")
        let login = code?.kind == .login ? AppGraph.shared.auth.ownLogin : nil
        let knocking = devices.visits.knocking || devices.logins.looking
        if let new = devices.logins.found, let login {
            PassLogin(device: new, login: login) { onDone(false) }
        } else {
            entry(code, login: login, signedIn: signedIn, knocking: knocking)
        }
    }

    private func entry(_ code: TypedCode?, login: PassedLogin?, signedIn: Bool, knocking: Bool) -> some View {
        let devices = AppGraph.shared.devices
        let usable = switch code?.kind {
        case .visit: true
        case .link: signedIn
        case .login: login != nil
        case nil: false
        }
        return VStack(alignment: .leading, spacing: 14) {
            Text("Type the code the other device shows.")
                .foregroundStyle(theme.colors.ink2)
            TextField("XXXX-XXXX", text: Binding(
                get: { devices.typedCode ?? "" },
                // The last change can come when the field is gone already.
                set: { if devices.typedCode != nil { devices.typedCode = $0.uppercased() } }
            ))
            .font(.system(size: 22, weight: .semibold, design: .monospaced))
            .multilineTextAlignment(.center)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .accessibilityLabel("Code")
            .padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: theme.radii.xs, style: .continuous).strokeBorder(theme.colors.edge, lineWidth: 1))
            .focused($typing)
            .disabled(knocking)
            .onSubmit { if usable { connect(code) } }
            if code?.kind == .link && !signedIn {
                Small("This code links your own devices. Sign in to a server or choose a music folder first.")
            } else if code?.kind == .visit {
                Small(visitAgreement)
            } else if code?.kind == .login {
                Small(login != nil
                    ? "This code signs a new device in with your login. You are asked before it gets it."
                    : "This code signs a new device in. This Kultr isn’t signed in to a server itself, so it has no login to pass on.")
            }
            ButtonRow {
                Pill("Cancel") { onDone(false) }
                if ScanCode.possible && !knocking { Pill("Scan", icon: "qrcode.viewfinder", action: onScan) }
                Pill(
                    knocking ? "Connecting…" : code?.kind == .link ? "Link" : code?.kind == .login ? "Continue" : "Connect",
                    accent: true,
                    enabled: !knocking && usable
                ) { connect(code) }
            }
        }
        .onAppear {
            before = Set(devices.visits.shown.map(\.id))
            if devices.typedCode?.isEmpty == true { typing = true }
        }
        .onChange(of: devices.visits.shown.map(\.id)) { _, now in
            if let before, now.contains(where: { !before.contains($0) }) { onDone(true) }
        }
    }

    private func connect(_ code: TypedCode?) {
        let devices = AppGraph.shared.devices
        guard let code, !devices.visits.knocking, !devices.logins.looking else { return }
        typing = false
        devices.enter(code)
        if code.kind == .link { onDone(false) }
    }
}

/** "Sign in “iPhone”?": the login only leaves this device after a yes. */
private struct PassLogin: View {
    @Environment(\.kultr) private var theme
    let device: LoginCodes.NewDevice
    let login: PassedLogin
    let onDone: () -> Void

    var body: some View {
        let giving = AppGraph.shared.devices.logins.giving
        VStack(alignment: .leading, spacing: 14) {
            Text("Sign in “\(device.name)”?")
                .font(KFont.titleMedium)
                .foregroundStyle(theme.colors.ink)
            Text("It gets your login for \(ServerAddress.spoken(login.url)) and stays signed in. Say yes only if it is your own device and you have it in front of you.")
                .foregroundStyle(theme.colors.ink2)
                .fixedSize(horizontal: false, vertical: true)
            ButtonRow {
                Pill("No", enabled: !giving, action: onDone)
                Pill(giving ? "Signing in…" : "Yes, sign it in", icon: "checkmark", accent: true, enabled: !giving, action: give)
            }
        }
    }

    private func give() {
        let graph = AppGraph.shared
        let host = ServerAddress.spoken(login.url)
        Task {
            switch await graph.devices.logins.give(login) {
            case .signedIn:
                Haptics.success()
                graph.messages.show("“\(device.name)” is signed in.", .success)
            case .refused: graph.messages.show("“\(device.name)” got your login, but couldn’t sign in to \(host) with it.", .warning, long: true)
            case .silent: graph.messages.show("“\(device.name)” doesn’t answer any more.", .warning, long: true)
            }
            onDone()
        }
    }
}

// ----------------------------------------------------------------- camera --

/** The camera, until it sees one of Konnekt's codes. iOS asks for it the first time. */
struct ScanCode: View {
    @Environment(\.kultr) private var theme
    @Environment(\.scenePhase) private var phase
    let onType: () -> Void
    let onCancel: () -> Void
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)

    static var possible: Bool { AVCaptureDevice.default(for: .video) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch access {
            case .authorized:
                Text("Point the camera at the QR code the other device shows.")
                    .foregroundStyle(theme.colors.ink2)
                Camera(onText: read)
                    .aspectRatio(1, contentMode: .fit)
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: theme.radii.lg, style: .continuous))
                    .frame(maxWidth: 320)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Camera")
                Small(visitAgreement)
            case .notDetermined:
                ProgressView().frame(maxWidth: .infinity)
            default:
                Text("Kultr may not use the camera. Allow it in iOS Settings, or type the code in.")
                    .foregroundStyle(theme.colors.ink2)
            }
            ButtonRow {
                Pill("Cancel", action: onCancel)
                if access == .denied {
                    Pill("Open settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
                Pill("Type it instead", icon: "keyboard", action: onType)
            }
        }
        .task {
            guard access == .notDetermined else { return }
            _ = await AVCaptureDevice.requestAccess(for: .video)
            access = AVCaptureDevice.authorizationStatus(for: .video)
        }
        // Allowed in iOS's Settings in the meantime.
        .onChange(of: phase) { _, phase in
            if phase == .active { access = AVCaptureDevice.authorizationStatus(for: .video) }
        }
    }

    /** Whether it was one of Konnekt's. */
    private func read(_ text: String) -> Bool {
        guard let code = ConnectCrypto.readCode(text) else { return false }
        let devices = AppGraph.shared.devices
        Haptics.success()
        devices.typedCode = ConnectCrypto.showCode(code.code)
        // Whoever scans a code here means it; one of the person's own is confirmed first, and a new device before it gets a login.
        if code.kind != .link { devices.enter(code) }
        onType()
        return true
    }
}

/** Gives `onText` what it reads until that says it was the right one. */
private struct Camera: UIViewRepresentable {
    let onText: (String) -> Bool

    func makeUIView(context: Context) -> CameraView { CameraView(onText: onText) }
    func updateUIView(_ view: CameraView, context: Context) {}
    static func dismantleUIView(_ view: CameraView, coordinator: ()) { view.stop() }
}

private final class CameraView: UIView, AVCaptureMetadataOutputObjectsDelegate {
    override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    private let onText: (String) -> Bool
    private let session = AVCaptureSession()
    /** Starting the camera takes a moment, so not on the main thread. */
    private let queue = DispatchQueue(label: "app.kultr.camera")
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var turning: NSKeyValueObservation?
    private var found = false

    private var preview: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }

    init(onText: @escaping (String) -> Bool) {
        self.onText = onText
        super.init(frame: .zero)
        preview?.session = session
        preview?.videoGravity = .resizeAspectFill
        // Nothing is recorded, and what plays goes on.
        session.automaticallyConfiguresApplicationAudioSession = false
        let output = AVCaptureMetadataOutput()
        guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input), session.canAddOutput(output)
        else { return }
        session.addInput(input)
        session.addOutput(output)
        guard output.availableMetadataObjectTypes.contains(.qr) else { return }
        output.metadataObjectTypes = [.qr]
        output.setMetadataObjectsDelegate(self, queue: .main)
        let rotation = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: preview)
        self.rotation = rotation
        turning = rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] rotation, _ in
            let angle = rotation.videoRotationAngleForHorizonLevelPreview
            DispatchQueue.main.async { self?.turn(angle) }
        }
        queue.async { [session] in session.startRunning() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func turn(_ angle: CGFloat) {
        guard let connection = preview?.connection, connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
    }

    func stop() {
        turning = nil
        queue.async { [session] in session.stopRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !found, let text = objects.lazy.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
        if onText(text) {
            found = true
            stop()
        }
    }
}
