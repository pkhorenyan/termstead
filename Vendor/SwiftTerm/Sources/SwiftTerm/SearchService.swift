//
//  SearchService.swift
//  SwiftTerm
//
//  Ported and adapted from the xterm.js search addon infrastructure.
//

import Foundation

final class SearchService {
    private enum Constants {
        static let defaultHighlightLimit = 1000
    }

    private let terminal: Terminal
    private let state = SearchState()
    private let lineCache: SearchLineCache
    private let engine: SearchEngine
    private var lastSelection: SearchSelection?

    private(set) var lastResult: SearchResult?
    private var highlightKey: HighlightKey?
    private var highlightColumns: [Int: IndexSet] = [:]

    private struct HighlightKey: Equatable {
        var term: String
        var options: SearchOptions
        var rows: Range<Int>
    }

    /// Highlight only visible rows, independently of navigation and selection.
    /// Cache until the query, viewport or terminal contents change.
    func highlightedColumns(term: String, options: SearchOptions, rows: Range<Int>) -> [Int: IndexSet] {
        let key = HighlightKey(term: term, options: options, rows: rows)
        if highlightKey == key { return highlightColumns }
        let previous = highlightKey
        highlightKey = key
        let buffer = terminal.displayBuffer
        let visible = rows.clamped(to: 0..<buffer.lines.count)
        guard !term.isEmpty, !visible.isEmpty else {
            highlightColumns = [:]
            return [:]
        }

        if !options.regex && !options.wholeWord {
            // Keep at most one viewport. Scrolling only exposes a strip of
            // new rows, even when the first row starts mid-way through JSON.
            if let previous, previous.term == term, previous.options == options,
               previous.rows.overlaps(visible) {
                highlightColumns = highlightColumns.filter { visible.contains($0.key) }
                if visible.lowerBound < previous.rows.lowerBound {
                    highlightLiteral(term, options, rows: visible.lowerBound..<previous.rows.lowerBound)
                }
                if visible.upperBound > previous.rows.upperBound {
                    highlightLiteral(term, options, rows: previous.rows.upperBound..<visible.upperBound)
                }
            } else {
                highlightColumns = [:]
                highlightLiteral(term, options, rows: visible)
            }
            return highlightColumns
        }

        // Regex and whole-word searches require the full logical line.
        highlightColumns = [:]
        var startRow = max(0, rows.lowerBound)
        // A match may start above the viewport and wrap onto its first row.
        while startRow > 0 && buffer.lines[startRow].isWrapped { startRow -= 1 }
        var position = Position(col: 0, row: startRow)
        while let match = engine.find(term: term, startRow: position.row, startCol: position.col,
                                      searchOptions: options, endRow: rows.upperBound) {
            let range = selectionRange(for: match)
            let first = max(rows.lowerBound, range.start.row)
            let last = min(rows.upperBound - 1, range.end.row)
            if first <= last {
                for row in first...last {
                    let lower = row == range.start.row ? range.start.col : 0
                    let upper = row == range.end.row ? range.end.col : terminal.cols
                    if lower < upper { highlightColumns[row, default: IndexSet()].insert(integersIn: lower..<upper) }
                }
            }
            let next = advancePosition(from: range.start, by: max(match.size, 1))
            guard Position.compare(position, next) == .before else { break }
            position = next
        }
        return highlightColumns
    }

