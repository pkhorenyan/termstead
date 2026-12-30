import SwiftUI

struct KubernetesDashboardView: View {
    @Environment(\.theme) private var theme
    let model: KubernetesBrowser
    private let columns = [GridItem(.adaptive(minimum: 190), spacing: 12)]

    @State private var width: CGFloat = 0

    private var summaryColumns: [GridItem] {
        let count = width >= 792 ? 4 : width >= 390 ? 2 : 1
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    var body: some View {
        if let data = model.dashboard {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    LazyVGrid(columns: summaryColumns, spacing: 12) {
                        health("Nodes", data.nodes, kind: .nodes)
                        health("Pods", data.pods, kind: .pods)
                        usage("CPU", data.cpu, format: { $0.formatted(.number.precision(.fractionLength(0...2))) + " cores" })
                        usage("Memory", data.memory, format: {
                            ByteCountFormatter.string(fromByteCount: Int64(min(max(0, $0), 9e18)), countStyle: .binary)
                        })
                    }
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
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
                                        .font(SBFont.mono(13))
                                    Image(systemName: "chevron.right").font(.caption)
                                }.padding(12).background(theme.elevated.color, in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain)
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
                            if let target = warning.podTarget {
                                Button { model.openPod(target) } label: {
                                    warningRow(warning)
                                }
                                .buttonStyle(.plain)
                                .help("Open " + target.namespace + "/" + target.name)
                            } else {
                                warningRow(warning)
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
        } else {
            ProgressView("Loading cluster…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func warningRow(_ warning: KubernetesResource) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(theme.ansiYellow.color)
            VStack(alignment: .leading, spacing: 4) {
                Text(warning.namespace).font(SBFont.mono(12, .bold))
                Text(warning.detail).font(SBFont.mono(12)).lineSpacing(3).foregroundStyle(theme.text.color)
            }
            Spacer()
            Text(warning.age).foregroundStyle(theme.textSecondary.color)
            if warning.podTarget != nil {
                Image(systemName: "chevron.right").foregroundStyle(theme.textSecondary.color)
            }
        }
        .contentShape(Rectangle())
    }

    private func health(_ title: String, _ value: KubernetesDashboard.Health?, kind: KubernetesKind) -> some View {
        Button {
            model.selectKind(kind, allNamespaces: true)
        } label: {
            card(title) {
                if let value {
                    let total = Double(max(1, value.total))
                    let ready = Double(value.ready) / total
                    let finished = Double(value.succeeded) / total
                    ring(ready: ready, completed: finished, warning: value.unhealthy > 0) {
                        Text("\(value.ready)/\(value.total)").font(SBFont.mono(15, .bold))
                        Text("ready").font(.system(size: 12))
                    }
                    HStack(spacing: 6) {
                        if value.succeeded > 0 { Text("\(value.succeeded) completed") }
                        Text("\(value.unhealthy) unhealthy")
                            .foregroundStyle(value.unhealthy > 0 ? theme.ansiYellow.color : theme.textSecondary.color)
                    }.font(.system(size: 12))
                } else {
                    Text("Unavailable").foregroundStyle(theme.textSecondary.color)
                }
            }
        }.buttonStyle(.plain)
    }

    private func usage(_ title: String, _ value: KubernetesDashboard.Usage, format: (Double) -> String) -> some View {
        card(title) {
            ring(ready: (value.percent ?? 0) / 100) {
                Text(value.percent.map { $0.formatted(.number.precision(.fractionLength(1))) + "%" } ?? "—")
                    .font(SBFont.mono(15, .bold))
            }
            let used = value.used.map(format) ?? "—"
            let capacity = value.allocatable.map(format) ?? "—"
            Text("\(used) / \(capacity)").font(SBFont.mono(12)).foregroundStyle(theme.textSecondary.color)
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
