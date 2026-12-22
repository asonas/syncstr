import SwiftUI

enum AppearancePreference: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: Self { self }
    var title: String {
        switch self {
        case .system: String(localized: "Match System", comment: "Appearance option.")
        case .light: String(localized: "Light", comment: "Appearance option.")
        case .dark: String(localized: "Dark", comment: "Appearance option.")
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum AppearanceColors {
    static let content = Color("SurfaceContent")
    static let sidebar = Color("SurfaceSidebar")
    static let control = Color("SurfaceControl")
    static let primary = Color("PrimaryText")
    static let secondary = Color("SecondaryText")
    static let separator = Color("SubtleSeparator")
    static let accent = Color("AccentColor")
    static let action = Color("ActionAccent")
}

/// Corner radii for album artwork. Larger covers take larger radii; the
/// iPhone and iPad album detail keeps the 4-point radius, and Mac details use `grid`.
enum ArtworkRadius {
    static let detail: CGFloat = 4
    static let queue: CGFloat = 6
    static let row: CGFloat = 7
    static let grid: CGFloat = 10
    static let shelf: CGFloat = 12
    static let player: CGFloat = 14
}

struct AppAppearance: ViewModifier {
    @AppStorage("appearance") private var preference = AppearancePreference.system

    func body(content: Content) -> some View {
        content
            .preferredColorScheme(preference.colorScheme)
            .foregroundStyle(AppearanceColors.primary)
            .tint(AppearanceColors.accent)
    }
}

struct AppearanceSettings: View {
    @AppStorage("appearance") private var preference = AppearancePreference.system

    var body: some View {
        Picker("Appearance", selection: $preference) {
            ForEach(AppearancePreference.allCases) { appearance in
                Text(appearance.title).tag(appearance)
            }
        }
#if os(iOS)
        .pickerStyle(.navigationLink)
#endif
        .accessibilityIdentifier("appearance-picker")
    }
}
