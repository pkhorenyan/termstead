//
//  SearchEngine.swift
//  SwiftTerm
//
//  Ported from xterm.js search addon infrastructure.
//

import Foundation

struct SearchResult: Equatable {
    let term: String
    let col: Int
    let row: Int
    let size: Int
}

struct SearchSelection {
    let start: Position
    let end: Position
}

final class SearchEngine {
    private let terminal: Terminal
    private let lineCache: SearchLineCache
    private let nonWordCharacters: Set<Character> = Set(" ~!@#$%^&*()+`-=[]{}|\\;:\"',./<>?")

    init (terminal: Terminal, lineCache: SearchLineCache) {
        self.terminal = terminal
        self.lineCache = lineCache
    }

    func find (term: String, startRow: Int, startCol: Int, searchOptions: SearchOptions? = nil, endRow: Int? = nil) -> SearchResult? {
        if term.isEmpty {
            return nil
        }
        if startCol > terminal.cols {
            return nil
        }

        lineCache.initLinesCache()
        let maxRow = min(endRow ?? terminal.displayBuffer.lines.count, terminal.displayBuffer.lines.count)
        guard startRow >= 0, startRow < maxRow else { return nil }

        let lines = terminal.displayBuffer.lines
        for row in startRow..<maxRow {
            // The first search already consumed every continuation of this
            // logical line. A miss must not rescan it once per screen row.
            if row > startRow && lines[row].isWrapped { continue }
            var position = SearchPosition(startCol: row == startRow ? startCol : 0, startRow: row)
            if let result = findInLine(term: term, searchPosition: &position,
                                       searchOptions: searchOptions, isReverseSearch: false) {
                return result.row < maxRow ? result : nil
            }
        }
        return nil
    }

    func findNextWithSelection (term: String, searchOptions: SearchOptions? = nil, cachedSearchTerm: String?, previousSelection: SearchSelection?) -> SearchResult? {
        var startCol = 0
        var startRow = 0
        if let previousSelection {
            if cachedSearchTerm == term {
                startCol = previousSelection.end.col
                startRow = previousSelection.end.row
            } else {
                startCol = previousSelection.start.col
                startRow = previousSelection.start.row
            }
        }

        if let result = find(term: term, startRow: startRow, startCol: startCol, searchOptions: searchOptions) {
            return result
        }
        guard previousSelection != nil else { return nil }
        return find(term: term, startRow: 0, startCol: 0, searchOptions: searchOptions, endRow: startRow + 1)
    }

    func findPreviousWithSelection (term: String, searchOptions: SearchOptions? = nil, cachedSearchTerm: String?, previousSelection: SearchSelection?) -> SearchResult? {
        if term.isEmpty {
            return nil
        }

        lineCache.initLinesCache()

        let maxRow = terminal.displayBuffer.lines.count - 1
        var startRow = maxRow
        var startCol = terminal.cols
        let isReverseSearch = true

        var searchPosition = SearchPosition(startCol: startCol, startRow: startRow)
        var result: SearchResult?

        if let previousSelection {
            startRow = previousSelection.start.row
            startCol = previousSelection.start.col
            searchPosition.startRow = startRow
            searchPosition.startCol = startCol
            if cachedSearchTerm != term {
                result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: false)
                if result == nil {
                    startRow = previousSelection.end.row
                    startCol = previousSelection.end.col
                    searchPosition.startRow = startRow
                    searchPosition.startCol = startCol
                }
            }
        }

