import SwiftUI

/*
 * Konnekt: the button, the two lists of devices, letting new ones in, and the
 * settings. Its codes are in DeviceCodes.swift.
 */

private func icon(for os: String) -> String {
    switch os {
    case "ios": return "iphone"
    case "android": return "candybarphone"
    case "desktop": return "laptopcomputer"
    default: return "globe"
    }
}

private let devicesPrivacy = "Your devices talk through Kultr’s own messenger, which runs at Cloudflare. What they say is encrypted, so only your devices can read it. The messenger only sees that devices connect, when, and from which internet address. Your music never goes through it, and your server’s password only when you sign a new device in with a code, locked for that device alone."

/** Opens the list of devices; lit while this iPhone controls one of them. */
struct DevicesButton: View {
    @Environment(\.kultr) private var theme

    var body: some View {
        let devices = AppGraph.shared.devices
        IconButton(
            icon: "laptopcomputer.and.iphone",
            tint: devices.controlling != nil ? theme.colors.accent : theme.colors.ink2,
            label: devices.controlledName.map { "Playing on \($0)" } ?? "Konnekt"
        ) {
            Haptics.tap()
            devices.sheetOpen = true
        }
    }
}

/** The same among the buttons at the top of Home. */
struct KonnektButton: View {
    @Environment(\.kultr) private var theme

    var body: some View {
        let devices = AppGraph.shared.devices
        Button {
            Haptics.tap()
            devices.sheetOpen = true
        } label: {
            Image(systemName: "laptopcomputer.and.iphone")
                .foregroundStyle(devices.controlling != nil ? theme.colors.accent : theme.colors.ink)
        }
        .accessibilityLabel(devices.controlledName.map { "Konnekt, playing on \($0)" } ?? "Konnekt")
    }
}

/** "Playing on Laptop", at the top of the player. */
struct PlayingOn: View {
    @Environment(\.kultr) private var theme

    var body: some View {
        if let name = AppGraph.shared.devices.controlledName {
            Button {
                Haptics.tap()
                AppGraph.shared.devices.sheetOpen = true
            } label: {
                Label("Playing on \(name)", systemImage: "laptopcomputer.and.iphone")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(theme.colors.accent)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(theme.colors.accentSoft))
            }
            .buttonStyle(PressableStyle())
        }
    }
}

// ------------------------------------------------------------------ sheet --

/** Lets the list of devices open over whatever it is put on, also when a new device asks to be linked or this one was let in. */
struct KonnektSheet: ViewModifier {
    @Environment(\.kultr) private var theme
    let active: Bool

    func body(content: Content) -> some View {
        let devices = AppGraph.shared.devices
        content.sheet(isPresented: Binding(
            get: { active && (devices.sheetOpen || !devices.requests.isEmpty || devices.phase == .confirming) },
            set: {
                guard !$0 else { return }
                devices.closeSheet()
                devices.ignoreRequests()
                devices.confirmLink(false)
            }
        )) {
            DevicesSheet { devices.closeSheet() }
                .environment(\.kultr, theme)
                .presentationDragIndicator(.visible)
                .presentationBackground(.regularMaterial)
        }
    }
}

private struct DevicesSheet: View {
    @Environment(\.kultr) private var theme
    let onDismiss: () -> Void
    @State private var scanning = false
    @State private var height = PresentationDetent.medium