    /// Scan a bounded slice of each wrapped line once. NSString reports UTF-16
    /// offsets, so map them to cells while copying text instead of walking
    /// from the start of the logical line again for every match.
    private func highlightLiteral(_ term: String, _ options: SearchOptions, rows: Range<Int>) {
        let buffer = terminal.displayBuffer
        let cols = max(terminal.cols, 1)
        let compare: NSString.CompareOptions = options.caseSensitive ? [] : .caseInsensitive
        // Allow two cells per character and a wrap pad before a wide glyph.
        let margin = 1 + 2 * term.utf8.count / max(cols - 1, 1)
        var row = rows.lowerBound
        while row > max(0, rows.lowerBound - margin), buffer.lines[row].isWrapped { row -= 1 }
        let limit = min(buffer.lines.count, rows.upperBound + margin)
        var text = ""
        var cells: [Range<Int>] = []
        while row < rows.upperBound {
            text.removeAll(keepingCapacity: true)
            cells.removeAll(keepingCapacity: true)
            repeat {
                let line = buffer.lines[row]
                let wraps = row + 1 < buffer.lines.count && buffer.lines[row + 1].isWrapped
                var end = min(cols, wraps ? line.count : min(line.count, line.getTrimmedLength()))
                if wraps, end > 0, line[end - 1].code == 0, line[end - 1].width <= 1,
                   buffer.lines[row + 1].getWidth(index: 0) == 2 { end -= 1 }
                var col = 0
                while col < end {
                    let cell = line[col]
                    let char: Character = cell.code == 0 ? " " : terminal.getCharacter(for: cell)
                    text.append(char)
                    let width = cell.width == 2 && col + 1 < end && line[col + 1].code == 0 ? 2 : 1
                    let start = row * cols + col
                    for _ in char.utf16 { cells.append(start..<(start + width)) }
                    col += width
                }
                row += 1
                if !wraps { break }
            } while row < limit

            let string = text as NSString
            var cursor = 0
            while cursor < string.length {
                let match = string.range(of: term, options: compare,
                                         range: NSRange(location: cursor, length: string.length - cursor))
                guard match.location != NSNotFound, match.length > 0 else { break }
                cursor = NSMaxRange(match)
                let start = max(cells[match.location].lowerBound, rows.lowerBound * cols)
                let end = min(cells[cursor - 1].upperBound, rows.upperBound * cols)
                var index = start
                while index < end {
                    let y = index / cols
                    let next = min(end, (y + 1) * cols)
                    highlightColumns[y, default: IndexSet()].insert(integersIn: (index % cols)..<(next - y * cols))
                    index = next
                }
            }
        }
    }

    private(set) var bufferRevision = 0

    /// Count literal matches once per logical line. Yield between batches so
    /// counting scrollback does not delay editing or repainting the terminal.
    @MainActor
    func matchCount(term: String, caseSensitive: Bool) async -> (total: Int, current: Int?)? {
        let revision = bufferRevision
        let buffer = terminal.displayBuffer
        let active = lastResult
        let compare: NSString.CompareOptions = caseSensitive ? [] : .caseInsensitive
        let end = buffer.lines.count
        var row = 0
        var total = 0
        var current: Int?
        guard !term.isEmpty else { return (0, nil) }

        while row < end {
            var text = ""
            var activeOffset: Int?
            repeat {
                let wraps = row + 1 < end && buffer.lines[row + 1].isWrapped
                let line = buffer.lines[row]
                let trimsWrapPad = wraps && line.count > 0 && line[line.count - 1].code == 0
                    && line[line.count - 1].width <= 1 && buffer.lines[row + 1].getWidth(index: 0) == 2
                let character = { self.terminal.getCharacter(for: $0) }
                if let active, active.row == row {
                    let prefix = buffer.translateBufferLineToString(lineIndex: row, trimRight: false,
                        endCol: active.col, skipNullCellsFollowingWide: true, characterProvider: character)
                    activeOffset = text.utf16.count + prefix.utf16.count
                }
                let fragment = buffer.translateBufferLineToString(lineIndex: row, trimRight: !wraps,
                    endCol: trimsWrapPad ? line.count - 1 : -1,
                    skipNullCellsFollowingWide: true, characterProvider: character)
                text += fragment.replacingOccurrences(of: "\u{0}", with: " ")
                row += 1
                if row.isMultiple(of: 64) {
                    await Task.yield()
                    guard !Task.isCancelled, revision == bufferRevision else { return nil }
                }
                if !wraps { break }
            } while row < end

            let line = text as NSString
            var cursor = 0
            while cursor < line.length {
                let match = line.range(of: term, options: compare,
                                       range: NSRange(location: cursor, length: line.length - cursor))
                guard match.location != NSNotFound, match.length > 0 else { break }
                cursor = NSMaxRange(match)
                total += 1
                if activeOffset == match.location { current = total }
                if total.isMultiple(of: 2048) {
                    await Task.yield()
                    guard !Task.isCancelled, revision == bufferRevision else { return nil }
                }
            }
        }
        return (total, current)
    }

