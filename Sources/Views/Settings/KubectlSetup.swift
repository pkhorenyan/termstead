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
                VStack(alignment: .leading, spacing: 10) {
                    if settings {
                        source
                        Text("Changes apply immediately to all new Kubernetes connections.")
                            .foregroundStyle(theme.textSecondary.color)
                    } else {
                        Label("kubectl is required", systemImage: "cube")
                            .font(SBFont.ui(13, .semibold))
                    }
                    if manager.downloading {
                        HStack {
                            ProgressView(value: manager.progress)
                            if let fraction = manager.progress {
                                Text(fraction, format: .percent.precision(.fractionLength(0)))
                            }
                            Button("Cancel") { manager.cancel() }
                        }
                    } else if manager.busy {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Checking kubectl…")
                        }
                    } else {
                        actions
                    }
                    if let error = manager.error {
                        Text(error).foregroundStyle(theme.ansiRed.color)
                            .lineLimit(settings ? nil : 2).help(error)
                    }
                }
                .font(SBFont.ui(12))
                .foregroundStyle(theme.text.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(theme.elevated.color, in: RoundedRectangle(cornerRadius: 9))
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

    private var sourceName: String {
        switch manager.source {
        case .managed: "Managed by Termstead"
        case .system: "System"
        case .custom: "Custom path"
        }
    }

    private var source: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Source").font(SBFont.ui(13, .semibold))
                Spacer()
                Menu(sourceName) {
                    if manager.managedInstalled && !manager.updateAvailable {
                        Button("Managed by Termstead") { manager.useManaged() }
                    } else {
                        Button("Managed by Termstead · Download…") { manager.install() }
                    }
                    if manager.systemPaths.isEmpty {
                        Button("System · Not found") {}.disabled(true)
                    }
                    systemChoices
                    Button("Custom path…", action: choose)
                }
                .frame(width: 230)
                .disabled(manager.busy)
            }
            Text(manager.path).font(SBFont.mono(12)).textSelection(.enabled)
            if let version = manager.installedVersion, manager.ready {
                Label("Installed · \(version)", systemImage: "checkmark.circle")
                    .foregroundStyle(theme.accent.color)
            } else if !manager.busy {
                Text("Unavailable")
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if manager.ready, onReady != nil {
            Button("Continue") { onReady?() }
        }
        if !manager.ready && !settings {
            if let path = manager.systemPaths.first {
                Button("Use \(path)") { candidate = Candidate(id: path, system: true) }
                    .lineLimit(1).truncationMode(.middle).help(path)
            }
        }
        HStack(spacing: 8) {
            if !manager.ready || (manager.updateAvailable && manager.source == .managed) {
                if manager.managedInstalled && !manager.updateAvailable && manager.source != .managed {
                    Button("Use managed copy") { manager.useManaged() }
                } else {
                    Button(manager.updateAvailable ? "Update kubectl" : "Download kubectl · ~60 MB") { manager.install() }
                        .buttonStyle(PrimaryButtonStyle(theme: theme, height: 28, horizontalPadding: 10, fontSize: 12))
                        .help("Download \(KubectlManager.version) from dl.k8s.io for this Mac")
                }
            }
            if !settings {
                Button("Choose…", action: choose)
                Button { manager.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Check again")
            } else {
                if manager.source == .managed && manager.ready {
                    Button("Check for updates") {
                        checked = true
                        manager.checkForUpdates()
                    }
                } else {
                    Button("Refresh") { manager.refresh() }
                }
                if manager.managedInstalled {
                    Button("Remove managed copy…") { removing = true }
                }
            }
        }
        if settings && checked && manager.error == nil && manager.ready && manager.source == .managed && !manager.updateAvailable {
            Text("Up to date for this release of Termstead.").foregroundStyle(theme.textSecondary.color)
        }
    }

    @ViewBuilder private var systemChoices: some View {
        ForEach(manager.systemPaths, id: \.self) { path in
            Button("System · \(path)") { candidate = Candidate(id: path, system: true) }
        }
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