    var body: some View {
        let devices = AppGraph.shared.devices
        // A code and the camera need the room.
        let tall = scanning || devices.visits.code != nil || devices.typedCode != nil
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let request = devices.requests.first {
                    AllowDevice(request: request)
                } else if devices.phase == .confirming {
                    ConfirmLink(number: devices.number ?? "")
                } else {
                    panel
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(theme.ease, value: devices.phase)
        .animation(theme.ease, value: devices.requests)
        .animation(theme.ease, value: devices.enabled)
        .animation(theme.ease, value: devices.visits.shown)
        .animation(theme.ease, value: tall)
        .tint(theme.colors.accent)
        .presentationDetents([.medium, .large], selection: $height)
        .onChange(of: tall, initial: true) { _, tall in
            if tall { height = .large }
        }
        // Phones that iOS put to sleep still look connected until they are asked.
        .onAppear { devices.lookAround() }
    }

    @ViewBuilder private var panel: some View {
        let graph = AppGraph.shared
        let devices = graph.devices
        HStack {
            Text("Konnekt")
                .font(KFont.headlineSmall.weight(.semibold))
                .foregroundStyle(theme.colors.ink)
            Spacer()
            TextButton("Done", action: onDismiss)
        }
        OnOff()
        Notice()
        if scanning {
            ScanCode(
                onType: {
                    scanning = false
                    if devices.typedCode == nil { devices.typedCode = "" }
                },
                onCancel: {
                    scanning = false
                    devices.typedCode = nil
                }
            )
        } else if devices.typedCode != nil {
            CodeEntry(onScan: { scanning = true }) { connected in
                devices.typedCode = nil
                devices.logins.leave()
                // Nothing else to do here for somebody who came to hear.
                if connected && graph.auth.active == nil { onDismiss() }
            }
        } else if let code = devices.visits.code {
            VisitCode(code: code)
        } else if devices.enabled {
            VolumeRow()
            MyDevices(onPicked: onDismiss)
            SharedDevices(onScan: { scanning = true })
        } else {
            Text("Play music on another device that has Kultr open, and use this iPhone as its remote control: skip, seek, change the volume and the queue from here. Turn it on here and on your other devices.")
                .foregroundStyle(theme.colors.ink2)
            Small(devicesPrivacy)
            EnterCode()
        }
    }
}

/** The switch, right in the player. */
private struct OnOff: View {
    @Environment(\.kultr) private var theme

    var body: some View {
        let devices = AppGraph.shared.devices
        Toggle(isOn: Binding(get: { devices.enabled }, set: { devices.setEnabled($0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(devices.enabled ? "Konnekt is on" : "Konnekt is off")
                    .font(KFont.bodyLarge.weight(.medium))
                    .foregroundStyle(theme.colors.ink)
                if devices.enabled && !devices.visits.shown.isEmpty {
                    Small("Turning it off disconnects shared devices.")
                }
            }
        }
        .tint(theme.colors.accent)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: theme.radii.lg, style: .continuous).fill(theme.colors.sand))
        .accessibilityLabel("Konnekt")
    }
}

/** What there is to say meanwhile: the messages at the top of the screen are behind the sheet. */
private struct Notice: View {
    @Environment(\.kultr) private var theme

    var body: some View {
        if let message = AppGraph.shared.messages.current {
            let colour: Color = switch message.kind {
            case .error: theme.colors.danger
            case .warning: theme.colors.warning
            default: theme.colors.ink
            }
            Text(message.text)
                .font(KFont.bodyMedium)
                .foregroundStyle(colour)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
        }
    }
}

struct Small: View {
    @Environment(\.kultr) private var theme
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(theme.colors.ink3)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct Heading: View {
    @Environment(\.kultr) private var theme
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(KFont.labelLarge.weight(.semibold))
            .foregroundStyle(theme.colors.ink2)
            .accessibilityAddTraits(.isHeader)
    }
}

/** Buttons beside each other, or below where they don't fit. */
struct ButtonRow<Buttons: View>: View {
    @ViewBuilder let buttons: Buttons

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { buttons }
            VStack(alignment: .leading, spacing: 10) { buttons }
        }
    }
}

private struct MyDevices: View {
    let onPicked: () -> Void

    var body: some View {
        let graph = AppGraph.shared
        let devices = graph.devices
        let mine = devices.devices.filter { $0.visit == nil }
        let away = devices.phase == .ready ? devices.known.filter { known in !mine.contains { $0.id == known.id } } : []
        VStack(alignment: .leading, spacing: 4) {
            Heading("My devices")
            DeviceRow(
                icon: "iphone",
                name: devices.name,
                hint: devices.controlling == nil && graph.player.state.isPlaying ? "This iPhone, playing" : "This iPhone",
                active: devices.controlling == nil,
                enabled: devices.controlling != nil && devices.busy == nil
            ) {
                devices.playHere()
                onPicked()
            }
            ForEach(mine) { Pick(device: $0) }
            ForEach(away) { device in
                DeviceRow(icon: icon(for: device.os), name: device.name, hint: "Kultr isn't open there", enabled: false) {}
            }
        }
        .onChange(of: devices.controlling) { _, now in
            if now != nil { onPicked() }
        }
        Linking(alone: mine.isEmpty && away.isEmpty)
    }
}

