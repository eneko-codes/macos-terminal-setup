/// What a category hands to the renderer: facts, never a verdict. A category
/// does not print, so the same report can be shown in colour or piped as text.
struct Report: Sendable {
    var area: String
    var sections: [Section]
}

/// One titled block, in one of the two layouts: facts about one thing, or a
/// table of similar things.
struct Section: Sendable {
    var title: String
    var rows: [Row] = []
    var table: Table?

    init(title: String, rows: [Row]) {
        self.title = title
        self.rows = rows
    }

    init(title: String, table: Table) {
        self.title = title
        self.table = table
    }
}

/// One fact: a label and its value, on one line.
struct Row: Sendable {
    var label: String
    var value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

/// Similar records, one a line, under a header: repositories, applications,
/// sockets. Each line reads on its own, so it can be found with grep.
struct Table: Sendable {
    var columns: [String]
    var rows: [[String]]
    /// What the table says when it has no rows.
    var empty = "none"

    init(_ columns: [String], _ rows: [[String]], empty: String = "none") {
        self.columns = columns
        self.rows = rows
        self.empty = empty
    }
}
