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
                            ForEach(section.rows.indices, id: \.self) { index in
                                let row = section.rows[index]
                                HStack(alignment: .firstTextBaseline, spacing: 16) {
                                    Text(row.label)
                                        .foregroundStyle(theme.textSecondary.color)
                                        .frame(width: 160, alignment: .leading)
                                    Text(verbatim: row.value)
                                        .lineSpacing(3)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                } else {
                    ProgressView("Loading pod details…")
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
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
