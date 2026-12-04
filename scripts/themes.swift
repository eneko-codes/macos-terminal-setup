// Writes the Phosphor Terminal profiles from the palettes below, and prints
// each palette's contrast against its background.
//
//   swift scripts/themes.swift
//
// Every profile takes its window size, cursor and other settings from
// Terminal/Phosphor-Neon-Dark.terminal, and JetBrains Mono Nerd Font Light
// at 13 points, so the palettes are the only difference between them.
//
// The programs ask for roles by ANSI slot, so each palette fills the slots in
// the same order of importance:
//   bright blue (12)    main accent: the banner's title, the prompt
//   bright cyan (14)    primary accent: titles
//   magenta (5)         secondary accent: labels, headers
//   white (7)           text: values, table cells
//   red (1)             a prompt caret after a failed command
//   bright magenta (13), cyan (6)   the shades between the accents, for the
//                       banner's mark, which runs 12, 13, 14, 6, 5 from its
//                       leaf to its base
// The remaining slots are only for other programs and keep their usual
// meaning: red stays a red and green a green, so a diff still reads.
import AppKit

typealias RGB = (red: Int, green: Int, blue: Int)

struct Theme {
    var name: String
    /// Background, text, bold text, cursor, selection.
    var background: RGB
    var text: RGB
    var bold: RGB
    var cursor: RGB
    var selection: RGB
    /// Black, red, green, yellow, blue, magenta, cyan, white, then the
    /// eight bright ones in the same order.
    var ansi: [RGB]
}

let slotNames = ["Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White"]

// Every theme is monochrome, like the phosphor of a single-colour CRT: one
// hue, with the order of importance carried by lightness and weight together.
// Each accent is the most saturated colour of the hue at its lightness
// (CIELAB L*), in equal steps of 8 L*, from the darkest to the lightest:
//   main accent   L* 72  bold    the banner's title, the prompt
//   primary       L* 80  bold    titles
//   secondary     L* 88  bold    labels, table headers
//   text          L* 98  Light   near white, a trace of the hue
// The mark's in-between shades sit halfway, at L* 76 and 84, so it runs from
// the main accent to the secondary in five even steps of 4. Purple is the
// darkest hue, so at these lightnesses its accents are lavenders, paler than
// amber's and green's: sRGB holds no saturated light purple. Its hue is kept
// at violet's, since a light purple leaning past about 315° reads as pink.
// Terminal draws two weights, the profile's font and its bold, so the
// accents share bold and text alone is in the lighter face. The background
// is a dark grey with at most a faint cast of the hue, like the unlit glass
// of a tube: light enough not to read as a hole, and low enough in
// saturation that it does not dull accents of the same hue. It is opaque:
// translucency lets the desktop grey it.
let themes = [
    // Neon purple, at the CIELAB hue of pure violet (128, 0, 255), 311.7°.
    Theme(
        name: "Phosphor-Neon-Dark", background: (30, 26, 42), text: (250, 246, 255), bold: (255, 255, 255),
        cursor: (222, 182, 254), selection: (60, 40, 92),
        ansi: [
            (26, 22, 40), (255, 50, 95), (57, 255, 140), (255, 230, 0), (170, 120, 255), (236, 210, 254), (230, 196, 254),
            (250, 246, 255),
            (130, 120, 170), (255, 110, 140), (120, 255, 180), (255, 245, 120), (208, 152, 254), (216, 168, 254),
            (222, 182, 254), (255, 255, 255),
        ]),
    // An amber CRT, hue 72° in CIELAB.
    Theme(
        name: "Phosphor-Amber-Dark", background: (30, 27, 24), text: (255, 250, 240), bold: (255, 255, 255),
        cursor: (255, 183, 84), selection: (90, 55, 10),
        ansi: [
            (40, 24, 12), (255, 90, 60), (200, 240, 60), (255, 215, 40), (255, 150, 50), (255, 213, 165), (255, 198, 129),
            (255, 250, 240),
            (150, 110, 75), (255, 110, 80), (225, 250, 120), (255, 230, 110), (252, 156, 0), (255, 168, 0),
            (255, 183, 84), (255, 255, 255),
        ]),
    // A green CRT, hue 139° in CIELAB. Red stays a coral so errors still
    // stand out.
    Theme(
        name: "Phosphor-Green-Dark", background: (22, 28, 25), text: (242, 255, 244), bold: (255, 255, 255),
        cursor: (0, 231, 24), selection: (20, 70, 35),
        ansi: [
            (16, 40, 24), (255, 100, 90), (60, 255, 100), (220, 255, 60), (0, 200, 140), (0, 255, 27), (0, 243, 24),
            (242, 255, 244),
            (90, 140, 105), (255, 130, 110), (130, 255, 150), (235, 255, 140), (0, 207, 21), (0, 219, 21),
            (0, 231, 24), (255, 255, 255),
        ]),
]

