import Darwin
import Foundation

/// The output device: whether it is a terminal, how wide, and whether it
/// gets colour.
package struct Terminal: Sendable {
    package var isInteractive: Bool
    package var columns: Int
    package var palette: Palette

    /// What the output gets, by the conventions of no-color.org and clig.dev:
    /// nothing but text when it is not a terminal or the terminal is dumb;
    /// weight without colour when NO_COLOR is set to anything but empty;
    /// colour otherwise.
    package static var current: Terminal {
        let environment = ProcessInfo.processInfo.environment
        let isInteractive = isatty(STDOUT_FILENO) == 1
        var size = winsize()
        let hasSize = ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_col > 0
        return Terminal(
            isInteractive: isInteractive, columns: hasSize ? Int(size.ws_col) : 0,
            palette: palette(isInteractive: isInteractive, environment: environment))
    }

    package static func palette(isInteractive: Bool, environment: [String: String]) -> Palette {
        guard isInteractive, environment["TERM"] != "dumb" else { return .none }
        // An empty NO_COLOR does not count: the standard says set and not empty.
        return (environment["NO_COLOR"] ?? "").isEmpty ? .phosphor : .weight
    }
}

/// The four roles of text, from the most important to the least: the main
/// accent, the primary, the secondary, then text. Terminal draws two weights,
/// the profile's font and its bold, so the three accents are bold and climb
/// in lightness from the main accent, the darkest, to the secondary, the
/// lightest; text, near white, alone is regular. Every escape is empty
/// without colour, so the same code prints plain text.
package struct Palette: Sendable {
    package var reset = ""
    /// The main accent, the darkest, bold: the banner's title and the prompt.
    package var brand = ""
    /// The primary accent, lighter, bold: the category and section titles.
    package var primary = ""
    /// The secondary accent, the lightest, bold: fact labels, table headers,
    /// the banner's labels.
    package var secondary = ""
    /// Text, near white, regular: values and every table cell.
    package var value = ""
    /// The prompt's caret after a failed command, in the main accent's place.
    package var failure = ""

    package static let none = Palette()

    /// The banner's mark, five shades of the theme's hue from its leaf to its
    /// base. Empty without colour: the mark is a picture, with no weight to keep.
    package var mark = [String](repeating: "", count: Code.mark.count)

    /// The SGR parameters of each role: bold (1) for the accents, then the
    /// ANSI slot. Every colour is the terminal profile's, so a Phosphor theme
    /// decides what each role looks like (see scripts/themes.swift). Bright
    /// colours are asked for by number, and the Phosphor profiles turn "Use
    /// bright colors for bold text" off, so a bold normal slot (35, 36) keeps
    /// its own colour.
    package enum Code {
        package static let brand = "1;94"
        package static let primary = "1;96"
        package static let secondary = "1;35"
        package static let value = "37"
        /// Bold red: the profile keeps red a red.
        package static let failure = "1;31"
        /// The main accent, bright magenta, the primary, cyan, the secondary:
        /// each theme fills bright magenta and cyan with the shades halfway
        /// between the accents, so the five are even steps of one hue. Bold
        /// like the accents, so every dot has the same weight.
        package static let mark = [brand, "1;95", primary, "1;36", secondary]
    }

    /// The palette shared by the banner, the prompt and `status`.
    package static let phosphor = Palette(
        reset: "\u{1B}[0m", brand: "\u{1B}[\(Code.brand)m", primary: "\u{1B}[\(Code.primary)m",
        secondary: "\u{1B}[\(Code.secondary)m", value: "\u{1B}[\(Code.value)m", failure: "\u{1B}[\(Code.failure)m",
        mark: Code.mark.map { "\u{1B}[\($0)m" })

    /// Weight without colour, for NO_COLOR, which asks only that colour be
    /// left out: the accents stay bold, text stays regular.
    package static let weight = Palette(
        reset: "\u{1B}[0m", brand: "\u{1B}[1m", primary: "\u{1B}[1m", secondary: "\u{1B}[1m", failure: "\u{1B}[1m")
}

extension String {
    /// The first `width` characters, with an ellipsis when some were cut. A
    /// width of 0 or less is no limit: output that is not a terminal.
    package func clipped(to width: Int) -> String {
        guard width > 0, count > width else { return self }
        return prefix(width - 1) + "…"
    }
}
