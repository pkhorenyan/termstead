import ServiceManagement
import SwiftUI

struct AppearanceView: View {
    @Environment(ThemeStore.self) private var themeStore
    @Environment(\.theme) private var theme
    @Environment(AppState.self) private var appState

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    @Environment(\.dismiss) private var dismiss
    /// Read each time the window opens, so a font installed meanwhile shows up.
    /// Filled in `onAppear`, not here: a `@State` initial value is evaluated
    /// every time the view is re-created — each theme click — and the full
    /// scan builds an `NSFont` for every fixed-pitch face installed.
    @State private var fontFamilies: [String] = [ThemeStore.bundledFontFamily, ThemeStore.systemFontFamily]
    /// What was in effect when the window opened. Changes preview live across
    /// the app; Cancel — or closing the window — puts this back.
    @State private var original: ThemeStore.Snapshot?
    @State private var didSave = false
    @State private var openAtLogin = false
    @State private var initialLoginSetting = false
    @State private var needsLoginApproval = false
    @State private var loginError: String?

    private func readLoginSetting() {
        let status = SMAppService.mainApp.status
        needsLoginApproval = status == .requiresApproval
        openAtLogin = status == .enabled || needsLoginApproval
        initialLoginSetting = openAtLogin
    }

    @State private var vault = VaultProfile()
    @State private var profiles: [VaultProfile] = []
    @State private var savedProfiles: [VaultProfile] = []
    @State private var profilesLocked = false

    private func unlockProfiles() -> Bool {
        guard profilesLocked else { return true }
        guard let stored = VaultProfile.readProfiles() else {
            vaultError = "Could not read Vault profiles from Keychain."
            return false
        }
        profiles = stored
        savedProfiles = stored
        profilesLocked = false
        vaultError = nil
        return true
    }
    @Environment(SessionStore.self) private var sessionStore
    @State private var removingProfile: VaultProfile?
    @State private var testTask: Task<Void, Never>?
    private var testingVault: Bool { testTask != nil }
    @State private var oidcExpiration: Date?
    @State private var minutesLeft: Int?

    private func cancelTest() {
        testTask?.cancel()
        testTask = nil
    }

    private func remove(_ profile: VaultProfile) {
        discardDraftLogins([profile, vault])
        profiles.removeAll { $0.id == profile.id }
        selectProfile(labProfile ?? profiles.first)
    }

    @State private var testResult: String?
    @State private var originalVault: VaultProfile?

    private func discardDraftLogins(_ drafts: [VaultProfile]) {
        let retained = savedProfiles + labProfiles
        Task { await VaultOIDC.shared.discardChangedLogins(previous: drafts, current: retained) }
    }

    private func selectProfile(_ profile: VaultProfile?) {
        cancelTest()
        originalVault = profile
        vault = profile ?? VaultProfile()
        vaultError = nil
        testResult = nil
    }

