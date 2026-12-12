#if os(macOS)
import AppKit

/// A separate click target beside the native scrollbar. Indexing yields to
/// the main run loop between small batches and cancels when its input changes.
final class SearchOverviewView: NSView {
    static let laneWidth: CGFloat = 7
    private weak var terminalView: TerminalView?
    private var key: Key?
    private var generation: UInt = 0
    private var pending: DispatchWorkItem?
    private var groups: [Int: SearchResult] = [:]
    private(set) var results: [SearchResult] = []

    private struct Key: Equatable {
        var term: String
        var options: SearchOptions
        var revision: UInt
        var columns: Int
        var lineCount: Int
        var height: CGFloat
    }

    init(terminal: TerminalView) {
        terminalView = terminal
        super.init(frame: .zero)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Search matches in terminal history")
        toolTip = "Click a search mark to jump to its match"
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    deinit { pending?.cancel() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func refresh() {
        guard let view = terminalView, let search = view.search else { return }
        let next = Key(term: view.searchHighlightTerm, options: view.searchHighlightOptions,
                       revision: search.revision, columns: view.terminal.cols,
                       lineCount: view.terminal.displayBuffer.lines.count, height: bounds.height)
        isHidden = next.term.isEmpty
        guard key != next else { return }
        needsDisplay = true
        key = next
        generation &+= 1
        pending?.cancel()
        groups.removeAll(keepingCapacity: true)
        results = []
        guard !isHidden, next.height > 4, next.lineCount > 0 else { return }
        let token = generation
        let job = DispatchWorkItem { [weak self] in self?.scan(from: 0, generation: token) }
        pending = job
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: job)
    }

    private func scan(from firstRow: Int, generation token: UInt) {
        guard token == generation, let key, let view = terminalView,
              view.search.revision == key.revision, !isHidden else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.004
        var row = firstRow
        while row < key.lineCount {
            let end = min(row + 128, key.lineCount)
            if let result = view.search.firstMatch(term: key.term, options: key.options,
                                                  startRow: row, endRow: end) {
                // At most one representative per four-point band, even when
                // a short query matches millions of cells in the scrollback.
                let bucket = Int(y(forRow: result.row) / 4)
                if groups[bucket] == nil { groups[bucket] = result }
                row = max(row + 1, result.row + 1)
            } else {
                row = end
            }
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
        }
        results = groups.values.sorted { $0.row < $1.row }
        needsDisplay = true
        if row < key.lineCount {
            let nextRow = row
            DispatchQueue.main.async { [weak self] in self?.scan(from: nextRow, generation: token) }
        }
    }

    func y(forRow row: Int) -> CGFloat {
        let count = max(1, (key?.lineCount ?? 1) - 1)
        return 2 + CGFloat(max(0, min(row, count))) / CGFloat(count) * max(0, bounds.height - 4)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let view = terminalView else { return }
        view.nativeBackgroundColor.setFill()
        bounds.fill()
        view.searchOverviewColor.withAlphaComponent(0.85).setFill()
        for result in results {
            NSRect(x: 2, y: y(forRow: result.row) - 1, width: 3, height: 2).fill()
        }
        if let result = view.search.lastResult, view.selection.active,
           view.selection.start.row == result.row, view.selection.start.col == result.col {
            let rect = NSRect(x: 0.5, y: y(forRow: result.row) - 2, width: bounds.width - 1, height: 4)
            view.searchOverviewColor.setFill()
            rect.fill()
            view.nativeForegroundColor.setStroke()
            let outline = NSBezierPath(rect: rect)
            outline.lineWidth = 0.5
            outline.stroke()
        }
    }

    @discardableResult
    func jump(at point: NSPoint) -> Bool {
        guard !isHidden, let view = terminalView, key?.revision == view.search.revision,
              let result = results.min(by: { abs(y(forRow: $0.row) - point.y) < abs(y(forRow: $1.row) - point.y) }),
              abs(y(forRow: result.row) - point.y) <= 6 else { return false }
        if let navigate = view.onSearchOverviewResult {
            navigate(result.row, result.col, result.size)
        } else {
            view.revealSearchResult(row: result.row, column: result.col, size: result.size)
        }
        needsDisplay = true
        return true
    }

    override func mouseDown(with event: NSEvent) { jump(at: convert(event.locationInWindow, from: nil)) }
    override func scrollWheel(with event: NSEvent) { terminalView?.scrollWheel(with: event) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func accessibilityPerformPress() -> Bool {
        guard let result = results.first else { return false }
        return jump(at: NSPoint(x: bounds.midX, y: y(forRow: result.row)))
    }
}
#endif
