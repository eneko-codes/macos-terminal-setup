import Foundation
import TerminalKit

/// The one visual language of every category, in two layouts, both read
/// top to bottom and indented by level:
///
///   hardware  Example-Mac · 2027-01-15 09:30  category: primary accent
///
///   Memory                                    section: primary accent
///     Installed     32 GB                     fact: label in the secondary, value in text
///
///   Storage
///     Macintosh HD                            record: its title in the primary,
///       Size        1 TB                        then its facts, one level in
///       Used        600 GB
///
/// Nothing spans the window sideways: a collection is a list of records, one
/// line per value, never a table of columns. Facts share one value column
/// across the report; a record's facts, one within the record list. A long
/// value wraps under its value column; nothing is ever cut.
enum Renderer {
    /// One level of indentation: a section's contents.
    private static let indent = "   "
    /// The next level: a record's facts.
    private static let recordIndent = "     "
    private static let gap = "   "
    /// The narrowest a value is wrapped to, however narrow the window.
    private static let narrowestValue = 10

    /// `width` is the window's; 0 is no limit, for output that is not a
    /// terminal, which keeps every value on one line.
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
                lines += render(section.rows, labelWidth: labelWidth, indent: indent, width: width, palette: palette)
            }
        }
        // No blank line at the end: the prompt that follows starts with one.
        return lines.joined(separator: "\n")
    }

    private static func render(_ rows: [Row], labelWidth: Int, indent: String, width: Int, palette: Palette) -> [String] {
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

    /// Each row a record: its first cell the title, the other cells facts
    /// below it, labelled by their column and one level further in.
    private static func render(_ table: Table, width: Int, palette: Palette) -> [String] {
        guard !table.rows.isEmpty else { return [indent + palette.value + table.empty + palette.reset] }
        let labels = Array(table.columns.dropFirst())
        let labelWidth = labels.map(\.count).max() ?? 0
        let titleRoom = width > 0 ? max(narrowestValue, width - indent.count) : 0
        return table.rows.flatMap { row -> [String] in
            let title = wrapped(row.first ?? "", to: titleRoom).map { indent + palette.primary + $0 + palette.reset }
            let facts = zip(labels, row.dropFirst()).map { Row($0, $1) }
            return title + render(facts, labelWidth: labelWidth, indent: recordIndent, width: width, palette: palette)
        }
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
