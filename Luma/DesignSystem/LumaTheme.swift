import SwiftUI
import UIKit

/// Design tokens matching the Luma Doop specification in both Light and Dark appearances.
enum LumaColor {
    static let ground = Color(light: 0xF2F2F7, dark: 0x000000)
    static let surface = Color(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let surface2 = Color(light: 0xEEEEF2, dark: 0x2C2C2E)
    static let line = Color(light: 0xE5E5EA, dark: 0x2E2E31)

    static let ink = Color(light: 0x000000, dark: 0xFFFFFF)
    static let ink2 = Color(light: 0x8A8A8E, dark: 0x98989F)
    static let ink3 = Color(light: 0xC4C4C7, dark: 0x5A5A5F)

    static let income = Color(light: 0x1A9E4B, dark: 0x30D158)
    static let incomeSoft = Color(
        light: UIColor(hex: 0xE2F6E8),
        dark: UIColor(red: 48 / 255, green: 209 / 255, blue: 88 / 255, alpha: 0.16)
    )

    static let spend = Color(light: 0xE5352B, dark: 0xFF453A)
    static let spendSoft = Color(
        light: UIColor(hex: 0xFDE7E7),
        dark: UIColor(red: 255 / 255, green: 69 / 255, blue: 58 / 255, alpha: 0.16)
    )

    static let accentBlue = Color(light: 0x007AFF, dark: 0x0A84FF)

    // AI glow stops (identical across light and dark)
    static let glowMint = Color(hex: 0x5BE3A8)
    static let glowSky = Color(hex: 0x7DB4FF)
    static let glowBlush = Color(hex: 0xFF92B4)
    static let glowSun = Color(hex: 0xFFC86B)

    // Hairline and soft float shadow
    static let hairline = Color(
        light: UIColor(white: 0, alpha: 0.06),
        dark: UIColor(white: 1, alpha: 0.09)
    )
    static let floatShadow = Color(
        light: UIColor(white: 0, alpha: 0.08),
        dark: UIColor(white: 0, alpha: 0.55)
    )

    static var glowGradientColors: [Color] {
        [glowMint, glowSky, glowBlush, glowSun, glowMint]
    }
}

enum LumaRadius {
    static let sm: CGFloat = 10
    static let md: CGFloat = 14
    static let lg: CGFloat = 22
    static let xl: CGFloat = 30
}

enum LumaSpacing {
    static let s1: CGFloat = 4
    static let s2: CGFloat = 8
    static let s3: CGFloat = 12
    static let s4: CGFloat = 16
    static let s5: CGFloat = 20
    static let s6: CGFloat = 24
    static let s8: CGFloat = 32
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }

    init(light: UInt32, dark: UInt32) {
        self.init(
            light: UIColor(hex: light),
            dark: UIColor(hex: dark)
        )
    }

    init(light: UIColor, dark: UIColor) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}
