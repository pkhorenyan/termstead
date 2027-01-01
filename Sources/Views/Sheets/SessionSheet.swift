import SwiftUI

/// Creates a session, or edits an existing one.
///
/// The reference mockup stacks this form into a single 1170pt column, which
/// cannot fit a sheet on an 800pt window without scrolling. The same fields are
/// laid out in two columns here — connection on the left, authentication and
/// the jump chain on the right — so nothing is hidden or scrolled away.
struct SessionSheet: View {
    enum Mode: Hashable {
        case create(parentGroupID: String?)
        case edit(sessionID: String)
    }

    static let contentSize = CGSize(width: 820, height: 648)
    private static let headerHeight: CGFloat = 60
    private static let footerHeight: CGFloat = 74
    private static let verticalInset: CGFloat = 20
    private static let columnWidth: CGFloat = 330
    /// The fields' width. Their scroll view is a lane wider, for the bar.
    static let protocolPickerWidth: CGFloat = 464
    private static let rightColumnWidth: CGFloat = 406
    private static let columnHeight = contentSize.height - headerHeight - footerHeight - 2 * verticalInset
    @State private var settingsOverflow = false
    private static let margin: CGFloat = 28

    @Environment(\.theme) private var theme
    @Environment(\.closeForm) private var close
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ConnectionStore.self) private var connectionStore

    var mode: Mode

    @State private var kind: SessionKind = .ssh
    @State private var name = ""
    @State private var attemptedSave = false
    @State private var editedName = false
    @State private var kubeconfigSource: KubeconfigSource = .file
    @State private var fileConfig = ""
    @State private var kubeconfigFileName: String?
    @State private var pastedConfig = ""
    private var kubeconfig: String { kubeconfigSource == .file ? fileConfig : pastedConfig }
    @State private var kubeError: String?
    @State private var validatingConfig = false
    @State private var configTask: Task<Void, Never>?
    @State private var serial = SerialOptions()
    @State private var customFormat = false
    @State private var devices: [String] = []
    @State private var devicePickerOpen = false
    @State private var deviceStatus = ""
    @State private var refreshCount = 0
    @State private var host = ""
    @State private var port = "22"
    @State private var user = ""
    @State private var icon: SessionIcon = .server
    @State private var parentID: String?
    @State private var authMode: SessionAuth = .password
    @State private var keyPath = Session.defaultKeyPath
    @State private var password = ""
    @State private var useVault = false
    @State private var profiles: [VaultProfile] = []
    @State private var profilesLoaded = false

    private func loadVaultProfiles() {
        guard !profilesLoaded else { return }
        profilesLoaded = true
        let saved = VaultProfile.profiles()
        profiles.append(contentsOf: saved.filter { profile in !profiles.contains { $0.id == profile.id } })
        if profileID == nil { profileID = profiles.first?.id }
    }
    @State private var profileID: UUID?
    @State private var accessTask: Task<Void, Never>?

    private func resetAccessTest() {
        accessTask?.cancel()
        accessTask = nil
        accessResult = nil
    }
    @State private var accessResult: Result<Void, any Error>?
    @State private var removePassword = false
    private var vaultProfile: VaultProfile? { profiles.first { $0.id == profileID } }

    private enum Authentication: String, Identifiable {
        case password = "Password", key = "Key", vault = "Vault"
        var id: Self { self }
    }

    private var authentication: some View {
        VStack(alignment: .leading, spacing: 6) {
            FormLabel("Authentication")
            SegmentedPicker(options: kind.usesSSHAuthentication ? [.password, .key, .vault] : [.password, .vault],
                            selection: Binding<Authentication>(get: {
                if vaultEnabled { return .vault }
                return kind.usesSSHAuthentication && authMode == .key ? .key : .password
            }, set: { choice in
                useVault = choice == .vault
                if useVault { loadVaultProfiles() }
                authMode = choice == .key || (useVault && signing && kind.usesSSHAuthentication) ? .key : .password
            }), label: \.rawValue, title: "Authentication method")
        }
    }
    private enum VaultMethod: String, CaseIterable, Identifiable {
        case password = "Password", certificate = "SSH Certificate"
        var id: Self { self }
    }

    @State private var signing = false
    @State private var signingMount = "ssh"
    @State private var signingRole = ""
    @State private var usernameField = ""
    @State private var vaultPath = ""
    @State private var vaultField = "password"
    private var vaultEnabled: Bool {
        useVault && (kind.usesSSHAuthentication || kind == .rdp || kind == .vnc)
    }
    private var vaultReference: VaultReference? {
        guard vaultEnabled, let vaultProfile else { return nil }
        if kind.usesSSHAuthentication && signing {
            return VaultReference(path: signingMount, profileID: vaultProfile.id, signingRole: signingRole)
        }
        let field = usernameField.trimmingCharacters(in: .whitespacesAndNewlines)
        return VaultReference(path: vaultPath, field: vaultField, profileID: vaultProfile.id,
                              usernameField: field.isEmpty ? nil : field)
    }
    @State private var passphrase = ""
    @State private var saveToKeychain = true
    @State private var pinToTop = false
    @State private var logs = false
    /// The session's own color: `nil` takes the group's (see `Session.colorID`).
    @State private var colorID: String?
    @State private var jumps: [JumpHost] = []
    /// What was typed into the hops' password fields. Never part of the model:
    /// on Save it goes to the Keychain (see `storeSecrets`) and nowhere else.
    @State private var jumpPasswords: [UUID: String] = [:]
    /// Edited in their own form (`PortForwardingSheet`); carried through a
    /// save here untouched.
    @State private var forwards: [PortForward] = []
    @State private var agentForwarding: SSHAgentForwarding = .inherit
    @State private var s3 = S3Options()
    @State private var endpoint = ""
    @State private var accessKey = ""
    @State private var s3Secret = ""
    @State private var sessionToken = ""
    @State private var keychainFailure = false
    @State private var rdp = RDPOptions()
    @State private var telnetLineEnding = TelnetLineEnding.crlf
    @State private var vnc = VNCOptions()
    @State private var vncFileAccess = VNCFileAccess()
    @State private var vncFileAccessEnabled = false
    @State private var vncFilePort = "22"
    @State private var vncFilePassword = ""
    @State private var vncFilePassphrase = ""
    /// The fixed size's fields, as typed; read into `rdp.display` on save.
    @State private var displayChoice: DisplayChoice = .fitTab
    @State private var fixedWidth = "1920"
    @State private var fixedHeight = "1080"
    /// Keychain accounts that already hold something, looked up when the form
    /// opens. Only their existence is read — the secrets never enter the UI.
    @State private var storedAccounts: Set<String> = []
    @State private var didLoad = false
    @State private var isGroupPickerOpen = false

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var editingSessionID: String? {
        if case .edit(let id) = mode { return id }
        return nil
    }

    private var groupOptions: [(id: String, name: String, depth: Int, colorID: String?)] {
        sessionStore.groupOptions()
    }

    private var groupColor: RGB? {
        guard let parentID else { return nil }
        return GroupColor.rgb(for: sessionStore.effectiveColorID(ofGroup: parentID))
    }

    /// What the session will show: its group's color when the group has one,
    /// otherwise its own (`GroupColor.sessionColorID`).
    private var sessionColor: RGB? {
        groupColor ?? GroupColor.rgb(for: colorID)
    }

    private var groupPath: [String] {
        guard let parentID else { return [] }
        return sessionStore.groupPath(parentID)
    }

    /// With no groups at all, saving creates the first one
    /// (`SessionStore.createSession`), and the field says so.
    private var groupName: String { groupPath.last ?? SessionStore.firstGroupName }

    @State private var reconnectCount = 0
    @State private var confirmsReconnect = false

    private func requestReconnect() {
        attemptedSave = true
        guard isValid else { return }
        reconnectCount = editingSessionID.flatMap { sessionStore.session($0) }.map {
            connectionStore.reconnectableTabs(for: $0).filter { $0.state.isRunning }.count
        } ?? 0
        if reconnectCount > 0 { confirmsReconnect = true }
        else { save(thenConnect: true) }
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(
                title: isEditing ? "Session settings" : "New session",
                horizontalPadding: 28
            ) {
                SegmentedPicker(options: SessionKind.allCases, selection: kindSelection,
                                label: \.label, title: "Session type", fontSize: 12.5)
                    .frame(width: Self.protocolPickerWidth)
            }
            .frame(height: Self.headerHeight)
            HStack(alignment: .top, spacing: 28) {
                connectionColumn.frame(width: Self.columnWidth)

                Group {
                    if kind == .kubernetes {
                        // The editor owns scrolling, including wheel and trackpad gestures.
                        VStack(spacing: 0) {
                            KubectlSetup()
                                .padding(.bottom, KubectlManager.shared.ready ? 0 : 12)
                            KubeconfigPreview(source: $kubeconfigSource, file: $fileConfig,
                                              fileName: $kubeconfigFileName, pasted: $pastedConfig, error: $kubeError,
                                              requiresConfig: attemptedSave && kubeconfig.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .frame(width: Self.rightColumnWidth, height: Self.columnHeight)
                    } else {
                        // The jump chain is the only part that grows without bound, so
                        // this column scrolls instead of stretching the sheet past the
                        // window and taking the footer buttons with it.
                        //
                        // The bar's lane is taken out of the right margin: the fields
                        // keep a fixed width, and the scroll view is one lane wider.
                        // A legacy scroller takes its lane only on overflow. Match the
                        // document width to the viewport so AppKit never centres it.
                        ScrollView {
                            authenticationColumn
                                .frame(width: Self.rightColumnWidth, alignment: .leading)
                                .onGeometryChange(for: Bool.self, of: { [height = Self.columnHeight] in
                                    $0.size.height > height
                                }) {
                                    settingsOverflow = $0
                                }
                                .frame(width: Self.rightColumnWidth + (settingsOverflow ? 0 : SlimScroller.lane),
                                       alignment: .leading)
                                .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
                        }
                    }
                }
                .frame(width: Self.rightColumnWidth + SlimScroller.lane, alignment: .leading)
            }
            // A short protocol must not change the vertical position of the
            // entire stack. Only the settings column scrolls when it grows.
            .frame(height: Self.columnHeight, alignment: .top)
            .padding(.leading, Self.margin)
            .padding(.trailing, Self.margin - SlimScroller.lane)
            .padding(.vertical, Self.verticalInset)

            footer.frame(height: Self.footerHeight)
        }
        .frame(width: Self.contentSize.width, height: Self.contentSize.height)
        .background(theme.chrome.color)
        .onAppear(perform: load)
        .onDisappear { configTask?.cancel() }
        .onChange(of: kind) { attemptedSave = false }
        .onChange(of: name) { if !name.isEmpty { editedName = true } }
        .onChange(of: kubeconfigSource) { kubeError = nil }
        .onChange(of: pastedConfig) { kubeError = nil }
        .alert("Could not save credentials in Keychain.", isPresented: $keychainFailure) {
            Button("OK") {}
        }
        .alert("Reconnect open tabs?", isPresented: $confirmsReconnect) {
            Button("Cancel", role: .cancel) {}
            Button("Save & Reconnect") { save(thenConnect: true) }
        } message: {
            Text("This will reconnect \(reconnectCount) open \(reconnectCount == 1 ? "tab" : "tabs") across all workspaces. Any running commands may stop.")
        }
    }

    // MARK: - Left column

    private var connectionColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            FormField(label: "Name", issue: attemptedSave || editedName ? nameIssue : nil) {
                SBTextField(text: $name, placeholder: "prod-web-03",
                            font: SBFont.ui(14))
            }

            if kind == .kubernetes {
                InsetNote(text: "Choose a file or paste a kubeconfig. Termstead stores the configuration in Keychain.")
            } else if kind == .serial {
                FormField(label: "Serial device",
                          issue: attemptedSave &&
                              !SerialOptions.validPath(host.trimmingCharacters(in: .whitespaces)) ? "Choose a device." : nil) {
                    SBTextField(text: $host, placeholder: "/dev/cu.usbserial…", font: SBFont.mono(13))
                }
                HStack(spacing: 8) {
                    Button("Choose device") {
                        refreshDevices()
                        devicePickerOpen = true
                    }
                    .popover(isPresented: $devicePickerOpen, arrowEdge: .bottom) {
                        deviceList
                    }
                    Button("Refresh") { refreshDevices() }
                }
                .buttonStyle(SecondaryButtonStyle(theme: theme, height: 34,
                                                  horizontalPadding: 14, fontSize: 13, filled: true))
                Text(deviceStatus)
                    .help("Choose a device to set its path. Connect to open the port.")
                    .font(SBFont.ui(12))
                    .foregroundStyle(theme.textMuted.color)
                .onAppear { refreshDevices() }
            } else if kind == .s3 {
                FormField(label: "Endpoint",
                          issue: attemptedSave &&
                              S3Options.endpoint(endpoint.trimmingCharacters(in: .whitespaces)) == nil ? "Enter a valid endpoint." : nil) {
                    SBTextField(text: $endpoint, placeholder: "https://storage.example.com", font: SBFont.mono(13))
                }
                FormField(label: "Bucket") {
                    SBTextField(text: $s3.bucket, placeholder: "Leave blank to list buckets", font: SBFont.mono(13))
                }
            } else {
                hostAndUser
            }

            VStack(alignment: .leading, spacing: 6) {
                FormLabel("Group")
                groupPicker
            }
            iconPicker
            colorAndPin
            Spacer(minLength: 0)
        }
    }

    private var hostAndUser: some View {
        Group {
            HStack(alignment: .bottom, spacing: 12) {
                FormField(label: "Host",
                          issue: attemptedSave &&
                              host.trimmingCharacters(in: .whitespaces).isEmpty ? "Enter a host." : nil) {
                    SBTextField(text: $host, placeholder: "10.0.1.14", font: SBFont.mono(13))
                }
                FormField(label: "Port") {
                    SBTextField(text: $port, placeholder: String(kind.defaultPort), font: SBFont.mono(13))
                }
                .frame(width: 84)
            }
            // Telnet has no user of its own: the server asks on screen.
            if kind != .telnet {
                FormField(label: kind == .vnc ? "User (ARD or TLS username login)" : "User") {
                    SBTextField(text: $user, placeholder: kind == .vnc ? "optional" : "deploy", font: SBFont.mono(13))
                }
            }
        }
    }

    /// A button that drops the same parent list the group settings sheet uses.
    /// `Menu` with a custom label collapses it, so this is a plain popover.
    /// With no groups there is nothing to pick — the popover came up as an
    /// empty frame, a lone dot — so the field only names the group to come.
    @ViewBuilder
    private var groupPicker: some View {
        if groupOptions.isEmpty {
            groupField(isPicker: false)
                .accessibilityElement(children: .combine)
        } else {
            groupPickerButton
        }
    }

    private func groupField(isPicker: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: groupColor == nil ? "folder" : "folder.fill")
                .font(.system(size: 11))
                .foregroundStyle((groupColor ?? theme.textMuted).color)
            if groupPath.count > 1 {
                Text(groupPath.dropLast().joined(separator: " / ") + " /")
                    .font(SBFont.ui(14))
                    .foregroundStyle(theme.textMuted.color)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Text(groupName)
                .font(SBFont.ui(14))
                .foregroundStyle(theme.text.color)
                .lineLimit(1)
            Spacer(minLength: 0)
            if isPicker {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(theme.textMuted.color)
            } else {
                Text("new group")
                    .font(SBFont.ui(12))
                    .foregroundStyle(theme.textMuted.color)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .frame(height: 36)
        .frame(maxWidth: .infinity)
        .background(FieldBackground(theme: theme))
        .contentShape(Rectangle())
    }

    private var groupPickerButton: some View {
        Button {
            isGroupPickerOpen.toggle()
        } label: {
            groupField(isPicker: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Group: \(groupName)")
        .popover(isPresented: $isGroupPickerOpen, arrowEdge: .bottom) {
            ScrollView {
                ParentGroupList(options: parentPickerOptions, selection: parentSelection,
                                showsFieldBackground: false)
                    .padding(10)
                    .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
            }
            .frame(width: 260)
            .frame(maxHeight: 280)
            .background(theme.elevated.color)
            .environment(\.theme, theme)
        }
    }

    private var parentPickerOptions: [ParentGroupList.ParentOption] {
        groupOptions.map {
            ParentGroupList.ParentOption(id: $0.id, label: $0.name,
                                         depth: $0.depth, colorID: $0.colorID)
        }
    }

    /// Selecting a group closes the popover; a session always has one.
    private var parentSelection: Binding<String?> {
        Binding(
            get: { parentID },
            set: { newValue in
                guard let newValue else { return }
                parentID = newValue
                isGroupPickerOpen = false
            }
        )
    }

    /// A plain `Grid`, not a `LazyVGrid`: in the form window the lazy grid kept
    /// its height but never made its cells, and the icons were simply missing
    /// (an image of the form rendered with `cacheDisplay` showed them, so only
    /// the real window gave it away). Twelve icons gain nothing from laziness.
    private var iconPicker: some View {
        let icons = SessionIcon.allCases
        let perRow = 6
        return VStack(alignment: .leading, spacing: 6) {
            FormLabel("Icon")
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(Array(stride(from: 0, to: icons.count, by: perRow)), id: \.self) { start in
                    GridRow {
                        ForEach(icons[start..<min(start + perRow, icons.count)]) { candidate in
                            iconButton(candidate)
                        }
                    }
                }
            }
        }
    }

    private func iconButton(_ candidate: SessionIcon) -> some View {
        let isOn = candidate == icon
        return Button { icon = candidate } label: {
            Image(systemName: candidate.symbolName)
                .font(.system(size: 14))
                .foregroundStyle(isOn ? (sessionColor ?? theme.accent).color
                                      : theme.textSecondary.color)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isOn ? (sessionColor?.tileFill ?? theme.accent.tileFill)
                                   : theme.field.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isOn ? (sessionColor ?? theme.accent).color
                                           : theme.border.color, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(candidate.label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// The session's color and the pin. A colored group sets the color of
    /// every session in it, so there the swatches give way to a note; the
    /// session's own color is kept, untouched, for when it moves out.
    private var colorAndPin: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                FormLabel("Color")
                Spacer(minLength: 0)
                if kind.hasTerminal {
                    Toggle(isOn: $logs) {
                        Text("Log to file")
                            .font(SBFont.ui(13))
                            .foregroundStyle(theme.text.color)
                    }
                    .toggleStyle(.checkbox)
                    .tint(theme.accent.color)
                    .help("Each tab of this session writes its output to the log folder (Settings ▸ Terminal ▸ Logs).")
                }
                Toggle(isOn: $pinToTop) {
                    Text("Pin to top")
                        .font(SBFont.ui(13))
                        .foregroundStyle(theme.text.color)
                }
                .toggleStyle(.checkbox)
                .tint(theme.accent.color)
            }
            if groupColor == nil {
                ColorSwatchRow(selection: $colorID, surface: theme.chrome,
                               inherited: nil, diameter: 24)
            } else {
                InsetNote(text: "Sessions in a colored group take its color. To give this one its own, move it out of the group.")
            }
        }
    }

    /// Switching the type carries the port and the icon along while they
    /// are still the other type's defaults; anything chosen by hand stays.
    private var kindSelection: Binding<SessionKind> {
        Binding(
            get: { kind },
            set: { new in
                guard new != kind else { return }
                if Int(port) == kind.defaultPort || port.isEmpty { port = String(new.defaultPort) }
                if icon == kind.defaultIcon { icon = new.defaultIcon }
                if new == .vnc, user == NSUserName() { user = "" }
                kind = new
            }
        )
    }

    // MARK: - Right column

    private var labDevice: String? {
        guard UserDefaults.standard.bool(forKey: "sb-sample"),
              let path = UserDefaults.standard.string(forKey: "sb-serial-device"),
              path.hasPrefix("/dev/ttys"), SerialOptions.validPath(path) else { return nil }
        return path
    }

    private func refreshDevices() {
        refreshCount += 1
        do {
            devices = try FileManager.default.contentsOfDirectory(atPath: "/dev")
                .filter { $0.hasPrefix("cu.") }.sorted().map { "/dev/" + $0 }
            if let labDevice, FileManager.default.fileExists(atPath: labDevice) {
                devices.insert(labDevice, at: 0)
            }
            let count = devices.count
            let result = count == 0 ? "No devices found" : "\(count) device" + (count == 1 ? "" : "s") + " found"
            deviceStatus = refreshCount == 1 ? result : result + " · Updated " + Date().formatted(date: .omitted, time: .standard)
            if !host.isEmpty && !devices.contains(host) { deviceStatus += " · Check path" }
        } catch {
            devices = []
            deviceStatus = "Could not read /dev. Enter a device path manually."
        }
    }

    private var deviceList: some View {
        Group {
            if devices.count > 6 {
                ScrollView { deviceRows }.frame(height: 280)
            } else {
                deviceRows
            }
        }
        .frame(width: 330)
        .background(theme.elevated.color)
        .environment(\.theme, theme)
    }

    private var deviceRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            if devices.isEmpty { FormLabel(deviceStatus) }
            ForEach(devices, id: \.self) { path in
                Button {
                    host = path
                    devicePickerOpen = false
                    refreshDevices()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: path == labDevice ? "network" : "cable.connector")
                        VStack(alignment: .leading, spacing: 3) {
                            if path == labDevice { Text("Lab switch").font(SBFont.ui(13, .medium)) }
                            Text(path).font(SBFont.mono(12)).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                        if path == host { Image(systemName: "checkmark") }
                    }
                    .foregroundStyle(theme.text.color)
                    .padding(9)
                    .modifier(SerialMenuHighlight(selected: path == host))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.padding(10)
    }

    private struct SerialMenuHighlight: ViewModifier {
        @Environment(\.theme) private var theme
        @State private var hovered = false
        let selected: Bool

        func body(content: Content) -> some View {
            content
                .background(RoundedRectangle(cornerRadius: 7)
                    .fill(hovered ? theme.selected.color : selected ? theme.selectedStrong.color : Color.clear))
                .onHover { hovered = $0 }
        }
    }

    private enum LineFormat: String, CaseIterable, Identifiable {
        case standard = "8N1", even = "7E1", twoStops = "8N2", custom = "Custom"
        var id: Self { self }

        init(_ options: SerialOptions) {
            switch (options.bits, options.parity, options.stop) {
            case (8, "None", 1): self = .standard
            case (7, "Even", 1): self = .even
            case (8, "None", 2): self = .twoStops
            default: self = .custom
            }
        }
    }

    private var lineFormat: Binding<LineFormat> {
        Binding(get: { customFormat ? .custom : LineFormat(serial) }, set: { format in
            customFormat = format == .custom
            guard !customFormat else { return }
            serial.bits = format == .even ? 7 : 8
            serial.parity = format == .even ? "Even" : "None"
            serial.stop = format == .twoStops ? 2 : 1
        })
    }

    private struct SerialDropdown<Value: Hashable>: View {
        @Environment(\.theme) private var theme
        @State private var isOpen = false
        @State private var dismissedByClick: Int?
        let title: String
        let options: [Value]
        @Binding var selection: Value
        let width: CGFloat
        let label: (Value) -> String

        var body: some View {
            Button {
                // AppKit dismisses the popover before delivering the same
                // click to its anchor. Only a new click should open it again.
                if let event = NSApp.currentEvent, event.type == .leftMouseUp,
                   event.eventNumber == dismissedByClick {
                    dismissedByClick = nil
                    return
                }
                dismissedByClick = nil
                isOpen.toggle()
            } label: {
                HStack {
                    Text(label(selection)).font(SBFont.mono(13))
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(theme.textMuted.color)
                }
                .foregroundStyle(theme.text.color)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(FieldBackground(theme: theme))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(label(selection))
            .popover(isPresented: Binding(get: { isOpen }, set: { showing in
                if !showing, let event = NSApp.currentEvent, event.type == .leftMouseDown {
                    dismissedByClick = event.eventNumber
                }
                isOpen = showing
            }),
                     attachmentAnchor: .point(.bottom),
                     arrowEdge: .bottom) {
                VStack(spacing: 2) {
                    ForEach(options, id: \.self) { option in
                        Button {
                            selection = option
                            isOpen = false
                        } label: {
                            HStack {
                                Text(label(option)).font(SBFont.mono(13))
                                Spacer()
                                if selection == option { Image(systemName: "checkmark") }
                            }
                            .foregroundStyle(theme.text.color)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .modifier(SerialMenuHighlight(selected: selection == option))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selection == option ? .isSelected : [])
                    }
                }
                .padding(8)
                .frame(width: width)
                .background(theme.elevated.color)
                .environment(\.theme, theme)
            }
        }
    }

    private func serialDropdown<Value: Hashable>(_ title: String, options: [Value],
                                                 selection: Binding<Value>, width: CGFloat = rightColumnWidth,
                                                 label: @escaping (Value) -> String) -> some View {
        SerialDropdown(title: title, options: options, selection: selection, width: width, label: label)
    }

    private var serialColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            FormField(label: "Baud rate") {
                serialDropdown("Baud rate", options: SerialOptions.rates, selection: $serial.baud,
                               label: String.init)
            }
            FormField(label: "Line format") {
                serialDropdown("Line format", options: LineFormat.allCases, selection: lineFormat,
                               label: \.rawValue)
                if lineFormat.wrappedValue == .custom {
                    HStack(spacing: 16) {
                        FormField(label: "Data bits") {
                            serialDropdown("Data bits", options: [7, 8], selection: $serial.bits,
                                           width: (Self.rightColumnWidth - 16) / 2, label: String.init)
                        }
                        FormField(label: "Stop bits") {
                            serialDropdown("Stop bits", options: [1, 2], selection: $serial.stop,
                                           width: (Self.rightColumnWidth - 16) / 2, label: String.init)
                        }
                    }
                    FormField(label: "Parity") {
                        serialDropdown("Parity", options: ["None", "Even", "Odd"], selection: $serial.parity, label: { $0 })
                    }
                } else {
                    Text("\(serial.bits) data bits · " + (serial.parity == "None" ? "No" : serial.parity)
                         + " parity · \(serial.stop) " + (serial.stop == 1 ? "stop bit" : "stop bits"))
                        .font(SBFont.ui(12))
                        .foregroundStyle(theme.textMuted.color)
                }
            }
            serialSegments("Flow control", options: ["None", "RTS/CTS", "XON/XOFF"], selection: $serial.flow)
            serialSegments("Enter sends", options: ["CR", "LF", "CRLF"], selection: $serial.ending)
            InsetNote(text: "Match the settings in your device manual. Press Enter to wake the console.")
        }
    }

    private struct SerialSegment: Identifiable, Hashable {
        let id: String
    }

    private func serialSegments(_ title: String, options: [String], selection: Binding<String>) -> some View {
        FormField(label: title) {
            SegmentedPicker(options: options.map(SerialSegment.init),
                            selection: Binding(get: { SerialSegment(id: selection.wrappedValue) },
                                               set: { selection.wrappedValue = $0.id }),
                            label: \.id, title: title)
        }
    }

    @ViewBuilder
    private var authenticationColumn: some View {
        if kind == .serial {
            serialColumn
        } else if kind == .s3 {
            s3Fields
        } else if kind == .vnc {
            VStack(alignment: .leading, spacing: 16) {
                authentication
                passwordFields
                InsetNote(text: "Use the server's VNC password, or a user and password for Apple Remote Desktop or TLS username login. Classic VNC passwords use only the first 8 bytes.")
                FormField(label: "Keyboard") {
                    SegmentedPicker(options: VNCOptions.Keyboard.allCases, selection: $vnc.keyboard,
                                    label: \.label, title: "Remote keyboard")
                }
                InsetNote(text: "Copy, paste and other Edit commands use Command on macOS and Control on Windows and Linux. App shortcuts stay local.")
                FormField(label: "Picture") {
                    SegmentedPicker(options: VNCOptions.Quality.allCases, selection: $vnc.quality,
                                    label: \.label, title: "VNC picture quality")
                }
                InsetNote(text: "Balanced uses full color and moderate compression. Sharp uses stronger compression. Fast uses fewer colors and lighter compression. All profiles avoid JPEG artifacts.")
                FormField(label: "Scale") {
                    Picker("Scale", selection: $vnc.zoom) {
                        Text("Fit tab").tag(0)
                        ForEach(VNCDesktop.zoomSteps, id: \.self) { Text("\($0)%").tag($0) }
                        if vnc.zoom != 0, !VNCDesktop.zoomSteps.contains(vnc.zoom) {
                            Text("\(vnc.zoom)%").tag(vnc.zoom)
                        }
                    }.labelsHidden()
                }
                checkbox("View only", isOn: $vnc.viewOnly)
                checkbox("Share clipboard", isOn: $vnc.clipboard)
                    .help("Share text with VNC servers. Transfer files through the SFTP sidebar.")
                if vnc.clipboard {
                    checkbox("Mac → server", isOn: $vnc.sendClipboard)
                    checkbox("Server → Mac", isOn: $vnc.receiveClipboard)
                }
                vncFileAccessSection
                checkbox("Reconnect after connection loss", isOn: $vnc.autoReconnect)
                FormField(label: "Transport") {
                    SegmentedPicker(options: VNCOptions.Security.allCases, selection: $vnc.security,
                                    label: \.label, title: "VNC transport security")
                }
                checkbox("Allow servers without authentication", isOn: $vnc.allowNoAuth)
                InsetNote(text: vnc.security == .tls
                    ? "Requires VeNCrypt with an X.509 server certificate, checked by macOS or explicitly trusted here. Anonymous TLS and plain connections are refused."
                    : "Standard VNC screen traffic is unencrypted. Use a trusted network or SSH jump hosts, or choose Require TLS if your server supports X.509 VeNCrypt.")
                jumpHostsSection
            }
        } else if kind == .rdp {
            rdpColumn
        } else if kind == .telnet {
            telnetColumn
        } else {
            VStack(alignment: .leading, spacing: 16) {
                authentication
                if authMode == .key && !vaultEnabled { keyFields } else { passwordFields }
                if kind == .ssh { agentForwardingSettings }
                jumpHostsSection
            }
        }
    }

    private var s3Identity: UUID? {
        guard let id = editingSessionID, let saved = sessionStore.session(id), saved.kind == .s3,
              saved.host == endpoint.trimmingCharacters(in: .whitespaces),
              saved.user == accessKey.trimmingCharacters(in: .whitespaces) else { return nil }
        return saved.persistentID
    }

    private var s3Fields: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Anonymous access", isOn: Binding(
                get: { s3.isAnonymous },
                set: { s3.anonymous = $0 }
            ))
            if s3.isAnonymous {
                Text("Read and download publicly accessible objects. Enter a bucket name.")
                    .font(SBFont.ui(12))
                    .foregroundStyle(theme.textSecondary.color)
            } else {
                FormField(label: "Access Key ID",
                          issue: attemptedSave &&
                              accessKey.trimmingCharacters(in: .whitespaces).isEmpty ? "Required" : nil) {
                    SBTextField(text: $accessKey, placeholder: "Access key", font: SBFont.mono(13))
                }
                secretField(label: "Secret Access Key", text: $s3Secret, placeholder: "Required",
                            account: s3Identity.map(S3Options.secretAccount), required: attemptedSave)
                VStack(alignment: .leading, spacing: 6) {
                    secretField(label: "Session Token", text: $sessionToken, placeholder: "Optional, for temporary credentials",
                                account: s3Identity.map(S3Options.tokenAccount))
                    Text("Termstead saves the secret key and token in Keychain.")
                        .font(SBFont.ui(12))
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            FormField(label: "Region") {
                SBTextField(text: $s3.region, placeholder: "us-east-1", font: SBFont.mono(13))
            }
            FormField(label: "Bucket addressing") {
                SegmentedPicker(options: S3Options.Addressing.allCases, selection: $s3.addressing,
                                label: \.rawValue, title: "Bucket addressing")
            }
            InsetNote(text: "Use an HTTPS endpoint without a bucket or path. HTTP is allowed on localhost for testing. If you cannot list buckets, enter the bucket name.")
            jumpHostsSection
        }
    }

    private var telnetColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            FormField(label: "Enter sends") {
                SegmentedPicker(options: TelnetLineEnding.allCases, selection: $telnetLineEnding,
                                label: \.rawValue, title: "Enter sends")
            }
            VStack(alignment: .leading, spacing: 12) {
                FormLabel("Login")
                InsetNote(text: "The server asks for its user and password in the terminal, as Telnet does. Nothing is stored.")
                InsetNote(text: "Telnet is not encrypted: what is typed, passwords included, crosses the network as it is. Use it for gear that speaks nothing else, on a network you trust. With jump hosts, ssh protects it as far as the last one, and the rest of the way is plain.")
            }
            jumpHostsSection
        }
    }

    /// A remote desktop logs in with a password, optionally in a domain;
    /// the jump hosts carry it over ssh as they would a shell.
    private var rdpColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            FormField(label: "Domain (optional)") {
                SBTextField(text: $rdp.domain, placeholder: "CORP", font: SBFont.mono(13))
            }
            authentication
            passwordFields

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    FormLabel("Display")
                    SegmentedPicker(options: DisplayChoice.allCases, selection: $displayChoice,
                                    label: \.label, title: "Display size")
                }
                if displayChoice == .fixed {
                    HStack(alignment: .bottom, spacing: 8) {
                        FormField(label: "Width") {
                            SBTextField(text: $fixedWidth, placeholder: "1920", font: SBFont.mono(13))
                        }
                        Text("×")
                            .font(SBFont.ui(14))
                            .foregroundStyle(theme.textMuted.color)
                            .frame(height: 36)
                        FormField(label: "Height") {
                            SBTextField(text: $fixedHeight, placeholder: "1080", font: SBFont.mono(13))
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    FormLabel("Zoom")
                    SegmentedPicker(options: RDPDesktop.zoomSteps.map(ZoomChoice.init), selection: zoomChoice,
                                    label: \.label, title: "Zoom", fontSize: 12)
                }
                checkbox("Sharp on Retina displays", isOn: $rdp.sharpOnRetina)
                InsetNote(text: "Sharp: Windows draws text and windows at the zoom itself. Linux servers (xrdp) ignore it and look small — turn Sharp off for them, and the picture is enlarged here instead.")
                checkbox("Share the clipboard: text and files", isOn: $rdp.clipboard)
                checkbox("Play sound", isOn: $rdp.sound)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    FormField(label: "Shared folder (optional)") {
                        SBTextField(text: $rdp.sharedFolder, placeholder: "None", font: SBFont.mono(13))
                    }
                    Button("Choose…") {
                        if let path = FolderPicker.choose(startingAt: rdp.sharedFolder) { rdp.sharedFolder = path }
                    }
                    .buttonStyle(SecondaryButtonStyle(theme: theme, height: 36,
                                                      horizontalPadding: 14, filled: true))
                }
                InsetNote(text: "The server sees this folder as a drive, and can read and write in it while connected.")
            }

            jumpHostsSection
        }
    }

    private func checkbox(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(SBFont.ui(13))
                .foregroundStyle(theme.text.color)
        }
        .toggleStyle(.checkbox)
        .tint(theme.accent.color)
    }

    /// A zoom step, for the segmented picker.
    struct ZoomChoice: Identifiable, Hashable {
        var percent: Int
        var id: Int { percent }
        var label: String { "\(percent)%" }
    }

    private var zoomChoice: Binding<ZoomChoice> {
        Binding(get: { ZoomChoice(percent: rdp.zoom) }, set: { rdp.zoom = $0.percent })
    }

    /// The picker's two choices; a fixed size's numbers live in their fields.
    enum DisplayChoice: String, CaseIterable, Identifiable {
        case fitTab, fixed
        var id: String { rawValue }
        var label: String { self == .fitTab ? "Fit to tab" : "Fixed size" }
    }

    private var keyFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 8) {
                FormField(label: "Key file") {
                    SBTextField(text: $keyPath, placeholder: Session.defaultKeyPath,
                                font: SBFont.mono(13))
                }
                Button("Choose…") {
                    if let path = KeyFilePicker.choose(startingAt: keyPath) { keyPath = path }
                }
                .buttonStyle(SecondaryButtonStyle(theme: theme, height: 36,
                                                  horizontalPadding: 14, filled: true))
            }

            secretField(label: "Key passphrase (optional)", text: $passphrase,
                        placeholder: "Ask on connect", account: passphraseAccount)
            keychainToggle
        }
    }

    private var passwordFields: some View {
        VStack(alignment: .leading, spacing: 12) {

            if vaultEnabled {
                if !profiles.isEmpty {
                    Picker("Vault profile", selection: $profileID) {
                        if vaultProfile == nil { Text("Missing Vault profile").tag(profileID) }
                        ForEach(profiles, id: \.id) { Text($0.title).tag(Optional($0.id)) }
                    }
                }
                if let vaultProfile {
                    Text(vaultProfile.address).font(SBFont.ui(12)).foregroundStyle(theme.textSecondary.color)
                    if SessionStore.labVaultProfiles.contains(where: { $0.id == vaultProfile.id }) {
                        InsetNote(text: "Lab Vault is available only for local test servers.")
                    }
                    if kind.usesSSHAuthentication {
                        FormField(label: "Vault credentials") {
                            SegmentedPicker(options: VaultMethod.allCases, selection: Binding<VaultMethod>(get: {
                                signing ? .certificate : .password
                            }, set: { method in
                                signing = method == .certificate
                                authMode = signing ? .key : .password
                            }), label: \.rawValue, title: "Vault credentials")
                        }
                    }
                    if kind.usesSSHAuthentication && signing {
                        keyFields
                        HStack {
                            FormField(label: "SSH mount") {
                                SBTextField(text: $signingMount, placeholder: "ssh", font: SBFont.mono(13))
                            }
                            FormField(label: "Role") {
                                SBTextField(text: $signingRole, placeholder: "developers", font: SBFont.mono(13))
                            }
                        }
                    } else {
                        FormField(label: "KV v2 secret path") {
                            SBTextField(text: $vaultPath, placeholder: "secret/servers/web-01", font: SBFont.mono(13))
                        }
                        Text("Enter the key names from the Vault secret. Leave the username key blank to use the session user.")
                            .font(SBFont.ui(12))
                            .foregroundStyle(theme.textMuted.color)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            FormField(label: "Username key") {
                                SBTextField(text: $usernameField, placeholder: "Use session user", font: SBFont.ui(13))
                            }
                            FormField(label: "Password key") {
                                SBTextField(text: $vaultField, placeholder: "password", font: SBFont.ui(13))
                            }
                        }
                    }
                    HStack {
                        Button(vaultProfile.usesOIDC ? "Sign in & Test Access" : "Test Access") {
                            guard let reference = vaultReference else { return }
                            let keyPath = self.keyPath
                            let user = self.user
                            accessResult = nil
                            accessTask = Task {
                                defer { if !Task.isCancelled { accessTask = nil } }
                                do {
                                    _ = try await vaultProfile.credentials(for: reference, keyPath: keyPath, user: user)
                                    if !Task.isCancelled && reference == vaultReference { accessResult = .success(()) }
                                } catch {
                                    if !Task.isCancelled && reference == vaultReference { accessResult = .failure(error) }
                                }
                            }
                        }.disabled(accessTask != nil || vaultReference?.valid != true)
                        if accessTask != nil { ProgressView().controlSize(.small) }
                    }
                    switch accessResult {
                    case .success:
                        Text("Access verified").font(SBFont.ui(12)).foregroundStyle(theme.ansiGreen.color)
                    case .failure(let error):
                        Text(error.localizedDescription).font(SBFont.ui(12)).foregroundStyle(theme.ansiRed.color)
                    case nil:
                        EmptyView()
                    }
                    if let account = sessionPasswordAccount, storedAccounts.contains(account) {
                        checkbox("Remove saved password from Keychain", isOn: $removePassword)
                    }
                } else {
                    InsetNote(text: "Choose a Vault profile in Settings → Integrations.")
                }
            } else {
                secretField(label: "Password", text: $password, placeholder: "Ask on connect",
                            account: sessionPasswordAccount)
                keychainToggle
                if kind.usesSSHAuthentication && !saveToKeychain && !password.isEmpty {
                    InsetNote(text: isEditing
                        ? "Save & reconnect uses this password once. Save alone discards it."
                        : "Save & connect uses this password once. Save alone discards it.")
                }
            }
        }
        .onChange(of: vaultReference) { resetAccessTest() }
        .onChange(of: keyPath) { resetAccessTest() }
        .onChange(of: user) { resetAccessTest() }
        .onDisappear { resetAccessTest() }
    }

    private var vncFileAccessSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            FormLabel("File transfer")
            InsetNote(text: "To upload or download files through SFTP, enable SSH access here inside this VNC session. The Files sidebar then browses the same computer beside the desktop. No separate SSH session or terminal tab is needed. VNC and SSH sign in separately.")
            if vnc.fileSSHSessionID == nil || vncFileAccessEnabled {
                checkbox("Enable SSH file transfer (SFTP)", isOn: $vncFileAccessEnabled)
            }
            if vncFileAccessEnabled {
                HStack(alignment: .bottom, spacing: 8) {
                    FormField(label: "SSH host") {
                        SBTextField(text: $vncFileAccess.host, placeholder: "Same as VNC host", font: SBFont.mono(13))
                    }
                    FormField(label: "SSH port") {
                        SBTextField(text: $vncFilePort, placeholder: "22", font: SBFont.mono(13))
                    }
                    .frame(width: 84)
                }
                FormField(label: "SSH user") {
                    SBTextField(text: $vncFileAccess.user, placeholder: "Remote account", font: SBFont.mono(13))
                }
                FormField(label: "SSH authentication") {
                    SegmentedPicker(options: SessionAuth.allCases, selection: $vncFileAccess.auth,
                                    label: \.label, title: "SSH authentication method")
                }
                if vncFileAccess.auth == .key {
                    HStack(alignment: .bottom, spacing: 8) {
                        FormField(label: "SSH key file") {
                            SBTextField(text: $vncFileAccess.keyPath, placeholder: Session.defaultKeyPath,
                                        font: SBFont.mono(13))
                        }
                        Button("Choose…") {
                            if let path = KeyFilePicker.choose(startingAt: vncFileAccess.keyPath) {
                                vncFileAccess.keyPath = path
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle(theme: theme, height: 36,
                                                          horizontalPadding: 14, filled: true))
                    }
                    secretField(label: "SSH key passphrase (optional)", text: $vncFilePassphrase,
                                placeholder: "Ask on connect", account: vncFilePassphraseAccount)
                } else {
                    secretField(label: "SSH password", text: $vncFilePassword,
                                placeholder: "Ask on connect", account: vncFilePasswordAccount)
                }
                InsetNote(text: "SSH uses this VNC session's jump hosts. Leave SSH host blank if it is the same computer; SSH often uses a different user and port from VNC.")
            } else if let id = vnc.fileSSHSessionID {
                let linked = sessionStore.sessions.values.first { $0.persistentID == id && $0.kind == .ssh }
                InsetNote(text: "File transfer currently uses the saved SSH session \"\(linked?.id ?? "(missing)")\". To keep the settings inside VNC instead, copy its SSH address below, then check the jump route and credentials before saving.")
                Button("Copy SSH address into this VNC session") {
                    if let linked {
                        vncFileAccess.host = linked.host
                        vncFilePort = String(linked.port)
                        vncFileAccess.user = linked.user
                        vncFileAccess.auth = linked.auth
                        vncFileAccess.keyPath = linked.keyPath
                    }
                    vncFileAccessEnabled = true
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.accent.color)
                Button("Stop using saved SSH settings") { vnc.fileSSHSessionID = nil }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.accent.color)
            }
        }
    }

    private var keychainToggle: some View {
        checkbox("Save to Keychain", isOn: $saveToKeychain)
    }

    /// A password-like field that knows whether the Keychain already has a value
    /// for it. An empty field then means "keep what is stored", not "none".
    private func secretField(label: String, text: Binding<String>, placeholder: String,
                             account: String?, required: Bool = false) -> some View {
        let isStored = account.map(storedAccounts.contains) ?? false
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                FormLabel(label, issue: required && !isStored && text.wrappedValue.isEmpty ? "Required" : nil)
                Spacer(minLength: 0)
                if isStored, let account {
                    Button("Forget") {
                        KeychainStore.shared.delete(account)
                        storedAccounts.remove(account)
                    }
                    .buttonStyle(.plain)
                    .font(SBFont.ui(12))
                    .foregroundStyle(theme.accent.color)
                    .accessibilityLabel("Remove the saved \(label.lowercased()) from the Keychain")
                }
            }
            SBTextField(text: text, placeholder: isStored ? "Saved in Keychain" : placeholder,
                        font: SBFont.ui(14), isSecure: true)
        }
    }

    // MARK: - Keychain accounts

    /// Named after the session as it is saved; a new session has no account
    /// to show as stored yet.
    private var sessionPasswordAccount: String? {
        editingSessionID.map(SSHLaunch.sessionPasswordAccount)
    }

    private var passphraseAccount: String? {
        let path = keyPath.trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? nil : SSHLaunch.passphraseAccount(forKey: path)
    }

    private var vncFilePasswordAccount: String? {
        editingSessionID.flatMap { sessionStore.session($0)?.persistentID }
            .map(SSHLaunch.vncFilePasswordAccount)
    }

    private var vncFilePassphraseAccount: String? {
        let path = vncFileAccess.keyPath.trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? nil : SSHLaunch.passphraseAccount(forKey: path)
    }

    private var agentForwardingSettings: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                SegmentedPicker(options: SSHAgentForwarding.allCases, selection: $agentForwarding,
                                label: { $0.label }, title: "SSH agent forwarding")
                HStack(spacing: 10) {
                    Text("Use your Mac’s SSH keys to sign in from this server.")
                        .font(SBFont.ui(12))
                        .foregroundStyle(theme.textSecondary.color)
                    Spacer(minLength: 0)
                    AgentKeysButton(title: "View agent keys", requested: agentForwarding == .on)
                }
                if agentForwarding == .on {
                    InsetNote(text: "Only enable this for trusted servers. Anyone with access to the forwarded agent can use your keys to sign in as you.")
                }
            }
            .padding(.top, 12)
        } label: {
            HStack(spacing: 8) {
                Text("SSH Agent Forwarding")
                    .font(SBFont.ui(13, .medium))
                    .foregroundStyle(theme.textSecondary.color)
                Spacer(minLength: 0)
                Text(agentForwarding.label)
                    .font(SBFont.ui(12))
                    .foregroundStyle(theme.textFaint.color)
            }
        }
        .disclosureGroupStyle(AgentForwardingDisclosureStyle(color: theme.textSecondary.color))
    }

    private struct AgentForwardingDisclosureStyle: DisclosureGroupStyle {
        let color: Color

        func makeBody(configuration: Configuration) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    configuration.isExpanded.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(color)
                            .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        configuration.label
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
                if configuration.isExpanded {
                    configuration.content
                }
            }
        }
    }

    private var jumpHostsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Jump hosts")
                    .font(SBFont.ui(13, .semibold))
                    .foregroundStyle(theme.text.color)
                Text("ProxyJump, in order")
                    .font(SBFont.ui(12))
                    .foregroundStyle(theme.textFaint.color)
                Spacer(minLength: 0)
            }

            if jumps.isEmpty {
                InsetNote(text: "Direct connection, no intermediate hosts.")
            }

            ForEach(Array(jumps.enumerated()), id: \.element.id) { index, _ in
                jumpRow(index: index, hop: $jumps[index])
            }

            Button {
                jumps.append(JumpHost(host: ""))
            } label: {
                Label("Add jump host", systemImage: "plus")
                    .labelStyle(InlineIconLabelStyle(spacing: 6, iconSize: 11))
            }
            .buttonStyle(DashedButtonStyle(theme: theme, fontSize: 12.5))

            routeSummary
        }
        .padding(.top, 16)
        .overlay(alignment: .top) { Divider1(theme.border) }
    }

    /// The address on top, then how this hop authenticates, then whatever that
    /// choice needs. A bastion often takes a different key from the host behind
    /// it, so the chain cannot assume one credential all the way down.
    /// One hop, laid out like the session's own fields: Host with its Port
    /// beside it, User beneath, then authentication — labelled, rather than
    /// squeezed onto one line. A header row names the hop and carries the move
    /// and remove buttons at its right edge; the fields below run the full
    /// width of the column, flush with the number and the "Add jump host" button.
    private func jumpRow(index: Int, hop: Binding<JumpHost>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: Self.hopNumberGap) {
                Text("\(index + 1)")
                    .font(SBFont.ui(11.5, .semibold))
                    .foregroundStyle(theme.text.color)
                    .frame(width: Self.hopNumberSize, height: Self.hopNumberSize)
                    .background(Circle().fill(theme.selected.color))
                Text("Jump host")
                    .font(SBFont.ui(13, .semibold))
                    .foregroundStyle(theme.text.color)
                Spacer(minLength: 0)
                hopButtons(index: index, hop: hop)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .bottom, spacing: 12) {
                    FormField(label: "Host") {
                        SBTextField(text: hop.host, placeholder: "bastion-01 or a saved session",
                                    font: SBFont.mono(13))
                    }
                    .accessibilityLabel("Host for jump host \(index + 1)")
                    FormField(label: "Port") {
                        SBTextField(text: portBinding(hop), placeholder: "22", font: SBFont.mono(13))
                    }
                    .frame(width: 84)
                    .accessibilityLabel("Port for jump host \(index + 1)")
                }

                FormField(label: "User") {
                    SBTextField(text: hop.user, placeholder: "ssh default", font: SBFont.mono(13))
                }
                .accessibilityLabel("User for jump host \(index + 1)")

                FormField(label: "Authentication") {
                    SegmentedPicker(options: JumpHost.Auth.allCases,
                                    selection: hop.auth,
                                    label: hopAuthLabel,
                                    title: "Auth for jump host \(index + 1)",
                                    height: 28, fontSize: 12.5,
                                    segmentCornerRadius: 6, cornerRadius: 9)
                }

                jumpCredentials(index: index, hop: hop)
            }
        }
        .padding(.vertical, 6)
    }

    /// A remote desktop's or a Telnet server's own login means nothing to
    /// ssh, so there the hop's first choice is ssh's default — or the saved
    /// session's, for a hop named after one — rather than "the same as this
    /// session".
    private func hopAuthLabel(_ auth: JumpHost.Auth) -> String {
        !kind.usesSSHAuthentication && auth == .session ? "Default" : auth.shortLabel
    }

    private static let hopNumberSize: CGFloat = 22
    private static let hopNumberGap: CGFloat = 8

    /// Move up, move down and remove, at the right end of the hop's header.
    private func hopButtons(index: Int, hop: Binding<JumpHost>) -> some View {
        HStack(spacing: 6) {
            moveButton(index: index, by: -1)
            moveButton(index: index, by: 1)

            Button {
                let id = hop.wrappedValue.id
                jumps.removeAll { $0.id == id }
                jumpPasswords[id] = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.textSecondary.color)
            }
            .buttonStyle(IconButtonStyle(theme: theme, size: CGSize(width: 28, height: 28),
                                         cornerRadius: 8, bordered: true, borderColor: theme.border))
            .accessibilityLabel("Remove jump host \(index + 1)")
        }
    }

    /// Swaps the hop with its neighbour; disabled at either end of the chain.
    private func moveButton(index: Int, by offset: Int) -> some View {
        let target = index + offset
        let enabled = jumps.indices.contains(target)
        return Button {
            guard jumps.indices.contains(target) else { return }
            jumps.swapAt(index, target)
        } label: {
            Image(systemName: offset < 0 ? "arrow.up" : "arrow.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle((enabled ? theme.textSecondary : theme.disabled).color)
        }
        .buttonStyle(IconButtonStyle(theme: theme, size: CGSize(width: 28, height: 28),
                                     cornerRadius: 8, bordered: true, borderColor: theme.border))
        .disabled(!enabled)
        .accessibilityLabel("Move jump host \(index + 1) \(offset < 0 ? "up" : "down")")
    }

    /// Digits only; an empty field means "the default", not port 0.
    private func portBinding(_ hop: Binding<JumpHost>) -> Binding<String> {
        Binding(
            get: { hop.wrappedValue.port.map(String.init) ?? "" },
            set: { hop.wrappedValue.port = Int($0.filter(\.isNumber).prefix(5)) }
        )
    }

    @ViewBuilder
    private func jumpCredentials(index: Int, hop: Binding<JumpHost>) -> some View {
        switch hop.wrappedValue.auth {
        case .session:
            EmptyView()

        case .key:
            HStack(alignment: .bottom, spacing: 8) {
                FormField(label: "Key file") {
                    SBTextField(text: hop.keyPath, placeholder: Session.defaultKeyPath,
                                font: SBFont.mono(13))
                }
                Button("Choose…") {
                    if let path = KeyFilePicker.choose(startingAt: hop.wrappedValue.keyPath) {
                        hop.wrappedValue.keyPath = path
                    }
                }
                .buttonStyle(SecondaryButtonStyle(theme: theme, height: 36,
                                                  horizontalPadding: 14, filled: true))
            }
            .accessibilityLabel("Key file for jump host \(index + 1)")

        case .password:
            secretField(label: "Password", text: passwordBinding(for: hop.wrappedValue.id),
                        placeholder: "Ask on connect",
                        account: SSHLaunch.hopPasswordAccount(hop.wrappedValue.id))
                .accessibilityLabel("Password for jump host \(index + 1)")
        }
    }

    private var routeSummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Route")
                    .font(SBFont.ui(11.5))
                    .foregroundStyle(theme.textFaint.color)
                Spacer()
                if kind == .ssh && agentForwarding == .on {
                    AgentKeysButton(title: "Agent", requested: true)
                }
            }

            FlowRow(spacing: 6, lineSpacing: 6) {
                chip("this Mac", background: theme.elevated, foreground: theme.textSecondary)
                ForEach(jumps) { jump in
                    Text("→").foregroundStyle(theme.textMuted.color).font(SBFont.mono(12))
                    chip(jump.hostPart, background: theme.elevated, foreground: theme.text)
                }
                Text("→").foregroundStyle(theme.textMuted.color).font(SBFont.mono(12))
                let destination = kind == .s3 ? S3Options.endpoint(endpoint)?.host ?? endpoint : host
                chip(destination.isEmpty ? "…" : destination,
                     background: theme.accent, foreground: theme.accent, tinted: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FieldBackground(theme: theme))
    }

    private func chip(_ text: String, background: RGB, foreground: RGB, tinted: Bool = false) -> some View {
        Text(text)
            .font(SBFont.mono(12))
            .foregroundStyle(tinted ? theme.accentHover.color : foreground.color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(tinted ? background.tileFill : background.color)
            )
    }

    /// Kept out of `jumps` on purpose — see `jumpPasswords`.
    private func passwordBinding(for id: UUID) -> Binding<String> {
        Binding(
            get: { jumpPasswords[id] ?? "" },
            set: { jumpPasswords[id] = $0 }
        )
    }

    // MARK: - Footer

    private var footer: some View {
        let saveDisabled = validatingConfig || (kind == .kubernetes && !KubectlManager.shared.ready)
        return HStack(spacing: 10) {
            Button("Cancel") { close() }
                .buttonStyle(SecondaryButtonStyle(theme: theme, height: 36,
                                                  horizontalPadding: 16, fontSize: 13.5))
            if attemptedSave && !isValid && !validatingConfig && nameIssue == nil && kind != .kubernetes {
                validationMessage("Check the required connection settings.")
            }
            if kind == .kubernetes && validatingConfig {
                ProgressView().controlSize(.small)
                Text("Checking kubeconfig…").font(SBFont.ui(12))
            }
            Spacer(minLength: 0)
            Button("Save") { save(thenConnect: false) }
                .buttonStyle(SecondaryButtonStyle(theme: theme, height: 36,
                                                  horizontalPadding: 16, fontSize: 13.5, filled: true))
                .disabled(saveDisabled)
                .opacity(saveDisabled ? 0.45 : 1)
            Button(isEditing ? "Save & reconnect" : "Save & connect", action: requestReconnect)
                .buttonStyle(PrimaryButtonStyle(theme: theme, height: 36,
                                                horizontalPadding: 18, fontSize: 13.5))
                .disabled(saveDisabled)
                .opacity(saveDisabled ? 0.45 : 1)
        }
        .padding(.horizontal, 28)
        .padding(.top, 16)
        .padding(.bottom, 22)
        .overlay(alignment: .top) { Divider1(theme.border) }
    }

    private func validationMessage(_ message: String) -> some View {
        Text(message).font(SBFont.ui(12)).foregroundStyle(theme.ansiRed.color)
    }

    private var nameIssue: String? {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        if trimmedName.isEmpty { return "Enter a session name." }
        if trimmedName != editingSessionID && sessionStore.session(trimmedName) != nil {
            return "This session name is already in use."
        }
        return nil
    }

    private var isValid: Bool {
        guard nameIssue == nil else { return false }
        if kind == .kubernetes {
            return KubectlManager.shared.ready && !validatingConfig && !kubeconfig.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if kind == .serial {
            return serial.valid && SerialOptions.validPath(host.trimmingCharacters(in: .whitespaces))
        }
        if kind == .s3 {
            let saved = s3Identity.map(S3Options.secretAccount).map(storedAccounts.contains) ?? false
            return S3Options.endpoint(endpoint.trimmingCharacters(in: .whitespaces)) != nil &&
                (s3.isAnonymous || (!accessKey.trimmingCharacters(in: .whitespaces).isEmpty &&
                (saved || !s3Secret.isEmpty))) && s3.valid
        }
        if vaultReference?.signsKey == true && (user.isEmpty || keyPath.isEmpty) { return false }
        if vaultEnabled && SessionStore.labVaultProfiles.contains(where: { $0.id == profileID }) {
            let expectedPort = kind == .rdp ? 3390 : kind == .vnc ? 5901 : 2201
            if host != "127.0.0.1" || Int(port) != expectedPort { return false }
        }
        return (!vaultEnabled || vaultReference?.valid == true) && !host.trimmingCharacters(in: .whitespaces).isEmpty
            && (!vncFileAccessEnabled || kind != .vnc ||
                ((1...65535).contains(Int(vncFilePort) ?? 0)
                 && !vncFileAccess.user.trimmingCharacters(in: .whitespaces).isEmpty))
    }

    // MARK: - Loading and saving

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        if DevelopmentLaunch.isActive && UserDefaults.standard.bool(forKey: "sb-sample") {
            profiles = SessionStore.labVaultProfiles
        }
        profileID = profiles.first?.id

        switch mode {
        case .create(let parent):
            parentID = parent ?? groupOptions.first?.id
            name = ""
            host = ""
            user = NSUserName()
            kind = .ssh
            port = "22"
            icon = .server
            colorID = nil
            authMode = .password
            keyPath = Session.defaultKeyPath
            jumps = []
            forwards = []
            agentForwarding = .inherit

        case .edit(let id):
            guard let session = sessionStore.session(id) else { return }
            name = session.id
            serial = session.serialOptions ?? SerialOptions()
            host = session.host
            port = String(session.port)
            user = session.user
            icon = session.icon
            colorID = session.colorID
            parentID = sessionStore.currentGroupID(ofSession: id)
            pinToTop = sessionStore.isPinned(id)
            logs = session.logs
            authMode = session.auth
            if let reference = session.vault {
                useVault = true
                profileID = reference.profileID
                if !SessionStore.labVaultProfiles.contains(where: { $0.id == reference.profileID }) { loadVaultProfiles() }
                signing = reference.signsKey
                signingMount = signing ? reference.path : "ssh"
                signingRole = reference.signingRole ?? ""
                usernameField = reference.usernameField ?? ""
                vaultPath = signing ? "" : reference.path
                vaultField = reference.field
                if let lab = SessionStore.labVaultProfile(for: session), !profiles.contains(where: { $0.id == lab.id }) {
                    profiles.insert(lab, at: 0)
                }
            }
            keyPath = session.keyPath
            jumps = session.jumps
            forwards = session.forwards
            agentForwarding = session.agentForwarding
            kind = session.kind
            if session.kind == .kubernetes, let id = session.persistentID {
                kubeconfigSource = session.kubeconfigSource ?? .file
                let saved = SessionStore.kubeconfigForLab(session) ??
                    KeychainStore.shared.secret(for: SessionKind.kubeconfigAccount(id)) ?? ""
                if kubeconfigSource == .file {
                    fileConfig = saved
                    kubeconfigFileName = saved.isEmpty ? nil : session.kubeconfigFileName
                }
                else { pastedConfig = saved }
            }
            if session.kind == .s3 {
                s3 = session.s3Options ?? S3Options()
                endpoint = session.host
                accessKey = session.user
                host = ""
                user = NSUserName()
            }
            rdp = session.rdp
            telnetLineEnding = session.telnetLineEnding
            vnc = session.vnc
            if let access = session.vnc.fileAccess {
                vncFileAccess = access
                vncFilePort = String(access.port)
                vncFileAccessEnabled = true
            }
            if case .fixed(let width, let height) = session.rdp.display {
                displayChoice = .fixed
                fixedWidth = String(width)
                fixedHeight = String(height)
            }
        }
        refreshStoredAccounts()
    }

    private func refreshStoredAccounts() {
        var accounts = jumps.map { SSHLaunch.hopPasswordAccount($0.id) }
        if let sessionPasswordAccount { accounts.append(sessionPasswordAccount) }
        if let passphraseAccount { accounts.append(passphraseAccount) }
        if let vncFilePasswordAccount { accounts.append(vncFilePasswordAccount) }
        if kind == .vnc, vncFileAccessEnabled, vncFileAccess.auth == .key,
           let vncFilePassphraseAccount { accounts.append(vncFilePassphraseAccount) }
        if let id = s3Identity {
            accounts += [S3Options.secretAccount(id), S3Options.tokenAccount(id)]
        }
        storedAccounts = Set(accounts.filter(KeychainStore.shared.contains))
    }

    /// Writes what was typed; leaves alone what was not. Also keeps the
    /// Keychain in step with a rename and with hops that were removed.
    private func storeSecrets(for sessionID: String, identity: UUID) -> Bool {
        let keychain = KeychainStore.shared
        let replacing = saveToKeychain && !vaultEnabled && kind != .s3 && !password.isEmpty &&
            (authMode == .password || (!kind.hasTerminal && !kind.usesSSHAuthentication))
        let account = SSHLaunch.sessionPasswordAccount(sessionID)
        if replacing && !keychain.set(password, for: account) { return false }
        if let editingSessionID {
            let previous = SSHLaunch.sessionPasswordAccount(editingSessionID)
            if replacing {
                if previous != account { keychain.delete(previous) }
            } else {
                keychain.move(previous, to: account)
            }
            let kept = Set(jumps.map(\.id))
            for hop in sessionStore.session(editingSessionID)?.jumps ?? [] where !kept.contains(hop.id) {
                keychain.delete(SSHLaunch.hopPasswordAccount(hop.id))
            }
        }
        if vaultEnabled && removePassword { keychain.delete(SSHLaunch.sessionPasswordAccount(sessionID)) }
        guard saveToKeychain else { return true }

        if kind.usesSSHAuthentication, authMode == .key, !passphrase.isEmpty, let passphraseAccount {
            keychain.set(passphrase, for: passphraseAccount)
        }
        if kind == .vnc, vncFileAccessEnabled, vncFileAccess.auth == .password,
           !vncFilePassword.isEmpty {
            keychain.set(vncFilePassword, for: SSHLaunch.vncFilePasswordAccount(identity))
        }
        if kind == .vnc, vncFileAccessEnabled, vncFileAccess.auth == .key,
           !vncFilePassphrase.isEmpty, let vncFilePassphraseAccount {
            keychain.set(vncFilePassphrase, for: vncFilePassphraseAccount)
        }
        for hop in jumps where hop.auth == .password {
            if let secret = jumpPasswords[hop.id], !secret.isEmpty {
                keychain.set(secret, for: SSHLaunch.hopPasswordAccount(hop.id))
            }
        }
        return true
    }

    private func save(thenConnect: Bool) {
        attemptedSave = true
        guard isValid else { return }
        guard kind == .kubernetes else {
            saveValidated(thenConnect: thenConnect)
            return
        }
        let config = kubeconfig
        let source = kubeconfigSource
        kubeError = nil
        validatingConfig = true
        configTask = Task {
            defer { validatingConfig = false }
            do {
                _ = try await KubernetesClient.open(config: config)
                guard !Task.isCancelled, source == kubeconfigSource,
                      config == kubeconfig, kind == .kubernetes else { return }
                validatingConfig = false
                saveValidated(thenConnect: thenConnect)
            } catch {
                guard !Task.isCancelled, source == kubeconfigSource,
                      config == kubeconfig, kind == .kubernetes else { return }
                if error as? KubernetesError == .unavailable {
                    KubectlManager.shared.refresh()
                    kubeError = nil
                } else if let issue = error as? KubernetesError, issue == .externalFiles {
                    kubeError = "This kubeconfig references local files. Choose a config with embedded certificates, keys and tokens."
                } else {
                    kubeError = error.localizedDescription
                }
            }
        }
    }

    private func saveValidated(thenConnect: Bool) {
        guard isValid else { return }
        if thenConnect, let editingSessionID, let original = sessionStore.session(editingSessionID) {
            guard connectionStore.canCloseTabs(connectionStore.reconnectableTabs(for: original)) else { return }
        }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        var session = Session(
            id: trimmedName,
            user: user.trimmingCharacters(in: .whitespaces),
            host: host.trimmingCharacters(in: .whitespaces),
            port: Int(port) ?? kind.defaultPort,
            icon: icon,
            // A remote desktop always logs in with a password.
            auth: vaultEnabled ? (vaultReference?.signsKey == true ? .key : .password)
                : (kind.usesSSHAuthentication || kind.hasTerminal ? authMode : .password),
            keyPath: keyPath.trimmingCharacters(in: .whitespaces).isEmpty
                ? Session.defaultKeyPath
                : keyPath.trimmingCharacters(in: .whitespaces),
            // Hops with nothing typed in them are dropped rather than saved as
            // blanks the chain summary would have to filter out again.
            jumps: jumps.filter { !$0.host.trimmingCharacters(in: .whitespaces).isEmpty },
            colorID: colorID
        )
        session.kind = kind
        session.vault = vaultReference
        session.persistentID = editingSessionID.flatMap { sessionStore.session($0)?.persistentID } ?? UUID()
        session.logs = kind.hasTerminal && logs
        switch kind {
        case .rdp:
            session.rdp = rdpOptionsToSave
        case .vnc:
            vncFileAccess.port = Int(vncFilePort) ?? 22
            vncFileAccess.host = vncFileAccess.host.trimmingCharacters(in: .whitespaces)
            vncFileAccess.user = vncFileAccess.user.trimmingCharacters(in: .whitespaces)
            vncFileAccess.keyPath = vncFileAccess.keyPath.trimmingCharacters(in: .whitespaces)
            vnc.fileAccess = vncFileAccessEnabled ? vncFileAccess : nil
            if vncFileAccessEnabled { vnc.fileSSHSessionID = nil }
            session.vnc = vnc
        case .ssh:
            session.forwards = forwards
            session.agentForwarding = agentForwarding
        case .kubernetes:
            session.kubeconfigSource = kubeconfigSource == .paste ? .paste : nil
            session.kubeconfigFileName = kubeconfigSource == .file ? kubeconfigFileName : nil
            session.user = ""
            session.host = ""
            session.port = kind.defaultPort
            session.jumps = []
            session.keyPath = ""
            session.auth = .password
        case .serial:
            session.serialOptions = serial
            session.user = ""
            session.port = kind.defaultPort
            session.jumps = []
            session.keyPath = ""
            session.auth = .password
        case .telnet:
            session.telnetLineEnding = telnetLineEnding
        case .sftp:
            break
        case .s3:
            session.host = endpoint.trimmingCharacters(in: .whitespaces)
            session.user = s3.isAnonymous ? "" : accessKey.trimmingCharacters(in: .whitespaces)
            session.port = S3Options.endpoint(session.host)?.port ?? (session.host.hasPrefix("http://") ? 80 : 443)
            session.s3Options = s3
            session.keyPath = ""
        }

        var savedID: String?
        guard let identity = session.persistentID else { return }
        if kind == .s3 {
            let keychain = KeychainStore.shared
            if s3.isAnonymous {
                keychain.delete(S3Options.secretAccount(identity))
                keychain.delete(S3Options.tokenAccount(identity))
            } else {
                if !s3Secret.isEmpty && !keychain.set(s3Secret, for: S3Options.secretAccount(identity)) {
                    keychainFailure = true
                    return
                }
                if !sessionToken.isEmpty {
                    guard keychain.set(sessionToken, for: S3Options.tokenAccount(identity)) else {
                        keychainFailure = true
                        return
                    }
                } else if s3Identity == nil {
                    keychain.delete(S3Options.tokenAccount(identity))
                }
            }
        }
        let previous = editingSessionID.flatMap { sessionStore.session($0) }
        if kind == .kubernetes {
            guard SessionStore.kubeconfigForLab(session) == kubeconfig ||
                  KeychainStore.shared.set(kubeconfig, for: SessionKind.kubeconfigAccount(identity)) else {
                kubeError = "Could not save the kubeconfig in Keychain."
                return
            }
        }
        guard kind == .kubernetes || kind == .serial || storeSecrets(for: trimmedName, identity: identity) else {
            keychainFailure = true
            return
        }
        if let editingSessionID {
            sessionStore.applySessionEdits(originalID: editingSessionID,
                                           updated: session, parentID: parentID)
            connectionStore.renameSession(from: editingSessionID, to: trimmedName)
            applyPin(to: trimmedName)
            sessionStore.selectedID = trimmedName
            savedID = trimmedName
        } else if let created = sessionStore.createSession(session, parentID: parentID) {
            applyPin(to: created)
            sessionStore.selectedID = created
            savedID = created
        }
        if savedID != nil, let previous, previous.kind != kind {
            let keychain = KeychainStore.shared
            if previous.kind == .s3 {
                keychain.delete(S3Options.secretAccount(identity))
                keychain.delete(S3Options.tokenAccount(identity))
            }
            if previous.kind == .kubernetes {
                keychain.delete(SessionKind.kubeconfigAccount(identity))
            }
            if kind == .kubernetes {
                keychain.delete(SSHLaunch.sessionPasswordAccount(previous.id))
                keychain.delete(SSHLaunch.vncFilePasswordAccount(identity))
                for hop in previous.jumps {
                    keychain.delete(SSHLaunch.hopPasswordAccount(hop.id))
                }
            }
        }
        if let savedID, isEditing, !thenConnect {
            connectionStore.refreshSSHForwarding(sessionID: savedID, in: sessionStore)
        }
        if let savedID, kind == .vnc, !thenConnect {
            connectionStore.refreshVNCFileAccess(sessionID: savedID, in: sessionStore)
        }
        close()

        guard thenConnect, let savedID else { return }
        // Use the form value for this login even if Keychain just saved it.
        let oneTimePassword = kind.usesSSHAuthentication && !vaultEnabled && authMode == .password &&
            !password.isEmpty ? password : nil
        if isEditing {
            connectionStore.reconnect(sessionID: savedID, in: sessionStore, oneTimePassword: oneTimePassword)
        } else {
            connectionStore.connect(sessionID: savedID, in: sessionStore, newTab: true, oneTimePassword: oneTimePassword)
        }
    }

    /// The display as chosen; a fixed size is held to what RDP servers take.
    private var rdpOptionsToSave: RDPOptions {
        var options = rdp
        options.domain = rdp.domain.trimmingCharacters(in: .whitespaces)
        options.sharedFolder = rdp.sharedFolder.trimmingCharacters(in: .whitespaces)
        switch displayChoice {
        case .fitTab:
            options.display = .fitTab
        case .fixed:
            func size(_ text: String, default value: Int) -> Int {
                min(max(Int(text.filter(\.isNumber).prefix(5)) ?? value, 200), 8192)
            }
            options.display = .fixed(width: size(fixedWidth, default: 1920),
                                     height: size(fixedHeight, default: 1080))
        }
        return options
    }

    private func applyPin(to id: String) {
        if pinToTop != sessionStore.isPinned(id) { sessionStore.togglePin(id) }
    }
}
