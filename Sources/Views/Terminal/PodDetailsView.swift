import SwiftUI

struct PodDetailsView: View {
    @Environment(\.theme) private var theme
    let client: KubernetesClient
    let context: String
    let pod: KubernetesResource
    let revision: Int
    @State private var details: KubernetesPodDetails?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let error {
                    Text(error).foregroundStyle(theme.ansiRed.color)
                } else if let details {
                    ForEach(details.sections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title)
                                .font(.system(size: 15, weight: .semibold))
                            Divider1(theme.border)
                            ResourceDetailRows(rows: section.rows)
                        }
                    }
                } else {
                    ProgressView("Loading pod details…")
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
        }
        .task(id: revision) {
            do {
                let result = try await client.podDetails(pod: pod, context: context)
                guard !Task.isCancelled else { return }
                details = result
                error = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}


struct ResourceDetailsView: View {
    @Environment(\.theme) private var theme
    let resource: KubernetesResource

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Metadata").font(.system(size: 15, weight: .semibold))
                Divider1(theme.border)
                ResourceDetailRows(rows: metadata)
                if !resource.details.isEmpty {
                    Text(resource.kind.title).font(.system(size: 15, weight: .semibold))
                    Divider1(theme.border)
                    ResourceDetailRows(rows: resource.details)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
        }
    }

    private var metadata: [KubernetesPodDetails.Row] {
        var rows: [KubernetesPodDetails.Row] = [.init(label: "Name", value: resource.name)]
        if !resource.namespace.isEmpty { rows.append(.init(label: "Namespace", value: resource.namespace)) }
        if let created = resource.created { rows.append(.init(label: "Created", value: created)) }
        rows.append(.init(label: "UID", value: resource.id))
        for key in resource.labels.keys.sorted() {
            rows.append(.init(label: "Label", value: "\(key)=\(resource.labels[key] ?? "")"))
        }
        return rows
    }
}

private struct ResourceDetailRows: View {
    @Environment(\.theme) private var theme
    let rows: [KubernetesPodDetails.Row]

    var body: some View {
        ForEach(rows.indices, id: \.self) { index in
            let row = rows[index]
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(row.label)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: 124, alignment: .leading)
                Text(verbatim: row.value).font(SBFont.mono(12))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
