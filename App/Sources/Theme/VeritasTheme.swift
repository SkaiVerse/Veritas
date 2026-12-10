import SwiftUI
import UIKit
import DocumentModel

public struct VeritasThemePalette {
    public let id: VeritasThemeID
    public let isDark: Bool
    public let sidebarBackground: Color
    public let sidebarSelectedRow: Color
    public let libraryBackground: Color
    public let cardBackground: Color
    public let cardBorder: Color
    public let primaryText: Color
    public let secondaryText: Color
    public let accentBlue: Color
    public let pillBackground: Color
    public let pillBorder: Color
    public let pillIcon: Color
    public let pillActiveIndicator: Color
    public let defaultInkColor: ColorRGBA
    public let defaultPaperBackground: ColorRGBA
    public let defaultPaperPatternInk: ColorRGBA

    // Notability GLPersonalitySpacing constants (4, 12, 24, 32, 48, 64, 128 pt)
    public static let xxxxSmallSpacing: CGFloat = 4
    public static let xxSmallSpacing: CGFloat = 12
    public static let smallSpacing: CGFloat = 24
    public static let mediumSpacing: CGFloat = 32
    public static let largeSpacing: CGFloat = 48
    public static let xLargeSpacing: CGFloat = 64
    public static let xxLargeSpacing: CGFloat = 128

