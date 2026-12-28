import AppKit
import SwiftUI

/// Every setting, on a note of its own in the current theme: theme, handwriting,
/// Glass's glass, tint and text, the theme's animations, Keep Notes on Top, Open at Login.
/// Changes apply right away, this window included (switching theme restyles it on the spot).
struct SettingsWindow: View {
    /// Settings always lie on the same napkin.
    private static let seed: UInt64 = 0x5E77_1265_C0FF_EE01

    @Environment(\.colorScheme) private var systemColorScheme
    @State private var chrome = WindowChrome()
    @State private var opensAtLogin = LoginItem.isEnabled
    private var themes = ThemeStore.shared
    private var settings = AppSettings.shared
    private var glass = GlassOptions.shared

    var body: some View {
        let theme = themes.current
        VStack(spacing: 0) {
            TopBar(chrome: chrome, canZoom: false) { EmptyView() }
            content
                .frame(width: 400, alignment: .leading)
                .fixedSize()
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .padding(.bottom, 28)
        }
            .background {
                theme.surface().environment(\.noteSeed, Self.seed)
            }
            .environment(\.colorScheme, theme.colorScheme ?? systemColorScheme)
            .background(WindowAccessor(onAttach: attach))
            .onChange(of: theme.id) { chrome.applyTheme(theme) }
            .onChange(of: settings.keepNotesOnTop) { chrome.window?.level = settings.noteWindowLevel }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                opensAtLogin = LoginItem.isEnabled
            }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Settings")
                .font(handwriting(size: 26, bold: true))

            row("Theme") {
                Chips(options: ThemeStore.all.map { ($0.id, $0.name, nil) },
                      selection: themes.current.id, font: handwriting(size: 16)) { themes.select($0) }
            }

            if themes.isStickyNote {
                row("Paper Color") {
                    HStack(spacing: 12) {
                        ForEach(StickyNoteColor.allCases, id: \.self) { color in
                            let selected = themes.stickyNoteColor == color
                            Button { themes.stickyNoteColor = color } label: {
                                Circle().fill(color.paper)
                                    .overlay(Circle().strokeBorder(.black.opacity(0.25)))
                                    .overlay {
                                        if selected { Image(systemName: "checkmark").bold() }
                                    }
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(color.rawValue.capitalized)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .help(color.rawValue.capitalized)
                        }
                    }
                }
            }

            if !themes.current.fontOptions.isEmpty {
                row("Handwriting") {
                    // Each choice written in its own hand.
                    Chips(options: themes.current.fontOptions.map { ($0.id, $0.name, Self.font($0, size: 16)) },
                          selection: themes.font?.id ?? "", font: handwriting(size: 16)) { themes.selectFont($0) }
                }
            }

            if themes.current.id == GlassTheme.id {
                glassRows
            }

            row("Make New Note Corner") {
                // Off, or the screen corner where a napkin peeks out for a new note.
                Picker("Make New Note Corner", selection: Binding(get: { settings.newNoteCorner },
                                                                  set: { settings.newNoteCorner = $0 })) {
                    ForEach(NoteCorner.allCases) { corner in
                        Text(corner.name).tag(corner)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            VStack(alignment: .leading, spacing: 10) {
                if let name = themes.current.animationSettingName {
                    toggle(name, isOn: Binding(get: { themes.animationsEnabled },
                                               set: { themes.animationsEnabled = $0 }))
                    if themes.animationsEnabled, themes.current.hasSounds {
                        toggle("Sounds", isOn: Binding(get: { themes.soundsEnabled },
                                                       set: { themes.soundsEnabled = $0 }))
                    }
                }
                toggle("Keep Notes on Top", isOn: Binding(get: { settings.keepNotesOnTop },
                                                          set: { settings.keepNotesOnTop = $0 }))
                toggle("Open at Login", isOn: Binding(get: { opensAtLogin }, set: {
                    LoginItem.setEnabled($0)
                    opensAtLogin = LoginItem.isEnabled
                }))
            }
            .padding(.top, 4)
        }
        .tint(themes.current.toolbar.tint)
    }

    /// Glass's own options (`GlassOptions`).
    @ViewBuilder private var glassRows: some View {
        row("Glass") {
            Chips(options: GlassOptions.Glass.allCases.map { ($0.id, $0.name, nil) },
                  selection: glass.glass.id, font: handwriting(size: 16)) {
                glass.glass = GlassOptions.Glass(rawValue: $0) ?? .clear
            }
        }
        row("Tint") {
            TintSwatches(selection: glass.tint) { glass.tint = $0 }
        }
        if glass.tint != .none {
            row("Tint Strength") {
                Chips(options: GlassOptions.Strength.allCases.map { ($0.id, $0.name, nil) },
                      selection: glass.strength.id, font: handwriting(size: 16)) {
                    glass.strength = GlassOptions.Strength(rawValue: $0) ?? .medium
                }
            }
        }
        row("Text") {
            Chips(options: GlassOptions.Text.allCases.map { ($0.id, $0.name, nil) },
                  selection: glass.text.id, font: handwriting(size: 16)) {
                glass.text = GlassOptions.Text(rawValue: $0) ?? .auto
            }
        }
    }

    private func row(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(handwriting(size: 15))
                .foregroundStyle(.secondary)
            control()
        }
    }

    private func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title).font(handwriting(size: 17))
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    /// The theme's handwriting (its picked font option), or the system font.
    private func handwriting(size: CGFloat, bold: Bool = false) -> Font {
        guard let option = themes.font else { return .system(size: size, weight: bold ? .semibold : .regular) }
        return Self.font(option, size: size, bold: bold)
    }

