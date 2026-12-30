import SwiftUI

struct KubernetesDashboardView: View {
    @Environment(\.theme) private var theme
    let model: KubernetesBrowser
    private let columns = [GridItem(.adaptive(minimum: 190), spacing: 12)]

    var body: some View {
        if let data = model.dashboard {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    LazyVGrid(columns: columns, spacing: 12) {
                        health("Nodes", data.nodes, kind: .nodes)
                        health("Pods", data.pods, kind: .pods)
                        usage("CPU", data.cpu, format: { $0.formatted(.number.precision(.fractionLength(0...2))) + " cores" })
                        usage("Memory", data.memory, format: {
                            ByteCountFormatter.string(fromByteCount: Int64(min(max(0, $0), 9e18)), countStyle: .binary)
                        })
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
                                        .font(.system(size: 14).monospacedDigit())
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
                Text(warning.namespace).font(.system(size: 13, weight: .medium))
                Text(warning.detail).lineSpacing(3).foregroundStyle(theme.text.color)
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
                    Text("\(value.ready) / \(value.total) ready").font(.system(size: 19, weight: .medium))
                    HStack {
                        if value.succeeded > 0 { Text("\(value.succeeded) completed") }
                        Text("\(value.unhealthy) unhealthy")
                            .foregroundStyle(value.unhealthy > 0 ? theme.ansiYellow.color : theme.textSecondary.color)
                    }.font(.system(size: 13))
                } else {
                    Text("Unavailable").foregroundStyle(theme.textSecondary.color)
                }
            }
        }.buttonStyle(.plain)
    }

    private func usage(_ title: String, _ value: KubernetesDashboard.Usage, format: (Double) -> String) -> some View {
        card(title) {
            if let percent = value.percent {
                Text(percent.formatted(.number.precision(.fractionLength(1))) + "%")
                    .font(.system(size: 19, weight: .medium))
                ProgressView(value: min(100, max(0, percent)), total: 100).tint(theme.accent.color)
            }
            let used = value.used.map(format) ?? "—"
            let capacity = value.allocatable.map(format) ?? "—"
            Text("\(used) / \(capacity)").font(.system(size: 13)).foregroundStyle(theme.textSecondary.color)
        }
    }

    private func card<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(theme.textSecondary.color)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 105, alignment: .topLeading)
        .background(theme.elevated.color, in: RoundedRectangle(cornerRadius: 10))
    }
}
