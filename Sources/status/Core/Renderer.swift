import Foundation
import TerminalKit

/// The one visual language of every category, in two layouts:
///
///   hardware  Example-Mac · 2027-01-15 09:30  category: primary accent
///
///   Memory                                    section: primary accent
///     Installed     32 GB                     fact: label in the secondary, value in text
///
///   Storage
///     VOLUME        SIZE     USED             table: header in the secondary,
///     Macintosh HD  1 TB     600 GB             every cell in text
///
/// Nothing is nested deeper than that. Facts share one value column across
/// the report. In a terminal nothing is cut: a table too wide for the window
/// narrows its widest columns and wraps their text inside them, and a long
/// fact wraps under its value column. Output that is not a terminal keeps
/// one line per row, so every row can be found with grep.
enum Renderer {
    private static let indent = "   "
    private static let gap = "   "
    /// The gap a table falls back to when even its narrowest columns, with
    /// full gaps, are wider than the window.
    private static let narrowGap = "  "
    /// The narrowest a column is wrapped to.
    private static let narrowest = 6
    /// The narrowest a fact's value is wrapped to, however narrow the window.
    private static let narrowestValue = 10

    /// `width` is the window's; 0 is no limit, for output that is not a
    /// terminal, which gets one line per row so it can be searched.
    static func render(_ report: Report, palette: Palette, width: Int = 0, heading: [String] = []) -> String {
        let after = heading.isEmpty ? "" : "  \(palette.value)\(heading.joined(separator: " · "))\(palette.reset)"
        var lines = ["", " \(palette.primary)\(report.area)\(palette.reset)\(after)"]
        // Facts share one value column across the whole report.
        let labelWidth = report.sections.flatMap(\.rows).map(\.label.count).max() ?? 0
        for section in report.sections where !section.rows.isEmpty || section.table != nil {
            lines.append("")
            lines.append(" \(palette.primary)\(section.title)\(palette.reset)")
            if let table = section.table {
                lines += render(table, width: width, palette: palette)
            } else {
                lines += render(section.rows, labelWidth: labelWidth, width: width, palette: palette)
            }
        }
        // No blank line at the end: the prompt that follows starts with one.
        return lines.joined(separator: "\n")
    }

    private static func render(_ rows: [Row], labelWidth: Int, width: Int, palette: Palette) -> [String] {
        let room = width > 0 ? max(narrowestValue, width - indent.count - labelWidth - gap.count) : 0
        let continuation = String(repeating: " ", count: indent.count + labelWidth + gap.count)
        return rows.flatMap { row -> [String] in
            let label: String = row.label.padding(toLength: labelWidth, withPad: " ", startingAt: 0)
            let parts: [String] = wrapped(row.value, to: room)
            let first: String = indent + palette.secondary + label + palette.reset + gap + palette.value + parts[0] + palette.reset
            let rest: [String] = parts.dropFirst().map { (part: String) -> String in continuation + palette.value + part + palette.reset }
            return [first] + rest
        }
    }

    private static func render(_ table: Table, width: Int, palette: Palette) -> [String] {
        guard !table.rows.isEmpty else { return [indent + palette.value + table.empty + palette.reset] }
        let header = table.columns.map { $0.uppercased() }
        // A header wraps at its spaces, so its longest word is the floor.
        let headerFloors = header.map { $0.split(separator: " ").map(\.count).max() ?? 0 }
        let natural = columnWidths(header: header, rows: table.rows)
        let room = width > 0 ? width - indent.count : 0
        let floors = natural.indices.map { min(natural[$0], max(narrowest, headerFloors[$0])) }
        let gap = room > 0 && floors.reduce(0, +) + Self.gap.count * (floors.count - 1) > room ? narrowGap : Self.gap
        let widths = fit(natural, into: room, headers: headerFloors, gap: gap.count)
        /// One or more lines: each cell wrapped to its column, the row as
        /// tall as its tallest cell, the other cells empty below their text.
        func lines(_ values: [String]) -> [String] {
            let cells = values.enumerated().map { index, value in width > 0 ? wrapped(value, to: widths[index]) : [value] }
            let height = cells.map(\.count).max() ?? 1
            return (0..<height).map { line in
                let parts = cells.enumerated().map { index, cell -> String in
                    let text = line < cell.count ? cell[line] : ""
                    // The last column is not padded; trailing spaces go below.
                    return index == cells.count - 1 ? text : text.padding(toLength: widths[index], withPad: " ", startingAt: 0)
                }
                // No spaces trail a line, even when its last cells are empty.
                var text = parts.joined(separator: gap)
                while text.last == " " { text.removeLast() }
                return text
            }
        }
        let head = lines(header).map { indent + palette.secondary + $0 + palette.reset }
        return head + table.rows.flatMap { lines($0).map { indent + palette.value + $0 + palette.reset } }
    }

    static func columnWidths(header: [String], rows: [[String]]) -> [Int] {
        header.indices.map { column in ([header[column]] + rows.map { column < $0.count ? $0[column] : "" }).map(\.count).max() ?? 0 }
    }

    /// Narrows the table until it fits `room`; 0 is no limit. The widest
    /// column gives way, one character at a time, so long text wraps first
    /// and short columns stay whole. No column goes below `narrowest` or its
    /// header.
    static func fit(_ widths: [Int], into room: Int, headers: [Int]? = nil, gap: Int = Renderer.gap.count) -> [Int] {
        guard room > 0, !widths.isEmpty else { return widths }
        var widths = widths
        let floors = widths.indices.map { min(widths[$0], max(narrowest, headers?[$0] ?? 0)) }
        let excess = { widths.reduce(0, +) + gap * (widths.count - 1) - room }
        while excess() > 0, let widest = widths.indices.filter({ widths[$0] > floors[$0] }).max(by: { widths[$0] < widths[$1] }) {
            widths[widest] -= 1
        }
        return widths
    }

    /// Text in lines of at most `width` characters; 0 is no limit. A line
    /// breaks at its last space, else after its last "/", ",", ".", "-",
    /// ":", "@" or "_", so paths, lists and names break where they read;
    /// a run with none of these breaks at the width.
    static func wrapped(_ text: String, to width: Int) -> [String] {
        guard width > 0, text.count > width else { return [text] }
        let marks: Set<Character> = ["/", ",", ".", "-", ":", "@", "_"]
        var lines: [String] = []
        var rest = Substring(text)
        while rest.count > width {
            let end = rest.index(rest.startIndex, offsetBy: width)
            if rest[end] == " " {
                // The text fills the line exactly and a space follows it.
                lines.append(String(rest[..<end]))
                rest = rest[end...]
            } else if let space = rest[..<end].lastIndex(of: " "), space > rest.startIndex {
                lines.append(String(rest[..<space]))
                rest = rest[space...]
            } else if let mark = rest[..<end].lastIndex(where: marks.contains), mark > rest.startIndex {
                let next = rest.index(after: mark)
                lines.append(String(rest[..<next]))
                rest = rest[next...]
            } else {
                lines.append(String(rest[..<end]))
                rest = rest[end...]
            }
            rest = rest.drop { $0 == " " }
        }
        if !rest.isEmpty { lines.append(String(rest)) }
        return lines.map { line in
            var line = line
            while line.last == " " { line.removeLast() }
            return line
        }
    }
}