    private static func font(_ option: FontOption, size: CGFloat, bold: Bool = false) -> Font {
        let base = option.fonts.make(bold, false)
        return Font(NSFont(descriptor: base.fontDescriptor, size: size) ?? base)
    }

    private func attach(_ window: NSWindow) {
        guard chrome.window !== window else { return }
        chrome.attach(window)
        chrome.applyTheme(themes.current)
        window.level = settings.noteWindowLevel
    }
}

/// A row of choices; the picked one has a soft highlight behind it.
private struct Chips: View {
    /// id, label, and an optional font for that label alone.
    let options: [(String, String, Font?)]
    let selection: String
    let font: Font
    let choose: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.0) { id, label, ownFont in
                Button { choose(id) } label: {
                    Text(label)
                        .font(ownFont ?? font)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background {
                            Capsule().fill(Color.primary.opacity(id == selection ? 0.1 : 0))
                        }
                        .overlay {
                            Capsule().strokeBorder(Color.primary.opacity(id == selection ? 0.35 : 0.15), lineWidth: 1)
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(id == selection ? .isSelected : [])
            }
        }
    }
}

/// Glass tints as round swatches; "None" is an empty circle with a slash.
private struct TintSwatches: View {
    let selection: GlassOptions.Tint
    let choose: (GlassOptions.Tint) -> Void

    var body: some View {
        HStack(spacing: 10) {
            ForEach(GlassOptions.Tint.allCases) { tint in
                Button { choose(tint) } label: {
                    swatch(tint)
                        .frame(width: 22, height: 22)
                        .padding(3)
                        .overlay {
                            Circle().strokeBorder(Color.primary.opacity(tint == selection ? 0.6 : 0), lineWidth: 1.5)
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(tint.name)
                .accessibilityLabel(tint.name)
                .accessibilityAddTraits(tint == selection ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private func swatch(_ tint: GlassOptions.Tint) -> some View {
        if let color = tint.color {
            Circle()
                .fill(Color(nsColor: color))
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1) }
        } else {
            Circle()
                .strokeBorder(Color.primary.opacity(0.35), lineWidth: 1)
                .overlay {
                    Rectangle()
                        .fill(Color.primary.opacity(0.35))
                        .frame(width: 1, height: 22)
                        .rotationEffect(.degrees(45))
                }
                .clipShape(Circle())
        }
    }
}