/** Devices that aren't the person's own, connected with a code until one of the two ends it. */
private struct SharedDevices: View {
    let onScan: () -> Void

    var body: some View {
        let devices = AppGraph.shared.devices
        VStack(alignment: .leading, spacing: 4) {
            Heading("Shared devices")
            ForEach(devices.visits.shown) { visit in
                HStack(spacing: 0) {
                    if let device = devices.devices.first(where: { $0.visit == visit.id }) {
                        Pick(device: device)
                    } else {
                        DeviceRow(
                            icon: icon(for: visit.peer.os),
                            name: visit.peer.name,
                            hint: visit.asleep ? "Kultr isn't open there right now" : "Connecting…",
                            enabled: false
                        ) {}
                    }
                    Disconnect(visit: visit)
                }
            }
        }
        VStack(alignment: .leading, spacing: 14) {
            if devices.visits.shown.isEmpty {
                Small("Play your music on somebody else's device, or theirs on this one. One of you shows a code, the other scans it or types it in. It works on other networks too, and nobody needs the other's login.")
            }
            ButtonRow {
                Pill("Show a code", icon: "qrcode") { devices.showVisitCode() }
                if ScanCode.possible { Pill("Scan a code", icon: "qrcode.viewfinder", action: onScan) }
                EnterCode()
            }
        }
    }
}

/** The ✕ beside a shared device's name. */
private struct Disconnect: View {
    @Environment(\.kultr) private var theme
    let visit: VisitShown

    var body: some View {
        IconButton(icon: "xmark", tint: theme.colors.ink2, size: 16, label: "Disconnect \(visit.peer.name)") {
            Haptics.tap()
            AppGraph.shared.devices.disconnect(visit.id)
        }
        .buttonStyle(.borderless)
    }
}

/** A device to pick: the music moves there, or this iPhone becomes its remote control. */
private struct Pick: View {
    let device: LinkedDevice

    var body: some View {
        let devices = AppGraph.shared.devices
        DeviceRow(
            icon: icon(for: device.os),
            name: device.name,
            hint: hint,
            active: devices.controlling == device.id,
            busy: devices.busy == device.id,
            enabled: devices.busy == nil && devices.controlling != device.id
        ) { devices.playOn(device.id) }
    }

    private var hint: String {
        guard let song = device.state?.song else { return "Ready" }
        let title = song.a.flatMap { $0.isEmpty ? nil : "\(song.t) · \($0)" } ?? song.t
        return device.isPlaying ? "Playing: \(title)" : "Paused: \(title)"
    }
}

private struct DeviceRow: View {
    @Environment(\.kultr) private var theme
    let icon: String
    let name: String
    let hint: String
    var active = false
    var busy = false
    var enabled = true
    let action: () -> Void

    var body: some View {
        let c = theme.colors
        Button {
            Haptics.select()
            action()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(active ? c.accent : c.ink2)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(KFont.bodyLarge.weight(.medium))
                        .foregroundStyle(active ? c.accent : c.ink)
                    Text(hint)
                        .font(KFont.bodySmall)
                        .foregroundStyle(c.ink3)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if busy {
                    ProgressView()
                } else if active {
                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(c.accent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: theme.radii.lg, style: .continuous).fill(active ? c.accentSoft : .clear))
            .contentShape(Rectangle())
            .opacity(enabled || active || busy ? 1 : 0.5)
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/** The controlled device's volume, or this iPhone's own, which the other devices can change too. */
private struct VolumeRow: View {
    @Environment(\.kultr) private var theme

    var body: some View {
        let devices = AppGraph.shared.devices
        let own = AppGraph.shared.volume
        let shown = devices.controlling == nil ? own.percent : devices.volume
        if let shown {
            let title = devices.controlledName.map { "Volume on \($0)" } ?? (own.isSystem ? "Volume on this iPhone" : "Kultr's volume on this iPhone")
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title).foregroundStyle(theme.colors.ink)
                    Spacer()
                    Text("\(Int(shown.rounded()))%").monospacedDigit().foregroundStyle(theme.colors.ink3)
                }
                .font(.subheadline)
                Slider(value: Binding(get: { shown }, set: { devices.setVolumeShown($0) }), in: 0...100) {
                    Text(title)
                } minimumValueLabel: {
                    Image(systemName: "speaker.fill").foregroundStyle(theme.colors.ink3)
                } maximumValueLabel: {
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(theme.colors.ink3)
                }
            }
        }
    }
}

