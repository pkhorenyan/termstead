import Foundation

enum RemoteFileSearch {
    static let resultLimit = 1_000

    struct Summary: Equatable {
        var skippedFolders = 0
        var reachedLimit = false
    }

    @MainActor
    static func run(query: String, from root: String, using source: any FileSource, showHidden: Bool,
                    limit: Int = resultLimit, onMatches: ([RemoteFile]) -> Void) async throws -> Summary {
        let rootListing = try await source.list(root)
        try Task.checkCancellation()
        let rootPath = rootListing.path
        var pending: [String] = []
        var visited = Set([rootPath])
        var summary = Summary()
        var remaining = limit
        var current = rootListing

        while true {
            try Task.checkCancellation()
            var matches: [RemoteFile] = []
            for file in current.files where (showHidden || !file.isHidden) &&
                RemotePath.parent(of: file.path) == current.path && file.path != current.path {
                if file.name.localizedStandardContains(query) {
                    if remaining == 0 {
                        if !matches.isEmpty { onMatches(matches) }
                        summary.reachedLimit = true
                        return summary
                    }
                    matches.append(file)
                    remaining -= 1
                }
                if file.kind == .directory { pending.append(file.path) }
            }
            if !matches.isEmpty { onMatches(matches) }

            current.files = []
            while let next = pending.popLast() {
                try Task.checkCancellation()
                guard visited.insert(next).inserted else { continue }
                do {
                    let listing = try await source.list(next)
                    try Task.checkCancellation()
                    guard listing.path == next else {
                        summary.skippedFolders += 1
                        continue
                    }
                    current = listing
                    break
                } catch {
                    try Task.checkCancellation()
                    if let error = error as? SFTPError, error == .notReady { throw error }
                    summary.skippedFolders += 1
                }
            }
            if current.files.isEmpty, pending.isEmpty { return summary }
        }
    }
}
