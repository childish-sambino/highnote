import HighnoteCore
import SwiftUI

extension Color {
    init(_ rgb: RGB) {
        let (red, green, blue) = rgb.channels
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: 1)
    }
}

/// A color that is `light` in the light appearance and `dark` in the dark one, read from the environment's color
/// scheme, so the stage's dark override reaches it.
struct DeskColor: ShapeStyle {
    var light: RGB
    var dark: RGB
    var opacity = 1.0

    func resolve(in environment: EnvironmentValues) -> Color {
        Color(environment.colorScheme == .dark ? dark : light).opacity(opacity)
    }
}

/// The palette as SwiftUI colors. The stage colors never change; the desk colors follow the appearance.
enum Theme {
    static let ink = Color(Palette.ink)
    static let riser = Color(Palette.riser)
    static let paper = Color(Palette.paper)
    static let melody = Color(Palette.melody)
    static let voice = Color(Palette.voice)
    static let mint = Color(Palette.mint)
    static let action = Color(Palette.action)

    /// Ink in dark, Paper in light.
    static let ground = DeskColor(light: Palette.paper, dark: Palette.ink)
    /// Riser in dark, RiserLight in light: the header, list, and status surfaces.
    static let surface = DeskColor(light: Palette.riserLight, dark: Palette.riser)
    /// Paper in dark, Ink in light.
    static let text = DeskColor(light: Palette.ink, dark: Palette.paper)
    static let secondaryText = DeskColor(light: Palette.ink, dark: Palette.paper, opacity: Palette.secondaryOpacity)
    /// The line between surfaces.
    static let divider = DeskColor(light: Palette.ink, dark: Palette.paper, opacity: 0.08)
    /// Good-grade text: Mint on dark, MintDeep on light.
    static let mintText = DeskColor(light: Palette.mintDeep, dark: Palette.mint)
}

/// The type sizes. Rounded is for anything sung or about the singing.
enum TypeScale {
    static let axis = Font.system(size: 11)
    static let status = Font.system(size: 12)
    static let body = Font.system(size: 13)
    static let title = Font.system(size: 15, weight: .semibold)
    static let grade = Font.system(size: 17, weight: .semibold, design: .rounded)
    static let heading = Font.system(size: 22, weight: .semibold, design: .rounded)
    /// The report's sentence about the whole take.
    static let summary = Font.system(size: 13, weight: .semibold, design: .rounded)
}

/// A 4 pt grid.
enum Spacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let s: CGFloat = 12
    static let m: CGFloat = 16
    static let l: CGFloat = 24
    static let xl: CGFloat = 32
}

/// A one-pixel line in the divider color.
struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.divider).frame(height: 1)
    }
}
