import SwiftUI

/// The same installer serves Settings, the session editor and restored tabs.
struct KubectlSetup: View {
    @Environment(\.theme) private var theme
    var settings = false
    var onReady: (() -> Void)?

    private let manager = KubectlManager.shared
    @State private var candidate: Candidate?
    @State private var removing = false
    @State private var checked = false

    private struct Candidate: Identifiable {
        let id: String
        let system: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            if settings || !manager.ready || onReady != nil {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        FormLabel(settings ? "Source" : "kubectl")
                        Spacer()
                        if manager.busy {
                            ProgressView().controlSize(.small)
                            Text(manager.downloading ? "Downloading…" : "Checking…")
                        } else {
                            if let version = manager.installedVersion {
                                status(version)
                            } else if suggested != nil {
                                status("Found on this Mac")
                            }
                            Button { manager.refresh() } label: {
                                Image(systemName: "arrow.clockwise").frame(width: 20, height: 14)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Refresh kubectl installations")
                            .help("Refresh kubectl installations")
                        }
                    }
                    .frame(height: 14)
                    if manager.downloading {
                        HStack {
                            ProgressView(value: manager.progress)
                            if let fraction = manager.progress {
                                Text(fraction, format: .percent.precision(.fractionLength(0)))
                            }
                            Button("Cancel") { manager.cancel() }
                                .buttonStyle(SecondaryButtonStyle(theme: theme))
                        }
                    } else {
                        HStack(spacing: 8) {
                            sourceButton
                            if !manager.ready && (!settings || manager.source == .managed) {
                                primaryAction
                            } else if let onReady {
                                Button("Continue", action: onReady)
                                    .buttonStyle(PrimaryButtonStyle(theme: theme, height: 36))
                            }
                        }
                        .disabled(manager.busy)
                        if let path = displayedPath {
                            Text(path).font(SBFont.mono(11.5)).lineLimit(1)
                                .truncationMode(.middle).help(path).textSelection(.enabled)
                        } else {
                            Text("Download kubectl \(KubectlManager.version) for this Mac (about 60 MB).")
                        }
                    }
                    if let error = manager.error {
                        Text(error).foregroundStyle(theme.ansiRed.color)
                            .lineLimit(settings ? nil : 2).help(error)
                    }
                    if settings {
                        settingsActions
                    }
                }
                .font(SBFont.ui(12))
                .foregroundStyle(theme.textSecondary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(settings || onReady != nil ? 14 : 0)
                .background {
                    if settings || onReady != nil {
                        RoundedRectangle(cornerRadius: 10).fill(theme.elevated.color)
                    }
                }
            }
        }
        .onAppear { manager.refresh() }
        // A refresh of an already valid tool must not retrigger a failed open.
        .onChange(of: manager.ready) { _, ready in
            if ready { onReady?() }
        }
        .alert(item: $candidate) { item in
            Alert(title: Text("Use this kubectl for all clusters?"),
                  message: Text("\(item.id)\n\nOnly choose a trusted executable. It will run on this Mac and can read your Kubernetes credentials."),
                  primaryButton: .default(Text("Use kubectl")) {
                      if item.system { manager.useSystem(item.id) }
                      else { manager.useCustom(item.id) }
                  }, secondaryButton: .cancel())
        }
        .confirmationDialog("Remove the managed copy of kubectl?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { manager.remove() }
        } message: {
            Text("Open clusters keep their own copy until closed. Saved sessions and system installations are kept.")
        }
    }

    @State private var choosingSource = false
    private enum Choice {
        case automatic, managed, system(String)
    }

    @State private var choice = Choice.automatic

    private var suggested: KubectlManager.Installation? {
        guard !settings, !manager.ready else { return nil }
        switch choice {
        case .automatic: return manager.installations.first
        case .managed: return nil
        case .system(let path): return manager.installations.first { $0.path == path }
        }
    }

    private var displayedPath: String? {
        if let suggested { return suggested.path }
        if showManagedOffer { return nil }
        if !settings && !manager.ready { return KubectlManager.managedURL.path }
        return manager.path
    }

    private var showManagedOffer: Bool {
        !manager.ready && suggested == nil && (!settings || manager.source == .managed)
            && (!manager.managedInstalled || manager.updateAvailable)
    }

    private var sourceName: String {
        if let suggested { return suggested.name }
        if !settings && !manager.ready { return "Managed by Termstead" }
        switch manager.source {
        case .managed: return "Managed by Termstead"
        case .system: return manager.installations.first { $0.path == manager.path }?.name ?? "System"
        case .custom: return "Custom path"
        }
    }

    private func status(_ text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(theme.accent.color).frame(width: 6, height: 6)
            Text(text)
        }
    }

    private var sourceButton: some View {
        Button { choosingSource.toggle() } label: {
            HStack(spacing: 9) {
                Image(systemName: "terminal").foregroundStyle(theme.textMuted.color)
                Text(sourceName).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(theme.text.color)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .font(SBFont.ui(14))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(FieldBackground(theme: theme))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("kubectl source, \(sourceName)")
        .popover(isPresented: $choosingSource, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                option("Managed by Termstead", icon: "cube", selected: settings ? manager.source == .managed : suggested == nil) {
                    if !settings { choice = .managed }
                    else if manager.managedInstalled && !manager.updateAvailable { manager.useManaged() }
                    else { confirmDownload = true }
                }
                ForEach(manager.installations) { item in
                    option(item.name, icon: "terminal", selected: item.path == displayedPath && (!settings || manager.source == .system)) {
                        if settings { candidate = Candidate(id: item.path, system: true) }
                        else { choice = .system(item.path) }
                    }
                    .help(item.path)
                }
                Divider().padding(.vertical, 4)
                option("Custom path…", icon: "folder", selected: settings && manager.source == .custom, action: choose)
            }
            .padding(8)
            .frame(width: 270)
            .background(theme.elevated.color)
        }
        .alert("Download kubectl \(KubectlManager.version)?", isPresented: $confirmDownload) {
            Button("Download") { manager.install() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Termstead will download about 60 MB and use this copy for new Kubernetes connections.")
        }
    }

    @State private var confirmDownload = false
    @State private var hovered: String?

    private func option(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            choosingSource = false
            hovered = nil
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 16)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").foregroundStyle(theme.accent.color) }
            }
            .font(SBFont.ui(13)).foregroundStyle(theme.text.color)
            .padding(.horizontal, 10).frame(height: 32)
            .background(hovered == title ? theme.selected.color : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = title }
            else if hovered == title { hovered = nil }
        }
    }

    @ViewBuilder private var primaryAction: some View {
        Group {
            if let suggested {
                Button("Use kubectl") { candidate = Candidate(id: suggested.path, system: true) }
            } else if manager.managedInstalled && !manager.updateAvailable && manager.source != .managed {
                Button("Use managed copy") { manager.useManaged() }
            } else {
                Button(manager.updateAvailable ? "Update" : "Download") { manager.install() }
            }
        }
        .buttonStyle(PrimaryButtonStyle(theme: theme, height: 36))
    }

    private var settingsActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Changes apply immediately to all new Kubernetes connections.")
            HStack {
                if manager.source == .managed && manager.ready {
                    Button("Check for updates") {
                        checked = true
                        manager.checkForUpdates()
                    }
                }
                if manager.managedInstalled {
                    Button("Remove managed copy…") { removing = true }
                }
            }
            .buttonStyle(SecondaryButtonStyle(theme: theme))
            .disabled(manager.busy)
            if checked && !manager.busy && manager.error == nil && manager.ready && manager.source == .managed {
                Text("Up to date for this release of Termstead.")
            }
        }
        .padding(.top, 6)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Choose kubectl"
        panel.prompt = "Choose"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            candidate = Candidate(id: url.path, system: false)
        }
    }
}
