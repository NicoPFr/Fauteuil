import Foundation
import SwiftUI

enum CinemaSeason: String, CaseIterable {
    case hiver, printemps, paques, ete, musique, automne, halloween, noel, reveillon

    struct Palette {
        let ink: Color
        let cloth: Color
        let ribbon: Color
        let metal: Color

        init(_ ink: UInt32, _ cloth: UInt32, _ ribbon: UInt32, _ metal: UInt32) {
            func color(_ rgb: UInt32) -> Color {
                Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
            }
            self.ink = color(ink)
            self.cloth = color(cloth)
            self.ribbon = color(ribbon)
            self.metal = color(metal)
        }
    }

    var palette: Palette {
        switch self {
        case .hiver:      Palette(0x101929, 0x22374B, 0xCDECFB, 0x9CC8EC)
        case .printemps:  Palette(0x151E1D, 0x273F34, 0xFFD8DF, 0xABE4AB)
        case .paques:     Palette(0x21172B, 0x45323D, 0xFFE0A6, 0xDCAEED)
        case .ete:        Palette(0x0C2428, 0x194248, 0xFFE1B7, 0xFF9A6E)
        case .musique:    Palette(0x1C122A, 0x38223F, 0xF9D5E6, 0xE2B570)
        case .automne:    Palette(0x201610, 0x472B20, 0xFFDEAD, 0xEB9A61)
        case .halloween:  Palette(0x1A1129, 0x362341, 0xFFD1A2, 0xFF9153)
        case .noel:       Palette(0x21101B, 0x472232, 0xFFE2BF, 0xF2B865)
        case .reveillon:  Palette(0x14162E, 0x2A2A4A, 0xFCE7BA, 0xEAC57A)
        }
    }

    static func forDate(_ date: Date = .now, timeZone: TimeZone = .current) -> Self {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return .hiver }

        switch (month, day) {
        case (12, 1...26): return .noel
        case (12, 27...31), (1, 1...3): return .reveillon
        case (10, 24...31), (11, 1...2): return .halloween
        case (6, 20...22): return .musique
        default: break
        }

        if (3...4).contains(month),
           let easter = calendar.date(from: easterSunday(year)),
           let start = calendar.date(byAdding: .day, value: -6, to: easter),
           let end = calendar.date(byAdding: .day, value: 2, to: easter),
           (start..<end).contains(date) { return .paques }

        switch (month, day) {
        case (1...2, _), (3, 1...19): return .hiver
        case (3...5, _), (6, 1...19): return .printemps
        case (6...8, _), (9, 1...21): return .ete
        default: return .automne
        }
    }

    private static func easterSunday(_ year: Int) -> DateComponents {
        // Gregorian computus, calculated each year so Easter moves with the calendar.
        let goldenNumber = year % 19
        let century = year / 100
        let withinCentury = year % 100
        let correction = (century - (century + 8) / 25 + 1) / 3
        let epact = (19 * goldenNumber + century - century / 4 - correction + 15) % 30
        let weekday = (32 + 2 * (century % 4) + 2 * (withinCentury / 4) - epact - withinCentury % 4) % 7
        let offset = (goldenNumber + 11 * epact + 22 * weekday) / 451
        let springDay = epact + weekday - 7 * offset + 114
        return DateComponents(year: year, month: springDay / 31, day: springDay % 31 + 1)
    }
}

private struct CinemaSeasonKey: EnvironmentKey {
    static let defaultValue = CinemaSeason.forDate()
}

private struct SeasonalViewportHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var cinemaSeason: CinemaSeason {
        get { self[CinemaSeasonKey.self] }
        set { self[CinemaSeasonKey.self] = newValue }
    }

    var seasonalViewportHeight: CGFloat? {
        get { self[SeasonalViewportHeightKey.self] }
        set { self[SeasonalViewportHeightKey.self] = newValue }
    }
}
