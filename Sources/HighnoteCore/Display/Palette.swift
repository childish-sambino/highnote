import Foundation

/// An sRGB color as three 0...1 channels, with the contrast arithmetic the palette is checked by.
public struct RGB: Sendable, Equatable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// From a `0xRRGGBB` value.
    public init(hex: UInt32) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
    }

    /// The three channels in order, for a caller that reads them by position.
    public var channels: (Double, Double, Double) { (red, green, blue) }

    /// This color drawn at `opacity` over `ground`.
    public func over(_ ground: RGB, opacity: Double) -> RGB {
        RGB(
            red: ground.red + (red - ground.red) * opacity,
            green: ground.green + (green - ground.green) * opacity,
            blue: ground.blue + (blue - ground.blue) * opacity)
    }

    /// WCAG 2.x relative luminance.
    public var relativeLuminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio, from 1 to 21, whichever color is lighter.
    public static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let (high, low) = (max(a.relativeLuminance, b.relativeLuminance), min(a.relativeLuminance, b.relativeLuminance))
        return (high + 0.05) / (low + 0.05)
    }
}

/// The nine colors of the app, as plain values so the app needs no asset catalog, and the opacities they are drawn at.
/// `Theme` in the UI maps them to SwiftUI.
public enum Palette {
    /// The stage ground, the report plot, and the row glyphs, and the desk ground in dark.
    public static let ink = RGB(hex: 0x1D2433)
    /// Header, list, and status surfaces in dark.
    public static let riser = RGB(hex: 0x283044)
    /// Text on dark, and the desk ground in light.
    public static let paper = RGB(hex: 0xEEF1F6)
    /// Header, list, and status surfaces in light.
    public static let riserLight = RGB(hex: 0xE1E6EF)
    /// The melody's band.
    public static let melody = RGB(hex: 0x5C8FE6)
    /// The singer's line, the head dot when off the note, and the Listening chip. Nothing else.
    public static let voice = RGB(hex: 0xFFB547)
    /// On the note: the head dot, the band's filled stretches, and good-grade text on dark.
    public static let mint = RGB(hex: 0x7FE0C2)
    /// Mint's text color on the light desk.
    public static let mintDeep = RGB(hex: 0x17694F)
    /// Prominent buttons and the window tint.
    public static let action = RGB(hex: 0x386CD6)
    public static let white = RGB(hex: 0xFFFFFF)
    /// Action while a primary button is pressed: Action over black at 15%.
    public static let actionPressed = action.over(RGB(hex: 0x000000), opacity: 0.85)

    /// Secondary text is the primary text color at this opacity, on both appearances.
    public static let secondaryOpacity = 0.7
    /// The band to the left of the playhead.
    public static let pastBandOpacity = 0.7
    public static let playheadOpacity = 0.45
    public static let gridOpacity = 0.06

    /// A foreground drawn on a background, with the contrast ratio it must reach: 4.5 for text, 3 for graphics.
    public struct Pair: Sendable {
        public var name: String
        public var foreground: RGB
        public var background: RGB
        public var minimum: Double

        public var ratio: Double { RGB.contrast(foreground, background) }
    }

    private static let pastBand = melody.over(ink, opacity: pastBandOpacity)

    /// Every foreground and background that meets, with its minimum.
    public static let pairs: [Pair] = [
        Pair(name: "Paper on Ink", foreground: paper, background: ink, minimum: 4.5),
        Pair(name: "Paper on Riser", foreground: paper, background: riser, minimum: 4.5),
        Pair(name: "Paper 70% on Ink", foreground: paper.over(ink, opacity: secondaryOpacity), background: ink, minimum: 4.5),
        Pair(name: "Paper 70% on Riser", foreground: paper.over(riser, opacity: secondaryOpacity), background: riser, minimum: 4.5),
        Pair(name: "Ink on Paper", foreground: ink, background: paper, minimum: 4.5),
        Pair(name: "Ink on RiserLight", foreground: ink, background: riserLight, minimum: 4.5),
        Pair(name: "Ink 70% on Paper", foreground: ink.over(paper, opacity: secondaryOpacity), background: paper, minimum: 4.5),
        Pair(
            name: "Ink 70% on RiserLight", foreground: ink.over(riserLight, opacity: secondaryOpacity),
            background: riserLight, minimum: 4.5),
        Pair(name: "Mint text on Ink", foreground: mint, background: ink, minimum: 4.5),
        Pair(name: "Mint text on Riser", foreground: mint, background: riser, minimum: 4.5),
        Pair(name: "MintDeep text on Paper", foreground: mintDeep, background: paper, minimum: 4.5),
        Pair(name: "MintDeep text on RiserLight", foreground: mintDeep, background: riserLight, minimum: 4.5),
        Pair(name: "White on Action", foreground: white, background: action, minimum: 4.5),
        Pair(name: "White on pressed Action", foreground: white, background: actionPressed, minimum: 4.5),
        Pair(name: "Ink on Voice", foreground: ink, background: voice, minimum: 4.5),
        Pair(name: "Melody on Ink", foreground: melody, background: ink, minimum: 3),
        Pair(name: "Past band over Ink, on Ink", foreground: pastBand, background: ink, minimum: 3),
        Pair(name: "Voice on Ink", foreground: voice, background: ink, minimum: 3),
        Pair(name: "Voice on Riser", foreground: voice, background: riser, minimum: 3),
        Pair(name: "Mint on Ink", foreground: mint, background: ink, minimum: 3),
        Pair(name: "Mint on the past band", foreground: mint, background: pastBand, minimum: 3),
        Pair(name: "Action on Ink", foreground: action, background: ink, minimum: 3),
        Pair(name: "Action on Paper", foreground: action, background: paper, minimum: 3),
        Pair(name: "Playhead over Ink, on Ink", foreground: paper.over(ink, opacity: playheadOpacity), background: ink, minimum: 3),
    ]
}