    private func updateProfile() -> Bool {
        guard vaultDirty else { return true }
        guard vault.endpoint != nil else {
            vaultError = "Enter a hostname or IP address, optionally with a port. Use HTTPS."
            return false
        }
        guard vault.valid, let name = vault.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            vaultError = "Enter a name, HTTPS address and valid Vault credentials."
            return false
        }
        guard unlockProfiles() else { return false }
        guard !profiles.contains(where: { $0.id != originalVault?.id && $0.title.caseInsensitiveCompare(name) == .orderedSame }) else {
            vaultError = "Choose a unique profile name."
            return false
        }
        if let originalVault, originalVault.endpoint != vault.endpoint, originalVault.id == vault.id {
            vault.id = UUID()
        }
        vault.address = vault.endpoint?.absoluteString ?? vault.address
        vault.name = name
        profiles.removeAll { $0.id == originalVault?.id }
        profiles.append(vault)
        originalVault = vault
        return true
    }
    private var vaultDirty: Bool { vault != (originalVault ?? VaultProfile(id: vault.id)) }
    @State private var vaultError: String?

    private var labProfiles: [VaultProfile] {
        DevelopmentLaunch.isActive && UserDefaults.standard.bool(forKey: "sb-sample")
            ? SessionStore.labVaultProfiles : []
    }
    private var labProfile: VaultProfile? { labProfiles.first }

    private var integrationsTab: some View {
        section("HashiCorp Vault") {
            if profilesLocked {
                HStack {
                    Text("Saved profiles are stored in Keychain.")
                        .font(SBFont.ui(13)).foregroundStyle(theme.textSecondary.color)
                    Spacer()
                    Button("Load profiles") {
                        if unlockProfiles(), !vaultDirty { selectProfile(profiles.first ?? labProfile) }
                    }
                }
            }
            vaultProfiles
        }
    }

    private var vaultProfiles: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(labProfiles + profiles, id: \.id) { profile in
                        Button {
                            guard profile.id != originalVault?.id else { return }
                            if updateProfile() { selectProfile(profile) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "lock.shield")
                                    .foregroundStyle(theme.accent.color)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(profile.title).font(SBFont.ui(13))
                                    Text(profile.endpoint?.host ?? profile.address)
                                        .font(SBFont.ui(11.5))
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                                .lineLimit(1)
                                .truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                            .padding(10)
                            .background(originalVault?.id == profile.id ? theme.elevated.color : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if originalVault == nil {
                        Label("New profile", systemImage: "plus")
                            .font(SBFont.ui(13))
                            .foregroundStyle(theme.accent.color)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(theme.elevated.color, in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        Button {
                            if updateProfile() { selectProfile(nil) }
                        } label: {
                            Label("Add profile", systemImage: "plus")
                        }
                        .padding(8)
                    }
                }
                .frame(width: 196)
                VStack(alignment: .leading, spacing: 16) {
                    if let labProfile = labProfiles.first(where: { $0.id == originalVault?.id }) {
                        Text(labProfile.title).font(SBFont.ui(16).weight(.semibold))
                        Text(labProfile.address).font(SBFont.mono(13))
                        Divider1(theme.border)
                        Text(labProfile.usesOIDC ? "OIDC · " + (labProfile.oidcRole ?? "") : "Userpass · " + labProfile.username).font(SBFont.ui(13))
                        InsetNote(text: "This profile is available in the test lab for this run only.")
                    } else {
                        profileEditor
                    }
                    connectionControls
                }
                .padding(18)
                .background(theme.elevated.color.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.border.color))
            }
        }
        .onChange(of: vault) {
            cancelTest()
            vaultError = nil
            if vaultDirty { testResult = nil }
        }
    }

    private func chooseVaultCA() {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = false
        guard picker.runModal() == .OK, let url = picker.url else { return }
        guard let data = try? Data(contentsOf: url), data.count < 1_048_576,
              let certificate = VaultProfile.certificateData(data) else {
            vaultError = "Choose a single PEM or DER CA certificate."
            return
        }
        vault.caCertificate = certificate
    }

    private var profileEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            FormField(label: "Name") {
                SBTextField(text: Binding(get: { vault.title }, set: { vault.name = $0 }),
                            placeholder: "Production", font: SBFont.ui(13))
            }
            FormField(label: "Vault address") {
                SBTextField(text: Binding(get: { vault.address }, set: { address in
                    guard address != vault.address else { return }
                    let previous = vault
                    vault.address = address
                    if previous.endpoint != vault.endpoint {
                        cancelTest()
                        vault.credential = ""
                        vault.caCertificate = nil
                        if let originalVault {
                            vault.id = originalVault.endpoint == vault.endpoint ? originalVault.id : UUID()
                        }
                        discardDraftLogins([previous])
                    }
                }), placeholder: "vault.example.com:8200", font: SBFont.mono(13))
                if !vault.address.isEmpty && vault.endpoint == nil {
                    Text("Enter a hostname or IP address with an optional port. Use HTTPS.")
                        .font(SBFont.ui(12)).foregroundStyle(theme.ansiRed.color)
                } else if let endpoint = vault.endpoint, !vault.address.contains("://") {
                    Text(endpoint.absoluteString).font(SBFont.mono(12))
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            FormField(label: "Sign in with") {
                SegmentedPicker(options: LoginMethod.allCases, selection: Binding<LoginMethod>(get: {
                    if vault.usesOIDC { return .oidc }
                    return vault.useToken ? .token : .userpass
                }, set: { method in
                    vault.credential = ""
                    vault.authMount = nil
                    vault.useToken = method == .token
                    vault.oidcRole = method == .oidc ? "" : nil
                }), label: \.rawValue, title: "Sign in with")
            }
            if vault.usesOIDC {
                HStack {
                    FormField(label: "OIDC mount") {
                        SBTextField(text: Binding(get: { vault.authMount ?? "" },
                                                 set: { vault.authMount = $0.isEmpty ? nil : $0 }),
                                    placeholder: "oidc", font: SBFont.mono(13))
                    }
                    FormField(label: "Role") {
                        SBTextField(text: Binding(get: { vault.oidcRole ?? "" }, set: { vault.oidcRole = $0 }),
                                    placeholder: "developers", font: SBFont.ui(13))
                    }
                }
                InsetNote(text: "Your browser returns to Termstead on this Mac, even when Vault is remote. "
                          + "Register this redirect URI in the Vault role and your identity provider.\n\n"
                          + VaultOIDC.redirect)
                    .textSelection(.enabled)
            } else {
                if !vault.useToken {
                    FormField(label: "Vault username") {
                        SBTextField(text: $vault.username, placeholder: "Required", font: SBFont.ui(13))
                    }
                }
                FormField(label: vault.useToken ? "Vault token" : "Vault password") {
                    SBTextField(text: $vault.credential, placeholder: "Required", font: SBFont.ui(13), isSecure: true)
                }
            }
            DisclosureGroup("Advanced") {
                VStack(alignment: .leading, spacing: 12) {
                    if !vault.useToken && !vault.usesOIDC {
                        FormField(label: "Userpass mount") {
                            SBTextField(text: Binding(get: { vault.authMount ?? "" },
                                                     set: { vault.authMount = $0.isEmpty ? nil : $0 }),
                                        placeholder: "userpass", font: SBFont.mono(13))
                        }
                    }
                    HStack {
                        Text(vault.caCertificate == nil ? "System trust" : "Custom CA")
                        Spacer()
                        Button("Choose CA…", action: chooseVaultCA)
                        if vault.caCertificate != nil {
                            Button("Remove") { vault.caCertificate = nil }
                        }
                    }
                }
                .padding(.top, 10)
            }
        }
    }

    private enum LoginMethod: String, Identifiable, CaseIterable {
        case userpass = "Password", token = "Token", oidc = "OIDC"
        var id: Self { self }
    }

    private var connectionControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(vault.usesOIDC ? "Sign in with Browser" : "Test Connection") {
                    let profile = vault
                    vaultError = nil
                    testResult = nil
                    testTask = Task {
                        defer { if !Task.isCancelled { testTask = nil } }
                        do {
                            try await profile.testConnection()
                            if !Task.isCancelled && vault == profile { testResult = "Connected" }
                        } catch {
                            if !Task.isCancelled && vault == profile && !(error is CancellationError) { vaultError = error.localizedDescription }
                        }
                    }
                }.disabled(!vault.valid || testingVault)
                if testingVault { ProgressView().controlSize(.small) }
                if let testResult, !vault.usesOIDC { Text(testResult).foregroundStyle(theme.ansiGreen.color) }
                Spacer()
                if originalVault == nil {
                    if !profiles.isEmpty || labProfile != nil {
                        Button("Discard") {
                            discardDraftLogins([vault])
                            selectProfile(labProfile ?? profiles.first)
                        }
                    }
                    Button("Add profile") {
                        if saveProfiles() { testResult = "Profile added" }
                    }
                    .buttonStyle(PrimaryButtonStyle(theme: theme, height: 32,
                                                    horizontalPadding: 14, fontSize: 13))
                    .opacity(vault.valid && vault.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? 1 : 0.45)
                    .disabled(!vault.valid || vault.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
                } else if let originalVault, !labProfiles.contains(where: { $0.id == originalVault.id }) {
                    Button("Remove profile") {
                        if sessionStore.sessions.values.contains(where: { $0.vault?.profileID == originalVault.id }) {
                            removingProfile = originalVault
                        } else {
                            remove(originalVault)
                        }
                    }
                }
            }
            if vault.usesOIDC {
                HStack {
                    if oidcExpiration != nil {
                        Text(minutesLeft.map { "Signed in · Expires in \($0) min" } ?? "Signed in")
                            .foregroundStyle(theme.ansiGreen.color)
                    } else {
                        Text(testingVault ? "Signing in…" : "Signed out")
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Spacer()
                    if testingVault {
                        Button("Cancel sign-in", action: cancelTest)
                    } else if oidcExpiration != nil {
                        Button("Sign out") {
                            let profile = vault
                            Task { await VaultOIDC.shared.signOut(profile) }
                            oidcExpiration = nil
                            testResult = nil
                        }
                    }
                }
                .task(id: vault) {
                    let profile = vault
                    oidcExpiration = nil
                    while !Task.isCancelled {
                        let expiry = await VaultOIDC.shared.expiration(for: profile)
                        guard !Task.isCancelled else { return }
                        let minutes = expiry.flatMap { date in
                            date == .distantFuture ? nil : max(1, Int(ceil(date.timeIntervalSinceNow / 60)))
                        }
                        if minutesLeft != minutes { minutesLeft = minutes }
                        if oidcExpiration != expiry { oidcExpiration = expiry }
                        try? await Task.sleep(for: .seconds(2))
                    }
                }
            }
            if let originalVault, originalVault.endpoint != vault.endpoint {
                InsetNote(text: "Select the new profile in each affected session.")
            }
            if let vaultError { Text(vaultError).foregroundStyle(theme.ansiRed.color) }
        }
    }

    private func saveProfiles() -> Bool {
        // A fresh draft may be the first action that needs the saved list.
        // updateProfile loads it before checking names, preserving the draft on failure.
        let alreadyLoaded = !profilesLocked
        guard updateProfile() else { return false }
        guard profiles != savedProfiles else { return true }
        if alreadyLoaded {
            let current = KeychainStore.shared.contains(VaultProfile.account) ? VaultProfile.readProfiles() : []
            guard current == savedProfiles else {
                vaultError = "Vault profiles changed elsewhere. Reopen Settings to refresh the list."
                return false
            }
        }
        guard VaultProfile.save(profiles) else {
            vaultError = "Could not save Vault profiles in Keychain."
            return false
        }
        let previous = savedProfiles
        let current = profiles
        Task { await VaultOIDC.shared.discardChangedLogins(previous: previous, current: current) }
        savedProfiles = profiles
        return true
    }

    private func saveSettings() {
        guard saveProfiles() else {
            tab = .integrations
            return
        }
        if openAtLogin != initialLoginSetting {
            do {
                if openAtLogin {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                loginError = error.localizedDescription
                return
            }
            if openAtLogin && SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
        didSave = true
        dismiss()
    }

    /// Keep the footer visible while longer settings tabs scroll.
    static let windowHeight: CGFloat = 880

    enum SettingsTab: String, CaseIterable, Identifiable {
        case general, appearance, terminal, files, integrations, kubernetes
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "paintpalette"
            case .terminal: "terminal"
            case .files: "folder"
            case .integrations: "lock.shield"
            case .kubernetes: "cube"
            }
        }
    }

    /// The tab last looked at, remembered for next time.
    @AppStorage("settings.tab") private var tab: SettingsTab = .general

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            ScrollView {
                content
                    .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
            }
            .id(tab)
            footer
        }
        .frame(width: 760, height: Self.windowHeight)
        .background(theme.chrome.color)
        // Closes off the titlebar, as in the main window: the background
        // bleeds up under it, so a rule is what marks where it ends.
        .overlay(alignment: .top) { Divider1(theme.border) }
        // Same treatment as the main window: a standard titlebar naming
        // itself through an accessory view, with the window appearance
        // matching the theme so the traffic lights stay legible on the
        // light themes. A 48pt bar of our own pushed the window buttons
        // down and made the titlebar look oversized.
        .background(
            WindowConfigurator(theme: theme,
                               toolbarHeight: Metrics.toolbarHeight,
                               minSize: CGSize(width: 760, height: Self.windowHeight),
                               titlebarTitle: "Settings",
                               frameAutosaveName: "AppearanceWindow")
        )
        // App-modal, like the session and group forms: while it is open
        // the main window takes no input and cannot be moved.
        .background(ModalWhileOpen { appState.isAppearanceOpen = $0 })
        .onAppear {
            readLoginSetting()
            profilesLocked = KeychainStore.shared.contains(VaultProfile.account)
            profiles = []
            savedProfiles = []
            selectProfile(labProfile)
            vaultError = nil
            original = themeStore.snapshot
            didSave = false
            fontFamilies = ThemeStore.monospacedFamilies()
        }
        .alert("Remove Vault profile?", isPresented: Binding(
            get: { removingProfile != nil }, set: { if !$0 { removingProfile = nil } }
        ), presenting: removingProfile) { profile in
            Button("Remove", role: .destructive) { remove(profile) }
            Button("Cancel", role: .cancel) {}
        } message: { profile in
            let count = sessionStore.sessions.values.filter { $0.vault?.profileID == profile.id }.count
            let usage = count == 1 ? "1 saved session uses" : "\(count) saved sessions use"
            Text("\(usage) “\(profile.title)”. To reconnect after removal, choose another profile in Session settings.")
        }
        .alert("Couldn’t update Open at login", isPresented: Binding(
            get: { loginError != nil }, set: { if !$0 { loginError = nil } }
        )) {
            Button("OK") { loginError = nil }
        } message: {
            Text(loginError ?? "")
        }
        .onDisappear {
            cancelTest()
            discardDraftLogins(profiles + [vault])
            // The close button is Cancel too.
            if !didSave, let original { themeStore.restore(original) }
        }
    }

    private var notificationPermission: some View {
        let notifications = TransferNotifications.shared
        return Group {
            if notifications.authorization == .notDetermined || notifications.authorization == .denied
                || notifications.authorizationError != nil {
                divider
                settingsRow("macOS permission", caption: notifications.authorizationError
                            ?? (notifications.authorization == .denied
                                ? "Allow Termstead in System Settings → Notifications."
                                : "Allow macOS to show transfer notifications.")) {
                    if notifications.authorization != .denied {
                        Button("Allow Notifications…") {
                            Task { await notifications.requestAuthorization() }
                        }
                        .buttonStyle(SecondaryButtonStyle(theme: theme, height: 28,
                                                          horizontalPadding: 12, fontSize: 12.5, filled: true))
                    }
                }
            }
        }
        .task { await notifications.refreshAuthorization() }
    }

    /// Icon-over-label tabs, as in macOS's own settings windows.
    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(SettingsTab.allCases) { candidate in
                let isOn = candidate == tab
                Button { tab = candidate } label: {
                    VStack(spacing: 3) {
                        Image(systemName: candidate.symbol)
                            .font(.system(size: 17, weight: .regular))
                            .frame(height: 20)
                        Text(candidate.label)
                            .font(SBFont.ui(11.5, isOn ? .semibold : .regular))
                    }
                    .foregroundStyle((isOn ? theme.accent : theme.textSecondary).color)
                    .frame(width: 92, height: 50)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isOn ? theme.selected.color : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(candidate.label)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) { Divider1(theme.border) }
    }

    private func cancel() {
        modalLog.debug("settings: Cancel")
        if let original { themeStore.restore(original) }
        dismiss()
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            Button("Cancel") { cancel() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(SecondaryButtonStyle(theme: theme, height: 36,
                                                  horizontalPadding: 16, fontSize: 13.5))
                // ⌘W as well, as closing a window: no menu item does that
                // any more, since ⌘W is Close Tab.
                .background {
                    Button("Close") { cancel() }
                        .keyboardShortcut("w", modifiers: .command)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
            Button("Save", action: saveSettings)
            .keyboardShortcut(.defaultAction)
            .buttonStyle(PrimaryButtonStyle(theme: theme, height: 36,
                                            horizontalPadding: 18, fontSize: 13.5))
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .overlay(alignment: .top) { Divider1(theme.border) }
    }

    private var content: some View {
        Group {
            switch tab {
            case .general: generalTab
            case .appearance: appearanceTab
            case .terminal: terminalTab
            case .files: filesTab
            case .integrations: integrationsTab
            case .kubernetes:
                section("kubectl") {
                    settingsGroup { KubectlSetup(settings: true) }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 24)
    }

    /// What the terminal looks like: theme, text, and a live preview.
    private var appearanceTab: some View {
        @Bindable var themeStore = themeStore

        return VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("Theme")
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(Theme.all) { candidate in
                        ThemePreviewCard(
                            candidate: candidate,
                            isSelected: candidate.id == themeStore.selectedID,
                            chromeTheme: theme
                        ) {
                            themeStore.select(candidate)
                        }
                    }
                }
            }

            settingsGroup {
                settingsRow("Follow macOS light / dark mode", caption: themeStore.systemNote) {
                    settingSwitch($themeStore.followSystem, label: "Follow macOS light / dark mode")
                }
            }

            section("Text") { textGroup }

            VStack(alignment: .leading, spacing: 8) {
                Text("Preview · \(themeStore.selected.name)")
                    .font(SBFont.ui(12))
                    .foregroundStyle(theme.textFaint.color)
                // Three lines: enough to show the theme's colours, the font
                // and the cursor, without the tab outgrowing the window.
                preview
            }
        }
    }

    private var generalTab: some View {
        @Bindable var themeStore = themeStore

        return VStack(alignment: .leading, spacing: 20) {
            section("Window") {
                settingsGroup {
                    settingsRow("Sidebar",
                                caption: "Sessions and SFTP on the \(themeStore.sidebarSide.rawValue) of the window.") {
                        segmented(ThemeStore.SidebarSide.allCases, selection: $themeStore.sidebarSide,
                                  label: \.label, title: "Sidebar side")
                            .frame(width: 160)
                    }
                    divider
                    settingsRow("Open at login",
                                caption: "Start Termstead when you sign in to macOS.") {
                        settingSwitch($openAtLogin, label: "Open at login")
                    }
                    if needsLoginApproval && openAtLogin {
                        Button("Allow Termstead in Login Items…") {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                    }
                    divider
                    settingsRow("Reopen tabs at launch",
                                caption: "The tabs open when Termstead quits connect again the next time it starts.") {
                        settingSwitch($themeStore.reopenTabsAtLaunch, label: "Reopen tabs at launch")
                    }
                }
            }

            section("Connections") {
                settingsGroup {
                    settingsRow("Reconnect when the connection drops",
                                caption: "After sleep, a change of Wi-Fi or a VPN: the tab connects again by itself. Not after exit.") {
                        settingSwitch($themeStore.reconnectAutomatically, label: "Reconnect when the connection drops")
                    }
                    divider
                    settingsRow("Ask before closing a live connection",
                                caption: "Closing its tab or quitting Termstead ends the ssh session.") {
                        settingSwitch($themeStore.confirmClosingConnection,
                                      label: "Ask before closing a live connection")
                    }
                }
            }

            section("Monitoring") {
                settingsGroup {
                    settingsRow("Show server load",
                                caption: "CPU, memory, disk and network of the server in front, in the status bar. Linux servers.") {
                        settingSwitch($themeStore.showServerLoad, label: "Show server load")
                    }
                    divider
                    settingsRow("Show details on hover",
                                caption: "Hover over CPU, RAM, disk or network in the status bar to see details.") {
                        settingSwitch($themeStore.showLoadOnHover, label: "Show details on hover")
                    }
                    .disabled(!themeStore.showServerLoad)
                    .opacity(themeStore.showServerLoad ? 1 : 0.5)
                }
            }
        }
    }

    /// How the terminal behaves.
    private var terminalTab: some View {
        @Bindable var themeStore = themeStore
        let rightClick = Binding<RightClick>(
            get: { themeStore.rightClickPastes ? .paste : .menu },
            set: { themeStore.rightClickPastes = $0 == .paste }
        )
        let scrollback = Binding<ScrollbackChoice>(
            get: { ScrollbackChoice(lines: themeStore.scrollbackLines) },
            set: { themeStore.scrollbackLines = $0.lines }
        )

        return VStack(alignment: .leading, spacing: 20) {
            section("Scrolling") {
                settingsGroup {
                    settingsRow("Scrollback", caption: "Lines each tab keeps above the screen.") {
                        segmented(ThemeStore.scrollbackChoices.map(ScrollbackChoice.init), selection: scrollback,
                                  label: \.label, title: "Scrollback lines")
                            .frame(width: 250)
                    }
                    divider
                    settingsRow("Scroll full-screen apps with arrow keys",
                                caption: "For apps without mouse support. Scrolling may move the cursor.") {
                        settingSwitch($themeStore.scrollWithArrowKeys, label: "Scroll full-screen apps with arrow keys")
                    }
                }
            }

            section("Mouse & Clipboard") {
                settingsGroup {
                    settingsRow("Right click",
                                caption: themeStore.rightClickPastes
                                    ? "Pastes — ⌃-click still opens the menu."
                                    : "Opens Copy, Paste and Select All.") {
                        segmented(RightClick.allCases, selection: rightClick, label: \.label, title: "Right click")
                            .frame(width: 180)
                    }
                    divider
                    settingsRow("Copy text when selected") {
                        settingSwitch($themeStore.copyOnSelect, label: "Copy text when selected")
                    }
                    divider
                    settingsRow("Ask before pasting several lines",
                                caption: "Each pasted line may otherwise run as a command.") {
                        settingSwitch($themeStore.confirmMultilinePaste, label: "Ask before pasting several lines")
                    }
                }
            }

            section("Keyboard") {
                settingsGroup {
                    settingsRow("Option key as Meta",
                                caption: themeStore.optionAsMeta
                                    ? "⌥ sends Alt shortcuts to the shell, Emacs or mc."
                                    : "⌥ types characters such as @, € and #.") {
                        settingSwitch($themeStore.optionAsMeta, label: "Option key as Meta")
                    }
                }
            }

            section("Highlighting") {
                settingsGroup {
                    settingsRow("Highlight keywords",
                                caption: highlightCaption) {
                        segmented(KeywordHighlighter.Mode.allCases, selection: $themeStore.highlighting,
                                  label: \.label, title: "Keyword highlighting")
                            .frame(width: 260)
                    }
                }
            }

            section("Bell") {
                settingsGroup {
                    settingsRow("Bell", caption: "When a program rings — say, Tab with nothing to complete.") {
                        segmented(ThemeStore.BellMode.allCases, selection: $themeStore.bell,
                                  label: \.label, title: "Terminal bell")
                            .frame(width: 210)
                    }
                }
            }

            section("Logs") {
                settingsGroup {
                    settingsRow("Log folder",
                                caption: "Plain text with the time on each line. A session's form turns its log on; any tab's menu starts one.") {
                        HStack(spacing: 8) {
                            Text(themeStore.logFolderPath)
                                .font(SBFont.mono(12))
                                .foregroundStyle(theme.textSecondary.color)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 200, alignment: .trailing)
                            Button("Choose…") {
                                if let path = FolderPicker.choose(startingAt: themeStore.logFolderPath, prompt: "Choose",
                                                                  message: "Choose where tabs write their logs") {
                                    themeStore.logFolderPath = path
                                }
                            }
                            .buttonStyle(SecondaryButtonStyle(theme: theme, height: 28, horizontalPadding: 12,
                                                              fontSize: 12.5, filled: true))
                        }
                    }
                }
            }
        }
    }

    private var filesTab: some View {
        @Bindable var themeStore = themeStore

        return VStack(alignment: .leading, spacing: 20) {
            section("Browsing") {
                settingsGroup {
                    settingsRow("Open SFTP after login",
                                caption: "The sidebar turns to the server's files once a new connection is in.") {
                        settingSwitch($themeStore.showFilesAfterLogin, label: "Open SFTP after login")
                    }
                }
            }

            section("Notifications") {
                settingsGroup {
                    settingsRow("File transfer notifications",
                                caption: "One notification per transfer batch while Termstead is in the background.") {
                        Picker("File transfer notifications", selection: $themeStore.transferNotifications) {
                            ForEach(TransferNotifications.Mode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 210)
                        .onChange(of: themeStore.transferNotifications) { _, mode in
                            if mode != .off {
                                Task { await TransferNotifications.shared.requestAuthorization() }
                            }
                        }
                    }
                    if themeStore.transferNotifications != .off {
                        notificationPermission
                    }
                }
            }
        }
    }

    private var panel: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(theme.inset.color)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.border.color, lineWidth: 1))
    }

    private var highlightCaption: String {
        switch themeStore.highlighting {
        case .off: "Output is shown as the server sends it."
        case .standard: "Errors, warnings, success, IP addresses and URLs — where the server sent no colour."
        case .network: "The standard set plus interface names, up/down and MAC addresses."
        }
    }

    private func section(_ title: String, @ViewBuilder _ body: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(title)
            body()
        }
    }

    /// The terminal's text, one row per setting: the name on the left, its
    /// control on the right — the way System Settings lays them out, so every
    /// control lines up on the same edge at the same height.
    private var textGroup: some View {
        @Bindable var themeStore = themeStore

        return settingsGroup {
            settingsRow("Font") {
                HStack(spacing: 8) {
                    FontPopUp(families: fontFamilies,
                              selection: themeStore.terminalFontFamily,
                              onSelect: { themeStore.terminalFontFamily = $0 })
                        .frame(width: 190)
                    stepperButton("−") { themeStore.nudgeFontSize(by: -1) }
                        .accessibilityLabel("Smaller font")
                    Text("\(themeStore.terminalFontSize)")
                        .font(SBFont.mono(13))
                        .foregroundStyle(theme.text.color)
                        .frame(width: 22)
                        .accessibilityLabel("Font size \(themeStore.terminalFontSize)")
                    stepperButton("+") { themeStore.nudgeFontSize(by: 1) }
                        .accessibilityLabel("Larger font")
                }
            }
            divider
            settingsRow("Ligatures",
                        caption: "Draws pairs such as -> and != as one sign. Off, fast output redraws more cheaply.") {
                settingSwitch($themeStore.fontLigatures, label: "Ligatures")
            }
            divider
            settingsRow("Cursor") {
                segmented(ThemeStore.CursorShape.allCases, selection: $themeStore.cursorShape,
                          label: \.label, title: "Cursor shape")
                    .frame(width: 250)
            }
            divider
            settingsRow("Blinking cursor") {
                settingSwitch($themeStore.cursorBlinks, label: "Blinking cursor")
            }
        }
    }

    private struct ScrollbackChoice: Identifiable, Hashable {
        var lines: Int
        var id: Int { lines }
        var label: String { lines >= 1_000 ? "\(lines / 1_000)K" : "\(lines)" }
    }

    private enum RightClick: String, CaseIterable, Identifiable {
        case menu, paste
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    // MARK: - Row building blocks

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(SBFont.ui(13, .semibold))
            .foregroundStyle(theme.text.color)
    }

    private func settingsGroup(@ViewBuilder _ rows: () -> some View) -> some View {
        VStack(spacing: 0) { rows() }
            .frame(maxWidth: .infinity)
            .background(panel)
    }

    /// Title (and an optional caption) on the left, the control on the right.
    private func settingsRow(_ title: String, caption: String? = nil,
                             @ViewBuilder control: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(SBFont.ui(13))
                    .foregroundStyle(theme.text.color)
                if let caption {
                    Text(caption)
                        .font(SBFont.ui(12))
                        .foregroundStyle(theme.textFaint.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
    }

    private var divider: some View {
        Divider1(theme.border).padding(.leading, 14)
    }

    private func settingSwitch(_ isOn: Binding<Bool>, label: String) -> some View {
        Toggle("", isOn: isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(theme.accent.color)
            .accessibilityLabel(label)
    }

    private func segmented<Option: Identifiable & Hashable>(
        _ options: [Option], selection: Binding<Option>, label: @escaping (Option) -> String, title: String
    ) -> some View {
        SegmentedPicker(options: options, selection: selection, label: label, title: title,
                        height: 28, fontSize: 12.5, segmentCornerRadius: 6, cornerRadius: 8)
    }

    private func stepperButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 16))
                .foregroundStyle(theme.text.color)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.elevated.color)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(theme.border.color, lineWidth: 1))
                )
        }
        .buttonStyle(.plain)
    }

    /// Live sample of the picked theme at the chosen font size.
    private var preview: some View {
        let sample = themeStore.selected
        let size = CGFloat(themeStore.terminalFontSize)

        return VStack(alignment: .leading, spacing: 0) {
            line([("deploy@prod-web-01", sample.ansiGreen), (":", sample.ansiText),
                  ("/var/www/app", sample.ansiBlue), ("$ ls", sample.ansiText)], size: size)
            line([("config  logs  public  src", sample.ansiBlue),
                  ("  docker-compose.yml  README.md", sample.ansiText)], size: size)
            HStack(spacing: 0) {
                line([("deploy@prod-web-01", sample.ansiGreen), (":", sample.ansiText),
                      ("/var/www/app", sample.ansiBlue), ("$ ", sample.ansiText)], size: size)
                previewCursor(color: sample.accent, size: size)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(sample.terminal.color)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(sample.border.color, lineWidth: 1))
        )
    }

    /// The cursor as the terminal will draw it, in the chosen shape.
    private func previewCursor(color: RGB, size: CGFloat) -> some View {
        let cell = CGSize(width: size * 0.6, height: size * 1.1)
        return ZStack(alignment: .bottomLeading) {
            Color.clear.frame(width: cell.width, height: cell.height)
            switch themeStore.cursorShape {
            case .block: Rectangle().fill(color.color).frame(width: cell.width, height: cell.height)
            case .underline: Rectangle().fill(color.color).frame(width: cell.width, height: 2)
            case .bar: Rectangle().fill(color.color).frame(width: 2, height: cell.height)
            }
        }
    }

    private func line(_ runs: [(String, RGB)], size: CGFloat) -> some View {
        runs.reduce(Text("")) { accumulated, run in
            accumulated + Text(run.0).foregroundColor(run.1.color)
        }
        // The chosen family, so the preview shows what the terminal will.
        .font(Font(themeStore.terminalFont as CTFont))
        .lineLimit(1)
        .frame(height: size * 1.55, alignment: .leading)
    }
}