        if result == nil {
            result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: isReverseSearch)
        }

        if result == nil {
            searchPosition.startCol = max(searchPosition.startCol, terminal.cols)
            if startRow - 1 >= 0 {
                for y in stride(from: startRow - 1, through: 0, by: -1) {
                    searchPosition.startRow = y
                    result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: isReverseSearch)
                    if result != nil {
                        break
                    }
                }
            }
        }

        if result == nil, previousSelection != nil, maxRow >= 0 {
            // Wrap even when the selection is on the bottom row. A wrapped
            // line can only be searched from its first physical row.
            let lines = terminal.displayBuffer.lines
            var first = min(startRow, maxRow)
            while first > 0 && lines[first].isWrapped { first -= 1 }
            searchPosition.startCol = terminal.cols
            for y in stride(from: maxRow, through: first, by: -1) {
                searchPosition.startRow = y
                result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: isReverseSearch)
                if result != nil {
                    break
                }
            }
        }

        return result
    }

    /// Count and preview take non-overlapping matches from the left. A
    /// backwards search for "00" in "1000" otherwise picks the last two
    /// zeros, which have no index in that list.
    private func lastLiteralMatch(_ term: String, in line: String, before end: String.Index,
                                  options: String.CompareOptions) -> Range<String.Index>? {
        let text = line as NSString
        let range = NSRange(location: 0, length: end.utf16Offset(in: line))
        let last = text.range(of: term, options: options.union(.backwards), range: range)
        guard last.location != NSNotFound, last.length > 0 else { return nil }
        // Keep the fast reverse lookup unless an earlier match overlaps it.
        let start = max(0, last.location - last.length + 1)
        let window = NSRange(location: start, length: NSMaxRange(last) - start)
        guard start < last.location,
              text.range(of: term, options: options, range: window).location < last.location
        else { return Range(last, in: line) }

        var cursor = 0
        var result: NSRange?
        while cursor < range.length {
            let match = text.range(of: term, options: options,
                                   range: NSRange(location: cursor, length: range.length - cursor))
            guard match.location != NSNotFound, match.length > 0 else { break }
            result = match
            cursor = NSMaxRange(match)
        }
        return result.flatMap { Range($0, in: line) }
    }

    private func isWholeWord (searchIndex: Int, line: String, term: String) -> Bool {
        let beforeIndex = searchIndex - 1
        let afterIndex = searchIndex + term.count

        let beforeIsBoundary: Bool
        if beforeIndex < 0 {
            beforeIsBoundary = true
        } else {
            beforeIsBoundary = nonWordCharacters.contains(character(at: beforeIndex, in: line) ?? " ")
        }

        let afterIsBoundary: Bool
        if afterIndex >= line.count {
            afterIsBoundary = true
        } else {
            afterIsBoundary = nonWordCharacters.contains(character(at: afterIndex, in: line) ?? " ")
        }

        return beforeIsBoundary && afterIsBoundary
    }

    private func character (at offset: Int, in line: String) -> Character? {
        guard offset >= 0 && offset < line.count else {
            return nil
        }
        let idx = line.index(line.startIndex, offsetBy: offset)
        return line[idx]
    }

    private func findInLine (term: String, searchPosition: inout SearchPosition, searchOptions: SearchOptions? = nil, isReverseSearch: Bool = false) -> SearchResult? {
        var row = searchPosition.startRow
        var col = searchPosition.startCol
        let buffer = terminal.displayBuffer
        guard row >= 0 && row < buffer.lines.count else { return nil }

        if isReverseSearch && row > 0 && buffer.lines[row].isWrapped {
            searchPosition.startCol += terminal.cols
            return nil
        }
        while row > 0 && buffer.lines[row].isWrapped {
            row -= 1
            col += terminal.cols
        }

        var cache = lineCache.getLineFromCache(row: row)
        if cache == nil {
            let translated = lineCache.translateBufferLineToStringWithWrap(lineIndex: row, trimRight: true)
            lineCache.setLineInCache(row: row, entry: translated)
            cache = translated
        }

        guard let cacheEntry = cache else {
            return nil
        }

        let stringLine = cacheEntry.lineAsString
        let offsets = cacheEntry.lineOffsets
        let offset = bufferColsToStringOffset(startRow: row, cols: col)
        let options = searchOptions ?? SearchOptions()

        var resultIndex: Int?
        var matchTerm = term

        if options.regex {
            let regexOptions: NSRegularExpression.Options = options.caseSensitive ? [] : [.caseInsensitive]
            guard let regex = try? NSRegularExpression(pattern: term, options: regexOptions) else {
                return nil
            }
            let clampedOffset = min(offset, stringLine.count)
            let offsetIndex = stringLine.index(stringLine.startIndex, offsetBy: clampedOffset)

            if isReverseSearch {
                let searchRange = NSRange(stringLine.startIndex..<offsetIndex, in: stringLine)
                let matches = regex.matches(in: stringLine, options: [], range: searchRange)
                if let match = matches.last, match.range.length > 0, let matchRange = Range(match.range, in: stringLine) {
                    resultIndex = stringLine.distance(from: stringLine.startIndex, to: matchRange.lowerBound)
                    matchTerm = String(stringLine[matchRange])
                }
            } else {
                let searchRange = NSRange(offsetIndex..<stringLine.endIndex, in: stringLine)
                if let match = regex.firstMatch(in: stringLine, options: [], range: searchRange), match.range.length > 0,
                   let matchRange = Range(match.range, in: stringLine) {
                    resultIndex = stringLine.distance(from: stringLine.startIndex, to: matchRange.lowerBound)
                    matchTerm = String(stringLine[matchRange])
                }
            }
        } else {
            let searchOptions: String.CompareOptions = options.caseSensitive ? [] : [.caseInsensitive]
            let clampedOffset = min(offset, stringLine.count)
            let offsetIndex = stringLine.index(stringLine.startIndex, offsetBy: clampedOffset)

            let foundRange = isReverseSearch
                ? lastLiteralMatch(term, in: stringLine, before: offsetIndex, options: searchOptions)
                : stringLine.range(of: term, options: searchOptions, range: offsetIndex..<stringLine.endIndex)
            if let foundRange {
                resultIndex = stringLine.distance(from: stringLine.startIndex, to: foundRange.lowerBound)
                matchTerm = String(stringLine[foundRange])
            }
        }

        guard let foundIndex = resultIndex else {
            return nil
        }

        if options.wholeWord && !isWholeWord(searchIndex: foundIndex, line: stringLine, term: matchTerm) {
            return nil
        }

        var startRowOffset = 0
        while startRowOffset < offsets.count - 1 && foundIndex >= offsets[startRowOffset + 1] {
            startRowOffset += 1
        }

        var endRowOffset = startRowOffset
        while endRowOffset < offsets.count - 1 && (foundIndex + matchTerm.count) >= offsets[endRowOffset + 1] {
            endRowOffset += 1
        }

        let startColOffset = foundIndex - offsets[startRowOffset]
        let endColOffset = foundIndex + matchTerm.count - offsets[endRowOffset]
        let startColIndex = stringLengthToBufferSize(row: row + startRowOffset, offset: startColOffset)
        let endColIndex = stringLengthToBufferSize(row: row + endRowOffset, offset: endColOffset)
        let size = endColIndex - startColIndex + terminal.cols * (endRowOffset - startRowOffset)

        return SearchResult(term: matchTerm, col: startColIndex, row: row + startRowOffset, size: size)
    }

    private func stringLengthToBufferSize (row: Int, offset: Int) -> Int {
        let buffer = terminal.displayBuffer
        guard row >= 0 && row < buffer.lines.count else {
            return 0
        }
        if offset == 0 {
            return 0
        }

        let line = buffer.lines[row]
        var adjustedOffset = offset
        var i = 0
        while i < adjustedOffset && i < line.count {
            let cell = line[i]
            if cell.width == 2 {
                let nextIndex = i + 1
                if nextIndex < line.count {
                    let nextCell = line[nextIndex]
                    if nextCell.width == 0 {
                        adjustedOffset += 1
                    }
                }
            }
            i += 1
        }

        return adjustedOffset
    }

    private func bufferColsToStringOffset (startRow: Int, cols: Int) -> Int {
        let buffer = terminal.displayBuffer
        var lineIndex = startRow
        var offset = 0
        var remainingCols = cols

        while remainingCols > 0 && lineIndex < buffer.lines.count {
            let line = buffer.lines[lineIndex]
            let limit = min(remainingCols, terminal.cols)
            if limit > 0 {
                for i in 0..<limit {
                    let cell = line[i]
                    if cell.width > 0 {
                        offset += 1
                    }
                }
            }
            lineIndex += 1
            if lineIndex >= buffer.lines.count {
                break
            }
            let nextLine = buffer.lines[lineIndex]
            if !nextLine.isWrapped {
                break
            }
            remainingCols -= terminal.cols
        }

        return offset
    }
}

private struct SearchPosition {
    var startCol: Int
    var startRow: Int
}
