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

    @State private var choosingSource = false
    @State private var hoveredPath: String?

    private var selectedPath: String? {
        if let suggestedPath, manager.installations.contains(where: { $0.path == suggestedPath }) {
            return suggestedPath
        }
        if manager.ready { return manager.path }
        return manager.installations.first?.path
    }

    private var sourceName: String {
        if manager.ready && manager.source == .custom && selectedPath == manager.path { return "Custom path" }
        return manager.installations.first { $0.path == selectedPath }?.name ?? "System"
    }

    var body: some View {
        VStack(spacing: 0) {
            if settings || !manager.ready || onReady != nil {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(manager.ready ? "kubectl" : "kubectl is required")
                            .font(SBFont.ui(13, .regular))
                            .foregroundStyle(theme.text.color)
                        if let version = manager.installedVersion {
                            Text(version).foregroundStyle(theme.accent.color)
                        }
                        Spacer()
                        if manager.busy {
                            ProgressView().controlSize(.small)
                        } else {
                            Button { manager.refresh() } label: {
                                Image(systemName: "arrow.clockwise").frame(width: 24, height: 20)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Refresh kubectl installations")
                            .help("Refresh kubectl installations")
                        }
                    }
                    if let path = selectedPath {
                        HStack(spacing: 10) {
                            sourceButton
                            if settings { controls }
                        }
                        Text(path).font(SBFont.mono(11.5))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    } else if !manager.busy {
                        Text("Install kubectl on this Mac, then refresh or choose its location.")
                    }
                    if !settings || selectedPath == nil {
                        controls.padding(.top, 4)
                    }
                    if let error = manager.error {
                        Text(error).foregroundStyle(theme.ansiRed.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if settings {
                        Text("The selected executable applies to all new Kubernetes connections.")
                            .foregroundStyle(theme.textFaint.color)
                    }
                }
                .font(SBFont.ui(12))
                .foregroundStyle(theme.textSecondary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, settings ? 10 : 14)
                .background {
                    if !settings {
                        RoundedRectangle(cornerRadius: 10).fill(theme.elevated.color)
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.borderStronger.color))
                    }
                }
                .disabled(manager.busy)
            }
        }
        .onAppear { manager.refresh() }
        .onChange(of: manager.path) { suggestedPath = nil }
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
            if !settings || selectedPath == nil { Spacer() }
            if let selectedPath {
                let active = manager.ready && selectedPath == manager.path
                Button {
                    if active { onReady?() }
                    else { candidate = Candidate(id: selectedPath, system: true) }
                } label: {
                    Text(active && onReady != nil ? "Continue" : "Use").frame(width: 62)
                }
                .buttonStyle(PrimaryButtonStyle(theme: theme, height: 30, horizontalPadding: 12, fontSize: 12))
                .disabled(active && onReady == nil)
                .opacity(active && onReady == nil ? 0.45 : 1)
            }
            Button(action: choose) { Text("Choose…").frame(width: 62) }
                .buttonStyle(SecondaryButtonStyle(theme: theme, height: 30, fontSize: 12))
                .help("Choose a local kubectl executable")
        }
        .fixedSize(horizontal: settings && selectedPath != nil, vertical: false)
    }

    private var sourceButton: some View {
        GeometryReader { geometry in
            Button { choosingSource.toggle() } label: {
                HStack {
                    Text(sourceName).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                }
                .font(SBFont.ui(14))
                .foregroundStyle(theme.text.color)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(FieldBackground(theme: theme))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("kubectl source, \(sourceName)")
            .popover(isPresented: $choosingSource, arrowEdge: .bottom) {
                sourceList(width: geometry.size.width)
            }
        }
        .frame(height: 36)
    }

    private func sourceList(width: CGFloat) -> some View {
        VStack(spacing: 4) {
            ForEach(manager.installations) { item in
                sourceOption(item.name, path: item.path)
            }
            if manager.source == .custom, let path = manager.path {
                sourceOption("Custom path", path: path)
            }
        }
        .font(SBFont.ui(13))
        .foregroundStyle(theme.text.color)
        .padding(8)
        // AppKit adds 13 points of popover chrome on each side.
        .frame(width: max(240, width - 26))
        .background(settings ? theme.inset.color : theme.elevated.color)
        .onDisappear { hoveredPath = nil }
    }

    private func sourceOption(_ name: String, path: String) -> some View {
        Button {
            suggestedPath = path == manager.path ? nil : path
            choosingSource = false
        } label: {
            HStack {
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer()
                if path == selectedPath { Image(systemName: "checkmark") }
            }
            .padding(8)
            .background(hoveredPath == path ? theme.selected.color : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hoveredPath = path }
            else if hoveredPath == path { hoveredPath = nil }
        }
        .help(path)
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
