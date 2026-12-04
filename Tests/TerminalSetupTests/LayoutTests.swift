import Foundation
import Testing

@testable import TerminalKit
@testable import banner
@testable import status

/// How reports and the banner lay out, in plain text and in colour.
struct LayoutTests {
    @Test func factsShareOneColumnAndCollectionsAreRecords() {
        let report = Report(
            area: "example",
            sections: [
                Section(title: "First", rows: [Row("Short", "one"), Row("A longer label", "two")]),
                Section(title: "Empty", rows: []),
                Section(title: "Things", table: Table(["Name", "Size"], [["alpha", "1 GB"], ["b", "20 GB"]])),
                Section(title: "Second", rows: [Row("Third", "three")]),
                Section(title: "Nothing", table: Table(["Name"], [], empty: "none here")),
            ])
        let lines = Renderer.render(report, palette: .none, heading: ["Example Mac", "2027-01-15 05:00"])
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines == [
            "", " example  Example Mac · 2027-01-15 05:00",
            "", " First",
            "   Short            one",
            "   A longer label   two",
            "", " Things",
            "   alpha",
            "     Size   1 GB",
            "   b",
            "     Size   20 GB",
            "", " Second",
            "   Third            three",
            "", " Nothing",
            "   none here",
        ])
    }

    @Test(arguments: [
        ("short", 10, ["short"]), ("anything", 0, ["anything"]),
        ("one two three four", 9, ["one two", "three", "four"]),
        ("exactly nine x", 7, ["exactly", "nine x"]),
        ("/Applications/Example App.app/Contents", 15, ["/Applications/", "Example", "App.app/", "Contents"]),
        ("TLS client, code signing, email", 14, ["TLS client,", "code signing,", "email"]),
        ("abcdefghij", 4, ["abcd", "efgh", "ij"]),
    ] as [(String, Int, [String])])
    func textWrapsAtSpacesThenPunctuationThenTheWidth(text: String, width: Int, expected: [String]) {
        #expect(Renderer.wrapped(text, to: width) == expected)
    }

    /// A collection spans down, not across: each item is a title with its
    /// facts one level in, and a long value wraps under its column.
    @Test func recordsSpanDownAndWrapTheirValues() {
        let program = "/Applications/Example App.app/Contents/MacOS/Example App Helper"
        let report = Report(area: "example", sections: [Section(title: "S", table: Table(
            ["Label", "Program", "Folder"], [["example.agent", program, "~/Library/LaunchAgents"], ["other", "/bin/sh", "/Library/LaunchDaemons"]]))])
        let lines = Renderer.render(report, palette: .none, width: 40).split(separator: "\n").map(String.init)
        #expect(lines.allSatisfy { $0.count <= 40 })
        #expect(Array(lines.suffix(8)) == [
            "   example.agent",
            "     Program   /Applications/Example",
            "               App.app/Contents/MacOS/",
            "               Example App Helper",
            "     Folder    ~/Library/LaunchAgents",
            "   other",
            "     Program   /bin/sh",
            "     Folder    /Library/LaunchDaemons",
        ])
        // No width: not a terminal, so every value stays on one line.
        #expect(Renderer.render(report, palette: .none).contains("     Program   \(program)"))
    }

    /// A long fact wraps under its value column, never cut.
    @Test func aLongFactWrapsUnderItsValue() {
        let report = Report(area: "example", sections: [Section(title: "S", rows: [Row("Label", "one two three four five six")])])
        let lines = Renderer.render(report, palette: .none, width: 26).split(separator: "\n").map(String.init)
        #expect(lines.suffix(2) == ["   Label   one two three", "           four five six"])
        // However narrow the window, a value keeps ten characters a line.
        let narrow = Renderer.render(report, palette: .none, width: 5).split(separator: "\n").map(String.init)
        #expect(narrow.contains("   Label   one two"))
    }

    @Test func statusUsesThePrimarySecondaryAndTextRolesOnly() {
        let report = Report(area: "example", sections: [
            Section(title: "S", rows: [Row("a", "b")]), Section(title: "T", table: Table(["Name"], [["x"]])),
        ])
        #expect(!Renderer.render(report, palette: .none).contains("\u{1B}"))
        let coloured = Renderer.render(report, palette: .phosphor)
        // The primary for titles, the secondary for labels and headers, text
        // for data, and resets. The main accent belongs to the banner and
        // the prompt.
        let escapes = Set(coloured.components(separatedBy: "\u{1B}[").dropFirst().map { String($0.prefix { $0 != "m" }) })
        #expect(escapes == ["0", Palette.Code.primary, Palette.Code.secondary, Palette.Code.value])
    }

    /// A record's title is the primary accent, its labels the secondary,
    /// its values text: the same steps as a section and its facts.
    @Test func aRecordIsTitledInThePrimaryWithItsFactsBelow() {
        let report = Report(area: "example", sections: [Section(title: "Things", table: Table(["Name", "Size"], [["alpha", "1 GB"]]))])
        let text = Renderer.render(report, palette: .phosphor)
        #expect(text.contains(Palette.phosphor.primary + "Things"))
        #expect(text.contains("   " + Palette.phosphor.primary + "alpha" + Palette.phosphor.reset))
        #expect(text.contains("     " + Palette.phosphor.secondary + "Size" + Palette.phosphor.reset + "   " + Palette.phosphor.value + "1 GB"))
    }

    /// Weight follows importance: the accents are bold, text is not, and
    /// nothing below an accent is bold.
    @Test func everyAccentIsBoldAndTextIsRegular() {
        for code in [Palette.Code.brand, Palette.Code.primary, Palette.Code.secondary] {
            #expect(code.split(separator: ";").first == "1")
        }
        #expect(!Palette.Code.value.split(separator: ";").contains("1"))
        #expect(Palette.weight.value.isEmpty)
        #expect([Palette.weight.brand, Palette.weight.primary, Palette.weight.secondary].allSatisfy { $0 == "\u{1B}[1m" })
    }

    @Test(arguments: [
        (true, [:], "colour"), (false, [:], "none"), (true, ["TERM": "dumb"], "none"), (true, ["NO_COLOR": "1"], "weight"),
        // The standard: set and not empty. An empty NO_COLOR leaves colour on.
        (true, ["NO_COLOR": ""], "colour"), (false, ["NO_COLOR": "1"], "none"),
    ] as [(Bool, [String: String], String)])
    func colourFollowsTheTerminalAndTheConventions(isInteractive: Bool, environment: [String: String], expected: String) {
        let palette = Terminal.palette(isInteractive: isInteractive, environment: environment)
        let kind = palette.value == Palette.phosphor.value && !palette.value.isEmpty ? "colour" : palette.primary.isEmpty ? "none" : "weight"
        #expect(kind == expected)
    }

    @Test func noColorKeepsTheWeight() {
        let report = Report(area: "example", sections: [Section(title: "Things", table: Table(["Name"], [["alpha"]]))])
        let text = Renderer.render(report, palette: .weight)
        #expect(text.contains("\u{1B}[1mThings"))
        #expect(text.contains("\n   \u{1B}[1malpha"))
        #expect(!text.contains("[3"))
    }

    @Test func bannerUsesTheMainAccentForItsTitleAndOnlyProfileColours() {
        let window = Terminal(isInteractive: true, columns: 120, palette: .phosphor)
        let text = Banner.render(Banner.Facts(title: "user@example", lines: [("OS", "macOS")]), on: window)
        #expect(text.contains("\u{1B}[\(Palette.Code.brand)muser@example"))
        #expect(text.contains("\u{1B}[\(Palette.Code.secondary)mOS"))
        // Every colour is a profile slot, so a theme decides it.
        #expect(!text.contains("38;2;"))
    }

    // MARK: Banner

    private let facts = Banner.Facts(
        title: "user@example", lines: [("OS", "macOS 99.0 (00A000) · Darwin 99.0.0"), ("CPU", String(repeating: "x", count: 200))])

    private func terminal(columns: Int, colour: Bool = false) -> Terminal {
        Terminal(isInteractive: columns > 0, columns: columns, palette: colour ? .phosphor : .none)
    }

    @Test func bannerFitsTheWindowWidth() {
        for columns in [40, 80, 100, 160] {
            let window = terminal(columns: columns)
            let lines = Banner.render(facts, on: window).split(separator: "\n")
            #expect(lines.allSatisfy { $0.count <= columns }, "columns \(columns)")
            #expect(lines.contains { $0.hasSuffix("…") })
        }
    }

    @Test func bannerPrintsEverythingWhenItIsNotInATerminal() {
        let lines = Banner.render(facts, on: terminal(columns: 0))
        #expect(lines.contains(String(repeating: "x", count: 200)))
        #expect(!lines.contains("\u{1B}"))
    }

    @Test(arguments: [(0, 20, true), (160, 20, true), (110, 20, true), (109, 13, true), (90, 13, true), (89, 9, false), (40, 9, false)])
    func bannerPicksTheMarkByWidthAlone(columns: Int, markWidth: Int, isBeside: Bool) {
        let layout = Banner.layout(forColumns: columns)
        #expect(layout.mark.width == markWidth)
        #expect(layout.isBeside == isBeside)
    }

    @Test func aNarrowWindowPutsTheMarkAboveTheText() {
        let lines = Banner.render(facts, on: terminal(columns: 80)).split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count == Banner.smallMark.lines.count + 1 + facts.lines.count)
        for (index, line) in Banner.smallMark.lines.enumerated() { #expect(lines[index].hasPrefix(" " + line)) }
        #expect(lines[Banner.smallMark.lines.count] == " user@example")
        // Below the mark the text has the window's width, less one space.
        #expect(lines.last?.count == 80)
    }

    @Test func aWideWindowCentresTheMarkBesideTheText() {
        let tall = Banner.Facts(title: "t", lines: (1...16).map { ("L\($0)", "v") })
        let lines = Banner.render(tall, on: terminal(columns: 120)).split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count == 17)
        // (17 − 12) / 2 = 2 lines above the mark.
        #expect(lines[2].hasPrefix(" " + Banner.largeMark.lines[0]))
        #expect(lines[2].hasSuffix("   L2   v"))
    }

    @Test func bannerWithFewerLinesThanTheMarkStillDrawsAllOfIt() {
        let short = Banner.Facts(title: "t", lines: [])
        let lines = Banner.render(short, on: terminal(columns: 120)).split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count == Banner.largeMark.lines.count)
    }

    /// One shade a line, in order from the main accent at the leaf to the
    /// secondary at the base, and all five used: the mark is a gradient of
    /// the theme's hue.
    @Test func everyMarkGoesFromTheMainAccentToTheSecondary() {
        for mark in [Banner.largeMark, Banner.mediumMark, Banner.smallMark] {
            #expect(mark.bands.count == mark.lines.count)
            #expect(mark.bands == mark.bands.sorted())
            #expect(Set(mark.bands) == Set(Palette.Code.mark.indices))
        }
    }

    @Test func theMarkRunsFromTheMainAccentToTheSecondary() {
        #expect(Palette.Code.mark.first == Palette.Code.brand)
        #expect(Palette.Code.mark.last == Palette.Code.secondary)
        #expect(Palette.weight.mark.allSatisfy { $0.isEmpty })
    }

    @Test func theMarkUsesOnlyItsShades() {
        let window = Terminal(isInteractive: true, columns: 120, palette: .phosphor)
        let text = Banner.render(Banner.Facts(title: "t", lines: []), on: window)
        let escapes = Set(text.components(separatedBy: "\u{1B}[").dropFirst().map { String($0.prefix { $0 != "m" }) })
        #expect(escapes == Set(["0"] + Palette.Code.mark))
    }

    /// From the documentation range of RFC 7042.
    @Test func macAddressesReadAsTwoDigitHexPairs() {
        #expect(Network.macText([0x00, 0x00, 0x5e, 0x00, 0x53, 0x0a]) == "00:00:5e:00:53:0a")
    }

    @Test func trafficIsTheChangeOverTheInterval() {
        let rate = Network.rate(from: .init(received: 1_000, sent: 500), to: .init(received: 4_000, sent: 800), over: 0.5)
        #expect(rate?.received == 6_000)
        #expect(rate?.sent == 600)
    }

    /// An interface recreated between the readings counts from zero again:
    /// no rate, rather than a wrapped difference or a crash.
    @Test func aCounterThatWentDownGivesNoRate() {
        #expect(Network.rate(from: .init(received: 9_000, sent: 10), to: .init(received: 100, sent: 20), over: 0.3) == nil)
        #expect(Network.rate(from: .init(received: 0, sent: 0), to: .init(received: 1, sent: 1), over: 0) == nil)
    }

    @Test(arguments: [
        (Hardware.Battery(percent: 100, isCharging: false, isCharged: true, onExternalPower: true),
            "100% · charged · on power adapter"),
        (Hardware.Battery(percent: 42, isCharging: true, isCharged: false, onExternalPower: true, minutesRemaining: 75),
            "42% · charging · on power adapter · 1h 15m to full"),
        (Hardware.Battery(percent: 7, isCharging: false, isCharged: false, onExternalPower: false, minutesRemaining: 20),
            "7% · on battery · 20m left"),
    ])
    func batteryReadsAsItsFacts(battery: Hardware.Battery, text: String) {
        #expect(Banner.describe(battery) == text)
    }
}