    init (terminal: Terminal) {
        self.terminal = terminal
        let cache = SearchLineCache(terminal: terminal)
        self.lineCache = cache
        self.engine = SearchEngine(terminal: terminal, lineCache: cache)
    }

    /**
     * Invalidates the current search snapshot due to content or size changes.
     * The cache should be invalidated when either the content of the buffer or the buffer dimensions change
     * because the snapshot has direct mappings to buffer line and locations.
    */
    func invalidate () {
        bufferRevision &+= 1
        highlightKey = nil
        highlightColumns = [:]
        lineCache.invalidate()
        lastResult = nil
        lastSelection = nil
    }

    func reset () {
        bufferRevision &+= 1
        highlightKey = nil
        highlightColumns = [:]
        lineCache.invalidate()
        state.reset()
        lastResult = nil
        lastSelection = nil
    }

    func updateLastSelection (_ selection: SearchSelection?) {
        lastSelection = selection
    }

    @discardableResult
    func findNext (term: String, options: SearchOptions = SearchOptions()) -> SearchResult? {
        guard state.isValidSearchTerm(term) else {
            lastResult = nil
            lastSelection = nil
            state.reset()
            return nil
        }

        state.lastSearchOptions = options
        let result = engine.findNextWithSelection(term: term, searchOptions: options, cachedSearchTerm: state.cachedSearchTerm, previousSelection: lastSelection)
        state.cachedSearchTerm = term

        lastResult = result
        lastSelection = result.map { selection(for: $0) }
        return result
    }

    @discardableResult
    func findPrevious (term: String, options: SearchOptions = SearchOptions()) -> SearchResult? {
        guard state.isValidSearchTerm(term) else {
            lastResult = nil
            lastSelection = nil
            state.reset()
            return nil
        }

        state.lastSearchOptions = options
        let result = engine.findPreviousWithSelection(term: term, searchOptions: options, cachedSearchTerm: state.cachedSearchTerm, previousSelection: lastSelection)
        state.cachedSearchTerm = term

        lastResult = result
        lastSelection = result.map { selection(for: $0) }
        return result
    }

    func findAll (term: String, options: SearchOptions = SearchOptions(), limit: Int = Constants.defaultHighlightLimit) -> [SearchResult] {
        guard state.isValidSearchTerm(term) else {
            return []
        }

        lineCache.initLinesCache()

        var results: [SearchResult] = []
        var prevResult: SearchResult?
        var result = engine.find(term: term, startRow: 0, startCol: 0, searchOptions: options)

        while let match = result {
            if results.count >= limit {
                break
            }
            if let prevResult, prevResult.row == match.row && prevResult.col == match.col {
                break
            }
            results.append(match)
            prevResult = match

            let nextPosition = advancePosition(from: Position(col: match.col, row: match.row), by: max(match.size, 1))
            result = engine.find(term: term, startRow: nextPosition.row, startCol: nextPosition.col, searchOptions: options)
        }

        return results
    }

    func selectionRange (for result: SearchResult) -> (start: Position, end: Position) {
        let start = Position(col: result.col, row: result.row)
        let end = advancePosition(from: start, by: max(result.size, 0))
        return (start, end)
    }

    private func selection (for result: SearchResult) -> SearchSelection {
        let range = selectionRange(for: result)
        return SearchSelection(start: range.start, end: range.end)
    }

    private func advancePosition (from position: Position, by cells: Int) -> Position {
        guard cells > 0 else {
            return position
        }
        let cols = max(terminal.cols, 1)
        let linearStart = position.row * cols + position.col
        let linearEnd = linearStart + cells
        let newRow = linearEnd / cols
        let newCol = linearEnd % cols
        return Position(col: newCol, row: newRow)
    }
}