guard let font = NSFont(name: "JetBrainsMonoNF-Light", size: 13) else {
    fatalError("JetBrains Mono Nerd Font is not installed; see the README.")
}
let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../Terminal").standardizedFileURL
let base = NSDictionary(contentsOf: folder.appendingPathComponent("Phosphor-Neon-Dark.terminal")) as! [String: Any]

func colour(_ rgb: RGB, alpha: Double = 1) -> Data {
    let colour = NSColor(srgbRed: Double(rgb.red) / 255, green: Double(rgb.green) / 255, blue: Double(rgb.blue) / 255, alpha: alpha)
    return try! NSKeyedArchiver.archivedData(withRootObject: colour, requiringSecureCoding: true)
}

/// WCAG 2 relative luminance and contrast ratio.
func luminance(_ rgb: RGB) -> Double {
    func linear(_ value: Int) -> Double {
        let channel = Double(value) / 255
        return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(rgb.red) + 0.7152 * linear(rgb.green) + 0.0722 * linear(rgb.blue)
}

func contrast(_ a: RGB, _ b: RGB) -> Double {
    let (x, y) = (luminance(a), luminance(b))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

for theme in themes {
    precondition(theme.ansi.count == 16)
    var profile = base
    profile["name"] = theme.name
    // The accents are bold in normal slots (35, 36), so bold must not turn a
    // colour into its bright twin: every role gets exactly the slot it asks for.
    profile["UseBrightBold"] = false
    // Opaque: the desktop showing through greys the background.
    profile["BackgroundColor"] = colour(theme.background)
    // Light for text, so it sits below the bold accents; Terminal takes the
    // bold from the family's Bold face.
    profile["Font"] = try! NSKeyedArchiver.archivedData(withRootObject: font, requiringSecureCoding: true)
    profile["TextColor"] = colour(theme.text)
    profile["TextBoldColor"] = colour(theme.bold)
    profile["CursorColor"] = colour(theme.cursor)
    profile["SelectionColor"] = colour(theme.selection)
    for (index, rgb) in theme.ansi.enumerated() {
        profile["ANSI\(index >= 8 ? "Bright" : "")\(slotNames[index % 8])Color"] = colour(rgb)
    }
    let file = folder.appendingPathComponent("\(theme.name).terminal")
    let data = try! PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    try! data.write(to: file)

    print("\(theme.name)  (contrast against the background; 4.5:1 is the minimum for text)")
    for (role, rgb) in [
        ("main accent", theme.ansi[12]), ("primary", theme.ansi[14]), ("secondary", theme.ansi[5]), ("text", theme.ansi[7]),
        ("mark L* 76", theme.ansi[13]), ("mark L* 84", theme.ansi[6]),
        ("red", theme.ansi[1]),
    ] {
        print("  " + role.padding(toLength: 12, withPad: " ", startingAt: 0) + String(format: "%5.1f:1", contrast(rgb, theme.background)))
    }
}
