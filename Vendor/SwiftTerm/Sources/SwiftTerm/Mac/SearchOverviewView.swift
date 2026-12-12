#if os(macOS)
import AppKit

/// A separate click target beside the scrollbar, aligned with visible text rows.
final class SearchOverviewView: NSView {
    static let laneWidth: CGFloat = 7
    private weak var terminalView: TerminalView?
    private var key: Key?
    struct Mark {
        var row: Int
        var result: SearchResult
    }
    private(set) var marks: [Mark] = []

    private struct Key: Equatable {
        var term: String
        var options: SearchOptions
        var revision: UInt
        var columns: Int
        var lineCount: Int
        var topRow: Int
        var cellHeight: CGFloat
        var height: CGFloat
    }

    init(terminal: TerminalView) {
        terminalView = terminal
        super.init(frame: .zero)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Search matches in visible terminal rows")
        toolTip = "Click a search mark to jump to its match"
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func refresh() {
        guard let view = terminalView, let search = view.search else { return }
        let next = Key(term: view.searchHighlightTerm, options: view.searchHighlightOptions,
                       revision: search.revision, columns: view.terminal.cols,
                       lineCount: view.terminal.displayBuffer.lines.count,
                       topRow: view.terminal.displayBuffer.yDisp,
                       cellHeight: view.cellDimension.height, height: bounds.height)
        isHidden = next.term.isEmpty
        guard key != next else { return }
        needsDisplay = true
        key = next
        marks = []
        guard !isHidden, next.height > 0, next.cellHeight > 0 else { return }
        let rows = next.topRow..<max(next.topRow, min(next.lineCount,
            next.topRow + Int(ceil(next.height / next.cellHeight))))
        var byRow: [Int: SearchResult] = [:]
        for result in search.visibleResults(term: next.term, options: next.options, rows: rows) {
            let range = search.selectionRange(for: result)
            let first = max(rows.lowerBound, range.start.row)
            let last = min(rows.upperBound - 1, range.end.row)
            guard first <= last else { continue }
            for row in first...last {
                let lower = row == range.start.row ? range.start.col : 0
                let upper = row == range.end.row ? range.end.col : next.columns
                if lower < upper, byRow[row] == nil, y(forRow: row) < bounds.height {
                    byRow[row] = result
                }
            }
        }
        marks = byRow.map { Mark(row: $0.key, result: $0.value) }.sorted { $0.row < $1.row }
    }

    func y(forRow row: Int) -> CGFloat {
        guard let key else { return 0 }
        return (CGFloat(row - key.topRow) + 0.5) * key.cellHeight
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let view = terminalView else { return }
        view.nativeBackgroundColor.setFill()
        bounds.fill()
        view.searchOverviewColor.withAlphaComponent(0.85).setFill()
        for mark in marks {
            NSRect(x: 2, y: y(forRow: mark.row) - 1, width: 3, height: 2).fill()
        }
        if let result = view.search.lastResult, view.selection.active,
           view.selection.start.row == result.row, view.selection.start.col == result.col {
            let range = view.search.selectionRange(for: result)
            for mark in marks where mark.row >= range.start.row &&
                (mark.row < range.end.row || (mark.row == range.end.row && range.end.col > 0)) {
                let rect = NSRect(x: 0.5, y: y(forRow: mark.row) - 2, width: bounds.width - 1, height: 4)
                view.searchOverviewColor.setFill()
                rect.fill()
                view.nativeForegroundColor.setStroke()
                let outline = NSBezierPath(rect: rect)
                outline.lineWidth = 0.5
                outline.stroke()
            }
        }
    }

    @discardableResult
    func jump(at point: NSPoint) -> Bool {
        guard !isHidden, let view = terminalView, key?.revision == view.search.revision,
              let mark = marks.min(by: { abs(y(forRow: $0.row) - point.y) < abs(y(forRow: $1.row) - point.y) }),
              abs(y(forRow: mark.row) - point.y) <= 6 else { return false }
        let result = mark.result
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
        guard let mark = marks.first else { return false }
        return jump(at: NSPoint(x: bounds.midX, y: y(forRow: mark.row)))
    }
}
#endif
