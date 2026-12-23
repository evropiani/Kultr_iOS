import SwiftUI

/*
 * Play on device: the button, the list of devices, letting new ones in, and
 * the settings.
 */

private func icon(for os: String) -> String {
    switch os {
    case "ios": return "iphone"
    case "android": return "candybarphone"
    case "desktop": return "laptopcomputer"
    default: return "globe"
    }
}

private let devicesPrivacy = "Your devices talk through Kultr's own messenger, which runs at Cloudflare. What they say is encrypted, so only your devices can read it. The messenger only sees that devices connect, when, and from which internet address. Your music and your server's password never go through it."

/** Opens the list of devices; lit while this iPhone controls one of them. */
struct DevicesButton: View {
    @Environment(\.kultr) private var theme

    var body: some View {
        let devices = AppGraph.shared.devices
        IconButton(
            icon: "laptopcomputer.and.iphone",
            tint: devices.controlling != nil ? theme.colors.accent : theme.colors.ink2,
            label: devices.controlledName.map { "Playing on \($0)" } ?? "Play on device"
        ) {
            Haptics.tap()
            devices.sheetOpen = true
        }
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

struct DevicesSheet: View {
    @Environment(\.kultr) private var theme
    let onDismiss: () -> Void

    var body: some View {
        let devices = AppGraph.shared.devices
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let request = devices.requests.first {
                    AllowDevice(request: request)
                } else if devices.phase == .confirming {
                    ConfirmLink(number: devices.number ?? "")
                } else {
                    HStack {
                        Text("Play on device")
                            .font(KFont.headlineSmall.weight(.semibold))
                            .foregroundStyle(theme.colors.ink)
                        Spacer()
                        TextButton("Done", action: onDismiss)
                    }
                    if devices.enabled {
                        if devices.phase == .ready { DeviceList(onPicked: onDismiss) }
                        VolumeRow()
                        Linking()
                    } else {
                        Text("Play music on another device that has Kultr open, and use this iPhone as its remote control: skip, seek, change the volume and the queue from here. Turn it on here and on your other devices.")
                            .foregroundStyle(theme.colors.ink2)
                        Text(devicesPrivacy)
                            .font(.footnote)
                            .foregroundStyle(theme.colors.ink3)
                        Pill("Turn on", accent: true) { devices.setEnabled(true) }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(theme.ease, value: devices.phase)
        .animation(theme.ease, value: devices.requests)
        .tint(theme.colors.accent)
        // Phones that iOS put to sleep still look connected until they are asked.
        .onAppear { devices.lookAround() }
    }
}

private struct DeviceList: View {
    let onPicked: () -> Void

    var body: some View {
        let graph = AppGraph.shared
        let devices = graph.devices
        let asleep = devices.known.filter { known in !devices.devices.contains { $0.id == known.id } }
        VStack(alignment: .leading, spacing: 4) {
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
            ForEach(devices.devices) { device in
                DeviceRow(
                    icon: icon(for: device.os),
                    name: device.name,
                    hint: hint(device),
                    active: devices.controlling == device.id,
                    busy: devices.busy == device.id,
                    enabled: devices.busy == nil && devices.controlling != device.id
                ) { devices.playOn(device.id) }
            }
            ForEach(asleep) { device in
                DeviceRow(icon: icon(for: device.os), name: device.name, hint: "Kultr isn't open there", enabled: false) {}
            }
            if devices.devices.isEmpty && asleep.isEmpty {
                NoDevices()
            }
        }
        .onChange(of: devices.controlling) { _, now in
            if now != nil { onPicked() }
        }
    }

    private func hint(_ device: LinkedDevice) -> String {
        guard let song = device.state?.song else { return "Ready" }
        let title = song.a.map { "\(song.t) · \($0)" } ?? song.t
        return device.isPlaying ? "Playing: \(title)" : "Paused: \(title)"
    }
}

private struct NoDevices: View {
    @Environment(\.kultr) private var theme

    var body: some View {
        Text("No other device yet. Open Kultr on another device and turn on “Play on device” there too. It has to be allowed here once.")
            .foregroundStyle(theme.colors.ink2)
            .padding(.top, 8)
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

/** The controlled device's volume, or Kultr's own on this iPhone, which the other devices can change too. */
private struct VolumeRow: View {
    @Environment(\.kultr) private var theme

    var body: some View {
        let devices = AppGraph.shared.devices
        let shown = devices.controlling == nil ? AppGraph.shared.player.volume : devices.volume
        if let shown {
            let title = devices.controlledName.map { "Volume on \($0)" } ?? "Kultr's volume on this iPhone"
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

/** Where linking stands, and what can be done about it: used in the sheet and in Settings. */
private struct Linking: View {
    @Environment(\.kultr) private var theme
    @State private var typing = false
    @State private var typed = ""
    @State private var confirming = false

    var body: some View {
        let devices = AppGraph.shared.devices
        VStack(alignment: .leading, spacing: 14) {
            if typing {
                entry
            } else {
                switch devices.phase {
                case .off: text("Sign in to a server or choose a music folder first.")
                case .connecting:
                    HStack(spacing: 10) {
                        ProgressView()
                        text("Connecting…")
                    }
                case .offline: text("No connection to the other devices right now. Kultr keeps trying.")
                case .asking: asking
                case .confirming: text("One of your devices let this one in.")
                case .denied:
                    text("This device was not allowed.")
                    Pill("Ask again") { devices.askAgain() }
                case .unlinked, .ready: linked
                }
            }
        }
        .onChange(of: devices.phase) { _, phase in
            if phase != .ready && phase != .unlinked { typing = false }
        }
        // A code works while it is on the screen.
        .onDisappear { devices.hideCode() }
        .confirmationDialog("Start a new group with only this iPhone?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Start new", role: .destructive) { devices.startOver() }
        } message: {
            Text("Your other devices will have to be allowed here again.")
        }
    }

    private func text(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(theme.colors.ink3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func big(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 30, weight: .bold, design: .monospaced))
            .foregroundStyle(theme.colors.ink)
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .textSelection(.enabled)
    }

    private var enterButton: some View {
        Pill("Enter a code", icon: "keyboard") {
            typed = ""
            typing = true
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
        if let number = devices.number { big(ConnectCrypto.showNumber(number)) }
        enterButton
        if !AppGraph.shared.isLocal {
            TextButton("I don't have those devices any more", color: theme.colors.ink2) { confirming = true }
        }
    }

    @ViewBuilder private var linked: some View {
        let devices = AppGraph.shared.devices
        if let code = devices.code {
            Text("On the other device, turn on “Play on device”, choose “Enter a code” and type this. It works for ten minutes, while this stays open.")
                .foregroundStyle(theme.colors.ink2)
            big(ConnectCrypto.showCode(code))
            Pill("Done") { devices.hideCode() }
        } else {
            text(
                AppGraph.shared.isLocal
                    ? "Link your devices with a code: show one here and type it in on the other device."
                    : "Devices signed in to the same Navidrome account find each other. Link any other device with a code."
            )
            HStack(spacing: 10) {
                Pill("Show a code", icon: "link") { devices.showCode() }
                enterButton
            }
        }
    }

    @ViewBuilder private var entry: some View {
        let code = ConnectCrypto.readCode(typed)
        Text("Type the code the other device shows under “Play on device”.")
            .foregroundStyle(theme.colors.ink2)
        TextField("XXXX-XXXX-XXXX", text: $typed)
            .font(.system(size: 20, weight: .semibold, design: .monospaced))
            .multilineTextAlignment(.center)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("Code")
            .onSubmit { link(code) }
        HStack(spacing: 10) {
            Pill("Cancel") { typing = false }
            Pill("Link", accent: true, enabled: code != nil) { link(code) }
        }
    }

    private func link(_ code: String?) {
        guard let code else { return }
        typing = false
        AppGraph.shared.devices.enterCode(code)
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
            Text("“\(request.name)” wants to be linked for “Play on device”. Your devices can then see what the others play and control them. Allow it only if it is yours and shows this number:")
                .foregroundStyle(theme.colors.ink2)
            ShownNumber(number: request.number)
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
            Text("A device let this one in for “Play on device”. Say yes only if you pressed “Allow” there yourself, and it showed this number:")
                .foregroundStyle(theme.colors.ink2)
            ShownNumber(number: number)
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

private struct ShownNumber: View {
    @Environment(\.kultr) private var theme
    let number: String

    var body: some View {
        Text(ConnectCrypto.showNumber(number))
            .font(.system(size: 34, weight: .bold, design: .monospaced))
            .foregroundStyle(theme.colors.ink)
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
    }
}

// --------------------------------------------------------------- settings --

/** Settings → Play on device. */
struct DevicesSettings: View {
    @Environment(\.kultr) private var theme
    @State private var name = ""
    @State private var removing: KnownDevice?

    var body: some View {
        let devices = AppGraph.shared.devices
        Form {
            Section {
                Toggle("Play on device", isOn: Binding(get: { devices.enabled }, set: { devices.setEnabled($0) }))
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
                    Linking().padding(.vertical, 6)
                }
                Section {
                    Text("Your other devices reach this iPhone while Kultr is open or playing. iOS puts Kultr to sleep soon after the music stops in the background. Music that plays on another device has no controls on the Lock Screen.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .settingsPage("Play on device")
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