// ---------------------------------------------------------------- linking --

/** Where linking the person's own devices stands, and what can be done about it: used in the sheet and in Settings. */
private struct Linking: View {
    @Environment(\.kultr) private var theme
    let alone: Bool
    @State private var confirming = false

    var body: some View {
        let devices = AppGraph.shared.devices
        VStack(alignment: .leading, spacing: 14) {
            switch devices.phase {
            case .off: Small("To link your own devices, sign in to a server or choose a music folder first.")
            case .connecting:
                HStack(spacing: 10) {
                    ProgressView()
                    Small("Connecting…")
                }
            case .offline: Small("No connection to the other devices right now. Kultr keeps trying.")
            case .asking: asking
            case .confirming: Small("One of your devices let this one in.")
            case .denied:
                Small("This device was not allowed.")
                Pill("Ask again") { devices.askAgain() }
            case .unlinked, .ready: linked
            }
        }
        // A code works while it is on the screen.
        .onDisappear { devices.hideCode() }
        .confirmationDialog("Start a new group with only this iPhone?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Start new", role: .destructive) { devices.startOver() }
        } message: {
            Text("Your other devices will have to be allowed here again.")
        }
    }

    @ViewBuilder private var asking: some View {
        let devices = AppGraph.shared.devices
        Group {
            if devices.number != nil {
                Text("One of your linked devices has to let this one in. Kultr asks there now; allow it if it shows this number:")
            } else if devices.unanswered {
                Text("Your linked devices don't answer. This works once Kultr is up to date on them too.")
            } else if devices.company {
                Text("Asking your linked devices…")
            } else {
                Text("One of your linked devices has to let this one in. Open Kultr there.")
            }
        }
        .foregroundStyle(theme.colors.ink2)
        if let number = devices.number { Big(ConnectCrypto.showNumber(number)) }
        EnterCode()
        if !AppGraph.shared.isLocal {
            TextButton("I don't have those devices any more", color: theme.colors.ink2) { confirming = true }
        }
    }

    @ViewBuilder private var linked: some View {
        let devices = AppGraph.shared.devices
        if let code = devices.code {
            Text("On your other device, turn on Konnekt, choose “Enter a code” and type this. It links the two for good. It works for ten minutes, while this stays open.")
                .foregroundStyle(theme.colors.ink2)
            Big(ConnectCrypto.showCode(code))
            Pill("Done") { devices.hideCode() }
        } else {
            if alone {
                Small(
                    AppGraph.shared.isLocal
                        ? "No other device yet. Turn on Konnekt on your other devices too, and link them with a code."
                        : "No other device yet. Turn on Konnekt on your other devices too: those signed in to the same Navidrome account find each other. Any other one is linked with a code."
                )
            }
            Pill("Link a device of yours", icon: "link") { devices.showCode() }
        }
    }
}

private struct EnterCode: View {
    var body: some View {
        Pill("Enter a code", icon: "keyboard") { AppGraph.shared.devices.openCodeEntry() }
    }
}

// ------------------------------------------------------------- letting in --

/** "Allow this device?", wherever Kultr is at the moment. */
private struct AllowDevice: View {
    @Environment(\.kultr) private var theme
    let request: JoinRequest

