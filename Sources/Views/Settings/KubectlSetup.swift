import SwiftUI

/// The same local tool is used for all Kubernetes connections.
struct KubectlSetup: View {
    @Environment(\.theme) private var theme
    var settings = false
    var onReady: (() -> Void)?
    var manager = KubectlManager.shared

    @State private var candidate: Candidate?
    @State private var suggestedPath: String?

    private struct Candidate: Identifiable {
        let id: String
        let system: Bool
    }

    private var suggested: KubectlManager.Installation? {
        guard !manager.ready else { return nil }
        return manager.installations.first { $0.path == suggestedPath } ?? manager.installations.first
    }

    private var sourceName: String {
        if let suggested { return suggested.name }
        if manager.source == .custom { return "Custom path" }
        return manager.installations.first { $0.path == manager.path }?.name ?? "System"
    }

    private var compactButton: SecondaryButtonStyle {
        SecondaryButtonStyle(theme: theme, height: 26, horizontalPadding: 10, fontSize: 12)
    }

    var body: some View {
        VStack(spacing: 0) {
            if settings || !manager.ready || onReady != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if !manager.ready {
                        Text("kubectl is required")
                            .font(SBFont.ui(13))
                            .foregroundStyle(theme.text.color)
                        if !manager.busy && manager.installations.isEmpty {
                            Text("Install kubectl, then refresh or choose its location.")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    controls
                    if settings, let path = suggested?.path ?? manager.path {
                        Text(path).font(SBFont.mono(11.5)).lineLimit(1)
                            .truncationMode(.middle).help(path).textSelection(.enabled)
                    }
                    if let error = manager.error {
                        Text(error).foregroundStyle(theme.ansiRed.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if settings {
                        Text("The selected executable applies to all new Kubernetes connections.")
                    }
                }
                .font(SBFont.ui(12))
                .foregroundStyle(theme.textSecondary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 4)
            }
        }
        .onAppear { manager.refresh() }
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
    }

    private var controls: some View {
        HStack(spacing: 8) {
            if manager.ready || suggested != nil {
                sourceButton
                Spacer(minLength: 0)
            }
            if let suggested {
                Button { candidate = Candidate(id: suggested.path, system: true) } label: {
                    Text("Use").frame(width: 60)
                }
                    .buttonStyle(compactButton)
                    .accessibilityLabel("Use kubectl from \(suggested.name)")
            } else if let version = manager.installedVersion {
                Text(version).foregroundStyle(theme.accent.color)
                if let onReady {
                    Button("Continue", action: onReady).buttonStyle(compactButton)
                }
            }
            if !manager.ready {
                Button(action: choose) { Text("Choose…").frame(width: 60) }
                    .buttonStyle(compactButton)
                    .help("Choose a local kubectl executable")
            }
            if manager.busy {
                ProgressView().controlSize(.small)
            } else {
                Button { manager.refresh() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 14)
                }
                .buttonStyle(.plain)
                .frame(width: 24, height: 26)
                .accessibilityLabel("Refresh kubectl installations")
                .help("Refresh kubectl installations")
            }
        }
        .disabled(manager.busy)
    }

    private var sourceButton: some View {
        Menu {
            ForEach(manager.installations) { item in
                Button(item.name) {
                    if manager.ready { candidate = Candidate(id: item.path, system: true) }
                    else { suggestedPath = item.path }
                }
            }
            if manager.ready {
                Divider()
                Button("Custom path…", action: choose)
            }
        } label: {
            Text(sourceName).lineLimit(1).truncationMode(.middle)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: 150)
        .foregroundStyle(theme.text.color)
        .help(suggested?.path ?? manager.path ?? "")
        .accessibilityLabel("kubectl source, \(sourceName)")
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
