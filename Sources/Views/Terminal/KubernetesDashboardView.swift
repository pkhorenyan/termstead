import SwiftUI

struct KubernetesDashboardView: View {
    @Environment(\.theme) private var theme
    let model: KubernetesBrowser
    private let columns = [GridItem(.adaptive(minimum: 190), spacing: 12)]

    @State private var hoveredWarning: String?
    @State private var hoveredKind: KubernetesKind?
    @State private var width: CGFloat = 0

    private var summaryColumns: [GridItem] {
        let count = width >= 792 ? 4 : width >= 390 ? 2 : 1
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    var body: some View {
        if let data = model.dashboard {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let error = model.error {
                        Text(error).foregroundStyle(theme.ansiYellow.color)
                    }
                    LazyVGrid(columns: summaryColumns, spacing: 12) {
                        health("Nodes", data.nodes, kind: .nodes)
                        health("Pods", data.pods, kind: .pods)
                        usage("CPU", data.cpu, format: { $0.formatted(.number.precision(.fractionLength(0...2))) + " cores" })
                        usage("Memory", data.memory, format: {
                            ByteCountFormatter.string(fromByteCount: Int64(min(max(0, $0), 9e18)), countStyle: .binary)
                        })
                    }
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
                    if let note = data.metricsNote {
                        Text(note).font(SBFont.ui(12)).foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Workloads").font(.system(size: 15, weight: .semibold))
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(KubernetesDashboard.workloadKinds) { kind in
                            Button {
                                model.selectKind(kind, allNamespaces: true)
                            } label: {
                                HStack {
                                    Text(kind.title)
                                    Spacer()
                                    Text(data.workloads[kind].map(String.init) ?? "—")
                                        .font(SBFont.ui(13))
                                    Image(systemName: "chevron.right").font(.caption)
                                }
                                .padding(12)
                                .background(hoveredKind == kind ? theme.selected.color : theme.elevated.color,
                                            in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .onHover { inside in
                                (inside ? NSCursor.pointingHand : NSCursor.arrow).set()
                                if inside { hoveredKind = kind }
                                else if hoveredKind == kind { hoveredKind = nil }
                            }
                        }
                    }
                    HStack {
                        Text("Recent warnings").font(.system(size: 15, weight: .semibold))
                        Spacer()
                        Button("Events") { model.selectKind(.events, allNamespaces: true) }
                            .buttonStyle(SecondaryButtonStyle(theme: theme))
                    }
                    if let warnings = data.warnings {
                        if warnings.isEmpty { Text("No warnings").foregroundStyle(theme.textSecondary.color) }
                        ForEach(warnings.prefix(8)) { warning in
                            Button {
                                if let target = warning.podTarget {
                                    model.openPod(target)
                                } else {
                                    model.openRelated(.events, name: warning.name, namespace: warning.namespace,
                                                      uid: warning.id)
                                }
                            } label: {
                                warningRow(warning)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 8)
                                    .background {
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(hoveredWarning == warning.id ? theme.selected.color : .clear)
                                            .padding(.vertical, -12)
                                    }
                            }
                            .buttonStyle(.plain)
                            .help(warning.podTarget.map { "Open " + $0.namespace + "/" + $0.name } ?? "Open event")
                            .onHover { inside in
                                (inside ? NSCursor.pointingHand : NSCursor.arrow).set()
                                if inside { hoveredWarning = warning.id }
                                else if hoveredWarning == warning.id { hoveredWarning = nil }
                            }
                            Divider1(theme.border)
                        }
                    } else {
                        Text("Events unavailable").foregroundStyle(theme.textSecondary.color)
                    }
                }
                .padding(18)
                .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
            }
        } else if let error = model.error, !model.loading {
            VStack(spacing: 12) {
                Text(error).multilineTextAlignment(.center)
                Button("Retry") { model.reload() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView("Loading cluster…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func warningRow(_ warning: KubernetesResource) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(theme.ansiYellow.color)
            VStack(alignment: .leading, spacing: 4) {
                Text(warning.namespace).font(SBFont.ui(13, .semibold))
                Text(warning.detail).font(SBFont.ui(13)).lineSpacing(3).foregroundStyle(theme.text.color)
            }
            Spacer()
            Text(warning.age).foregroundStyle(theme.textSecondary.color)
            Image(systemName: "chevron.right").foregroundStyle(theme.textSecondary.color)
        }
        .contentShape(Rectangle())
    }

    private func health(_ title: String, _ value: KubernetesDashboard.Health?, kind: KubernetesKind) -> some View {
        card(title) {
            if let value {
                Button { model.selectKind(kind, allNamespaces: true) } label: {
                    let total = Double(max(1, value.total))
                    ring(ready: Double(value.ready) / total, completed: Double(value.succeeded) / total,
                         warning: value.unhealthy > 0) {
                        Text("\(value.ready)/\(value.total)").font(SBFont.ui(15, .semibold))
                        Text("ready").font(.system(size: 12))
                    }
                }.buttonStyle(.plain)
                HStack(spacing: 6) {
                    if value.succeeded > 0 { Text("\(value.succeeded) completed") }
                    if kind == .pods && value.unhealthy > 0 {
                        let count = model.namespace.map { value.unhealthyByNamespace[$0, default: 0] } ?? value.unhealthy
                        Button { model.showUnhealthyPods() } label: {
                            HStack(spacing: 4) {
                                Text("\(count) unhealthy")
                                if let namespace = model.namespace { Text("· " + namespace).lineLimit(1) }
                                Image(systemName: "chevron.right")
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(theme.ansiYellow.color)
                        .help("Show unhealthy pods in " + (model.namespace ?? "all namespaces"))
                    } else {
                        Text("\(value.unhealthy) unhealthy")
                            .foregroundStyle(value.unhealthy > 0 ? theme.ansiYellow.color : theme.textSecondary.color)
                    }
                }.font(.system(size: 12))
            } else {
                Text("Unavailable").foregroundStyle(theme.textSecondary.color)
            }
        }
    }

    private func usage(_ title: String, _ value: KubernetesDashboard.Usage, format: (Double) -> String) -> some View {
        card(title) {
            ring(ready: (value.percent ?? 0) / 100) {
                Text(value.percent.map { $0.formatted(.number.precision(.fractionLength(1))) + "%" } ?? "—")
                    .font(SBFont.ui(15, .semibold))
            }
            let used = value.used.map(format) ?? "—"
            let capacity = value.allocatable.map(format) ?? "—"
            Text("\(used) / \(capacity)").font(SBFont.ui(13)).foregroundStyle(theme.textSecondary.color)
        }
    }

    private func ring<Content: View>(ready: Double, completed: Double = 0, warning: Bool = false,
                                      @ViewBuilder label: () -> Content) -> some View {
        ZStack {
            Circle().stroke(warning ? theme.ansiYellow.color : theme.borderStrong.color, lineWidth: 8)
            Circle().trim(from: 0, to: min(1, ready + completed))
                .stroke(theme.ansiBlue.color, lineWidth: 8)
                .rotationEffect(.degrees(-90))
            Circle().trim(from: 0, to: min(1, ready))
                .stroke(theme.accent.color, lineWidth: 8)
                .rotationEffect(.degrees(-90))
            VStack(spacing: 2) { label() }
        }
        .frame(width: 94, height: 94)
        .padding(.vertical, 6)
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(theme.textSecondary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 196, maxHeight: 196)
        .background(theme.elevated.color, in: RoundedRectangle(cornerRadius: 10))
    }
}