    var body: some View {
        let devices = AppGraph.shared.devices
        VStack(alignment: .leading, spacing: 16) {
            Text("Allow this device?")
                .font(KFont.headlineSmall.weight(.semibold))
                .foregroundStyle(theme.colors.ink)
            Text("“\(request.name)” wants to be linked for Konnekt. Your devices can then see what the others play and control them. Allow it only if it is yours and shows this number:")
                .foregroundStyle(theme.colors.ink2)
            Big(ConnectCrypto.showNumber(request.number))
            HStack(spacing: 10) {
                Spacer()
                Pill("Don't allow") { devices.answer(request.q, allow: false) }
                Pill("Allow", icon: "checkmark", accent: true) {
                    Haptics.success()
                    devices.answer(request.q, allow: true)
                }
            }
        }
    }
}

/** "Did you just allow this device?", on the one that was let in. */
private struct ConfirmLink: View {
    @Environment(\.kultr) private var theme
    let number: String

    var body: some View {
        let devices = AppGraph.shared.devices
        VStack(alignment: .leading, spacing: 16) {
            Text("Did you just allow this device?")
                .font(KFont.headlineSmall.weight(.semibold))
                .foregroundStyle(theme.colors.ink)
            Text("A device let this one in for Konnekt. Say yes only if you pressed “Allow” there yourself, and it showed this number:")
                .foregroundStyle(theme.colors.ink2)
            Big(ConnectCrypto.showNumber(number))
            HStack(spacing: 10) {
                Spacer()
                Pill("No") { devices.confirmLink(false) }
                Pill("Yes, link it", icon: "checkmark", accent: true) {
                    Haptics.success()
                    devices.confirmLink(true)
                }
            }
        }
    }
}

// --------------------------------------------------------------- settings --

/** Settings → Konnekt. */
struct DevicesSettings: View {
    @Environment(\.kultr) private var theme
    @State private var name = ""
    @State private var removing: KnownDevice?

    var body: some View {
        let devices = AppGraph.shared.devices
        Form {
            Section {
                Toggle("Konnekt", isOn: Binding(get: { devices.enabled }, set: { devices.setEnabled($0) }))
                    .tint(theme.colors.accent)
            } footer: {
                Text("Play music on another device that has Kultr open, or let other devices control this iPhone.\n\n" + devicesPrivacy)
            }
            if devices.enabled {
                Section {
                    TextField(DeviceCenter.defaultName, text: $name)
                        .submitLabel(.done)
                        .onSubmit { devices.rename(name) }
                } header: {
                    Text("Name of this iPhone")
                } footer: {
                    Text("What your other devices call it.")
                }
                if devices.phase == .ready && !devices.known.isEmpty {
                    Section("Linked devices") {
                        ForEach(devices.known) { device in
                            HStack(spacing: 14) {
                                Image(systemName: icon(for: device.os)).foregroundStyle(theme.colors.accent).frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name)
                                    Text(devices.devices.contains { $0.id == device.id } ? "Connected" : "Kultr isn't open there")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button { removing = device } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Remove \(device.name)")
                            }
                        }
                    }
                }
                Section("Link a device") {
                    Linking(alone: devices.known.isEmpty).padding(.vertical, 6)
                }
                Section {
                    ForEach(devices.visits.shown) { visit in
                        HStack(spacing: 14) {
                            Image(systemName: icon(for: visit.peer.os)).foregroundStyle(theme.colors.accent).frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(visit.peer.name)
                                Text(visit.here ? "Connected" : "Kultr isn't open there right now")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Disconnect(visit: visit)
                        }
                    }
                    Button("Open Konnekt") { devices.sheetOpen = true }
                } header: {
                    Text("Shared devices")
                } footer: {
                    Text("Somebody else's devices, connected with a code until one of you disconnects.")
                }
                Section {
                    Text("Your other devices reach this iPhone while Kultr is open or playing. iOS puts Kultr to sleep soon after the music stops in the background, unless a shared device gets its music straight from here. Music that plays on another device has no controls on the Lock Screen.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .settingsPage("Konnekt")
        .onAppear { name = devices.name }
        .onDisappear { devices.rename(name) }
        .confirmationDialog(
            "Remove \(removing?.name ?? "")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { device in
            Button("Remove", role: .destructive) { devices.removeDevice(device.id) }
        } message: { _ in
            Text("It can't see or control your other devices any more. Devices that don't have Kultr open right now have to be allowed once more.")
        }
    }
}