    public static func palette(for id: VeritasThemeID) -> VeritasThemePalette {
        switch id {
        case .coreDark:
            // Exact hex values sampled from user's Notability 16.15 Core Dark screenshots
            return VeritasThemePalette(
                id: id,
                isDark: true,
                sidebarBackground: Color(hex: "#20232A"),
                sidebarSelectedRow: Color(hex: "#414754"),
                libraryBackground: Color(hex: "#0C0C10"),
                cardBackground: Color(hex: "#16171D"),
                cardBorder: Color.white.opacity(0.10),
                primaryText: Color.white,
                secondaryText: Color(hex: "#8E929B"),
                accentBlue: Color(hex: "#7BA7F7"),
                pillBackground: Color(hex: "#1B1D23").opacity(0.94),
                pillBorder: Color.white.opacity(0.14),
                pillIcon: Color(hex: "#E5E7EC"),
                pillActiveIndicator: Color(hex: "#006FFF"),
                defaultInkColor: .white,
                defaultPaperBackground: ColorRGBA(hex: "#000000"),
                defaultPaperPatternInk: ColorRGBA(r: 0.28, g: 0.30, b: 0.35, a: 0.55)
            )
        case .darkBlue:
            return VeritasThemePalette(
                id: id,
                isDark: true,
                sidebarBackground: Color(hex: "#171D29"),
                sidebarSelectedRow: Color(hex: "#2A364B"),
                libraryBackground: Color(hex: "#0E131D"),
                cardBackground: Color(hex: "#141B29"),
                cardBorder: Color(hex: "#324461").opacity(0.55),
                primaryText: Color(hex: "#F2F5FA"),
                secondaryText: Color(hex: "#8D9BB0"),
                accentBlue: Color(hex: "#5EA0FF"),
                pillBackground: Color(hex: "#1A2232").opacity(0.94),
                pillBorder: Color(hex: "#3C4F70").opacity(0.45),
                pillIcon: Color(hex: "#EDF2FC"),
                pillActiveIndicator: Color(hex: "#4A90E2"),
                defaultInkColor: .white,
                defaultPaperBackground: ColorRGBA(hex: "#0E131D"),
                defaultPaperPatternInk: ColorRGBA(r: 0.30, g: 0.40, b: 0.56, a: 0.45)
            )
        case .jetBlack:
            return VeritasThemePalette(
                id: id,
                isDark: true,
                sidebarBackground: Color(hex: "#101012"),
                sidebarSelectedRow: Color(hex: "#27272B"),
                libraryBackground: Color(hex: "#000000"),
                cardBackground: Color(hex: "#0D0D0F"),
                cardBorder: Color.white.opacity(0.12),
                primaryText: Color.white,
                secondaryText: Color(hex: "#8A8A93"),
                accentBlue: Color(hex: "#6BA4FF"),
                pillBackground: Color(hex: "#141417").opacity(0.95),
                pillBorder: Color.white.opacity(0.16),
                pillIcon: Color.white,
                pillActiveIndicator: Color(hex: "#006FFF"),
                defaultInkColor: .white,
                defaultPaperBackground: ColorRGBA(hex: "#000000"),
                defaultPaperPatternInk: ColorRGBA(r: 0.26, g: 0.26, b: 0.30, a: 0.55)
            )
        case .sepia:
            return VeritasThemePalette(
                id: id,
                isDark: false,
                sidebarBackground: Color(hex: "#EFE7D2"),
                sidebarSelectedRow: Color(hex: "#DFD3B4"),
                libraryBackground: Color(hex: "#F8F1DC"),
                cardBackground: Color(hex: "#FFFDF6"),
                cardBorder: Color(hex: "#D7C9A6"),
                primaryText: Color(hex: "#2D2418"),
                secondaryText: Color(hex: "#7A6D57"),
                accentBlue: Color(hex: "#C56C2C"),
                pillBackground: Color(hex: "#FAF5E6").opacity(0.96),
                pillBorder: Color(hex: "#D5C7A3"),
                pillIcon: Color(hex: "#362B1D"),
                pillActiveIndicator: Color(hex: "#C56C2C"),
                defaultInkColor: ColorRGBA(hex: "#231B12"),
                defaultPaperBackground: ColorRGBA(hex: "#F8F1BF"),
                defaultPaperPatternInk: ColorRGBA(r: 0.65, g: 0.58, b: 0.42, a: 0.45)
            )
        case .editorialPaper:
            return VeritasThemePalette(
                id: id,
                isDark: false,
                sidebarBackground: Color(hex: "#E7E2D7"),
                sidebarSelectedRow: Color(hex: "#D6CEBE"),
                libraryBackground: Color(hex: "#F1EDE4"),
                cardBackground: Color(hex: "#F8F6F1"),
                cardBorder: Color(hex: "#1B2230").opacity(0.14),
                primaryText: Color(hex: "#1B2230"),
                secondaryText: Color(hex: "#5A6070"),
                accentBlue: Color(hex: "#2747B8"),
                pillBackground: Color(hex: "#FAF7F0").opacity(0.96),
                pillBorder: Color(hex: "#1B2230").opacity(0.14),
                pillIcon: Color(hex: "#1B2230"),
                pillActiveIndicator: Color(hex: "#2747B8"),
                defaultInkColor: ColorRGBA(hex: "#1B2230"),
                defaultPaperBackground: ColorRGBA(hex: "#FDF9EC"),
                defaultPaperPatternInk: ColorRGBA(r: 0.45, g: 0.48, b: 0.54, a: 0.45)
            )
        case .editorialNight:
            return VeritasThemePalette(
                id: id,
                isDark: true,
                sidebarBackground: Color(hex: "#121110"),
                sidebarSelectedRow: Color(hex: "#2A2824"),
                libraryBackground: Color(hex: "#181715"),
                cardBackground: Color(hex: "#21201E"),
                cardBorder: Color.white.opacity(0.12),
                primaryText: Color(hex: "#ECEAE4"),
                secondaryText: Color(hex: "#A8A49B"),
                accentBlue: Color(hex: "#8FA8FF"),
                pillBackground: Color(hex: "#24221F").opacity(0.95),
                pillBorder: Color.white.opacity(0.14),
                pillIcon: Color(hex: "#ECEAE4"),
                pillActiveIndicator: Color(hex: "#8FA8FF"),
                defaultInkColor: ColorRGBA(hex: "#ECEAE4"),
                defaultPaperBackground: ColorRGBA(hex: "#2A2B2F"),
                defaultPaperPatternInk: ColorRGBA(r: 1.0, g: 1.0, b: 1.0, a: 0.24)
            )
        case .coreLight:
            return VeritasThemePalette(
                id: id,
                isDark: false,
                sidebarBackground: Color(hex: "#F3F4F6"),
                sidebarSelectedRow: Color(hex: "#DFE3EC"),
                libraryBackground: Color(hex: "#FAFAFC"),
                cardBackground: Color.white,
                cardBorder: Color(hex: "#E4E6EC"),
                primaryText: Color(hex: "#14161A"),
                secondaryText: Color(hex: "#6E737D"),
                accentBlue: Color(hex: "#006FFF"),
                pillBackground: Color.white.opacity(0.94),
                pillBorder: Color.black.opacity(0.10),
                pillIcon: Color(hex: "#1E2229"),
                pillActiveIndicator: Color(hex: "#006FFF"),
                defaultInkColor: .black,
                defaultPaperBackground: ColorRGBA(hex: "#FFFFFF"),
                defaultPaperPatternInk: ColorRGBA(r: 0.72, g: 0.75, b: 0.80, a: 0.65)
            )
        }
    }

    public static let subjectColorsHex: [String] = [
        "#D33157", "#006FFF", "#5FB945", "#F05F50",
        "#F5A623", "#9013FE", "#00B8D9", "#6554C0",
        "#FF5630", "#36B37E"
    ]
}

extension Color {
    public init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        var val: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&val)
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }

    public init(rgba: ColorRGBA) {
        self.init(.sRGB, red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a)
    }
}

extension UIColor {
    public convenience init(rgba: ColorRGBA) {
        self.init(red: CGFloat(rgba.r), green: CGFloat(rgba.g), blue: CGFloat(rgba.b), alpha: CGFloat(rgba.a))
    }

    public convenience init(hex: String, alpha: Double = 1.0) {
        self.init(rgba: ColorRGBA(hex: hex, alpha: alpha))
    }
}
