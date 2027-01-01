import SwiftUI

/// The same local tool is used for all Kubernetes connections.
struct KubectlSetup: View {
    @Environment(\.theme) private var theme
    var settings = false
    var onReady: (() -> Void)?
    var manager = KubectlManager.shared

    @State private var candidate: Candidate?
    @State private var choosingSource = false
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
                        Label("Kubernetes requires kubectl on this Mac.", systemImage: "cube")
                            .font(SBFont.ui(13, .semibold))
                            .foregroundStyle(theme.text.color)
                        if !manager.busy && manager.installations.isEmpty {
                            Text("Install kubectl, then refresh or choose its location.")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    controls
                    if let path = suggested?.path ?? manager.path {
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
                .padding(12)
                .background(theme.elevated.color, in: RoundedRectangle(cornerRadius: 9))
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
            }
            if let suggested {
                Button("Use") { candidate = Candidate(id: suggested.path, system: true) }
                    .buttonStyle(PrimaryButtonStyle(theme: theme, height: 26, horizontalPadding: 12, fontSize: 12))
                    .accessibilityLabel("Use kubectl from \(suggested.name)")
            } else if let version = manager.installedVersion {
                Text(version).foregroundStyle(theme.accent.color)
                if let onReady {
                    Button("Continue", action: onReady).buttonStyle(compactButton)
                }
            }
            if !manager.ready {
                Button("Choose…", action: choose)
                    .buttonStyle(compactButton)
                    .help("Choose a local kubectl executable")
            }
            if manager.busy {
                ProgressView().controlSize(.small)
            } else {
                Button { manager.refresh() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 14)
                }
                .buttonStyle(compactButton)
                .accessibilityLabel("Refresh kubectl installations")
                .help("Refresh kubectl installations")
            }
        }
        .disabled(manager.busy)
    }

    private var sourceButton: some View {
        Button { choosingSource.toggle() } label: {
            HStack(spacing: 7) {
                Text(sourceName).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
        }
        .buttonStyle(SecondaryButtonStyle(theme: theme, height: 26, horizontalPadding: 10, fontSize: 12, filled: true))
        .accessibilityLabel("kubectl source, \(sourceName)")
        .popover(isPresented: $choosingSource, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(manager.installations) { item in
                    let selected = suggested?.path == item.path ||
                        (manager.ready && manager.source == .system && manager.path == item.path)
                    option(item.name, icon: "terminal", selected: selected) {
                        if manager.ready { candidate = Candidate(id: item.path, system: true) }
                        else { suggestedPath = item.path }
                    }
                    .help(item.path)
                }
                if !manager.installations.isEmpty { Divider().padding(.vertical, 4) }
                option("Custom path…", icon: "folder", selected: manager.ready && manager.source == .custom, action: choose)
            }
            .padding(8)
            .frame(width: 240)
            .background(theme.elevated.color)
        }
    }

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
