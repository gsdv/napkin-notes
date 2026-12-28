import AppKit
import Observation
import SwiftUI

/// Glass's own settings (Settings, shown while Glass is the theme): clear or
/// frosted glass, a tint and how strong it is, and whether the text is dark or light.
/// Saved in user defaults; open notes follow changes right away.
@MainActor
@Observable
final class GlassOptions {
    static let shared = GlassOptions()

    enum Glass: String, CaseIterable, Identifiable {
        /// Mostly see-through, a light blur.
        case clear
        /// More blur, more opaque.
        case frosted

        var id: String { rawValue }
        var name: String { self == .clear ? "Clear" : "Frosted" }
        var style: NSGlassEffectView.Style { self == .clear ? .clear : .regular }
    }

    enum Tint: String, CaseIterable, Identifiable {
        case none, smoke, blue, green, rose, amber

        var id: String { rawValue }
        var name: String { rawValue.capitalized }

        /// The full-strength color; `nil` for no tint.
        var color: NSColor? {
            switch self {
            case .none: nil
            case .smoke: NSColor(white: 0.12, alpha: 1)
            case .blue: .systemBlue
            case .green: .systemGreen
            case .rose: .systemPink
            case .amber: .systemOrange
            }
        }
    }

    enum Strength: String, CaseIterable, Identifiable {
        case light, medium, strong

        var id: String { rawValue }
        var name: String { rawValue.capitalized }
        /// How much of the tint color goes into the glass.
        var amount: CGFloat {
            switch self {
            case .light: 0.15
            case .medium: 0.3
            case .strong: 0.5
            }
        }
    }

    enum Text: String, CaseIterable, Identifiable {
        /// Follows Light/Dark Mode.
        case auto
        case dark
        case light

        var id: String { rawValue }
        var name: String { rawValue.capitalized }
        /// Dark text is the light color scheme, and the other way round.
        var colorScheme: ColorScheme? {
            switch self {
            case .auto: nil
            case .dark: .light
            case .light: .dark
            }
        }
    }

    var glass: Glass { didSet { save(glass.rawValue, "glass") } }
    var tint: Tint { didSet { save(tint.rawValue, "tint") } }
    var strength: Strength { didSet { save(strength.rawValue, "tintStrength") } }
    var text: Text { didSet { save(text.rawValue, "text") } }

    /// The tint as it goes into the glass (color at the chosen strength), or `nil`.
    var tintColor: NSColor? {
        tint.color?.withAlphaComponent(strength.amount)
    }

    private init() {
        glass = Self.load("glass") ?? .clear
        tint = Self.load("tint") ?? .none
        strength = Self.load("tintStrength") ?? .medium
        text = Self.load("text") ?? .auto
    }

    private static func key(_ name: String) -> String { "glass.\(name)" }

    private static func load<Value: RawRepresentable<String>>(_ name: String) -> Value? {
        UserDefaults.standard.string(forKey: key(name)).flatMap(Value.init(rawValue:))
    }

    private func save(_ value: String, _ name: String) {
        UserDefaults.standard.set(value, forKey: Self.key(name))
    }
}
