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
/// the report. Tables fit the window: the last column gives up characters
/// first, then the widest, each cut ending in an ellipsis.
enum Renderer {
    private static let indent = "   "
    private static let gap = "   "
    /// The narrowest a column is cut to.
    private static let narrowest = 6

    /// `width` is the window's; 0 is no limit, for output that is not a
    /// terminal, which gets every character so it can be searched.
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
        // At least one character: a window narrower than the labels still
        // cuts, since 0 would mean no limit.
        let room = width > 0 ? max(1, width - indent.count - labelWidth - gap.count) : 0
        return rows.map { row in
            let label = row.label.padding(toLength: labelWidth, withPad: " ", startingAt: 0)
            return indent + palette.secondary + label + palette.reset + gap + palette.value + row.value.clipped(to: room) + palette.reset
        }
    }

    private static func render(_ table: Table, width: Int, palette: Palette) -> [String] {
        guard !table.rows.isEmpty else { return [indent + palette.value + table.empty + palette.reset] }
        let header = table.columns.map { $0.uppercased() }
        let widths = fit(columnWidths(header: header, rows: table.rows), into: width > 0 ? width - indent.count : 0, headers: header.map(\.count))
        func cells(_ values: [String]) -> [String] {
            values.enumerated().map { index, value in
                let cell = value.clipped(to: widths[index])
                // The last column is not padded: no spaces trail the line.
                return index == values.count - 1 ? cell : cell.padding(toLength: widths[index], withPad: " ", startingAt: 0)
            }
        }
        let head = indent + palette.secondary + cells(header).joined(separator: gap) + palette.reset
        return [head] + table.rows.map { indent + palette.value + cells($0).joined(separator: gap) + palette.reset }
    }

    static func columnWidths(header: [String], rows: [[String]]) -> [Int] {
        header.indices.map { column in ([header[column]] + rows.map { column < $0.count ? $0[column] : "" }).map(\.count).max() ?? 0 }
    }

    /// Narrows the table until it fits `room`; 0 is no limit. The last
    /// column gives way first, since every table ends with its free text
    /// (a path, a name); then the widest, one character at a time. No column
    /// goes below `narrowest` or its header.
    static func fit(_ widths: [Int], into room: Int, headers: [Int]? = nil) -> [Int] {
        guard room > 0, !widths.isEmpty else { return widths }
        var widths = widths
        let floors = widths.indices.map { max(narrowest, headers?[$0] ?? 0) }
        let excess = { widths.reduce(0, +) + gap.count * (widths.count - 1) - room }
        let last = widths.count - 1
        if excess() > 0 { widths[last] = max(min(widths[last], floors[last]), widths[last] - excess()) }
        while excess() > 0, let widest = widths.indices.filter({ widths[$0] > floors[$0] }).max(by: { widths[$0] < widths[$1] }) {
            widths[widest] -= 1
        }
        return widths
    }
}
