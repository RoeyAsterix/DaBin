import SwiftUI

/// A small, inert illustration of an appearance. It never mounts a workspace,
/// reads captures, or starts the services used by the real content previews.
struct AppearanceThemeMiniature: View {
    let style: WorkspaceStyle
    let hex: String
    let dark: Bool
    let opacity: Double
    let textSize: DaBinTextSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 200, y: size.height / 112)
            let accent = Color(nsColor: ThemeSettings.resolvedAccentColor(for: hex, dark: dark))
            let ink = Palette.foreground
            let paper = Palette.surface
            let backdrop = style == .orbit || style == .bubble ? Palette.bubbleBackdrop : Palette.background
            let line = Palette.line
            let muted = Palette.muted.opacity(0.5)
            func box(_ rect: CGRect, _ fill: Color, radius: CGFloat = 3, stroke: Color? = nil) {
                let path = RoundedRectangle(cornerRadius: radius).path(in: rect)
                context.fill(path, with: .color(fill))
                if let stroke { context.stroke(path, with: .color(stroke), lineWidth: 0.8) }
            }
            func rule(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, color: Color? = nil) {
                box(CGRect(x: x, y: y, width: width, height: 2.5), color ?? muted, radius: 1.25)
            }
            func label(_ value: String, _ x: CGFloat, _ y: CGFloat, mono: Bool = false, color: Color? = nil) {
                context.draw(Text(value).font(.system(size: textSize.points(7.5), weight: .medium,
                    design: mono ? .monospaced : .default)).foregroundStyle(color ?? ink),
                    at: CGPoint(x: x, y: y), anchor: .topLeading)
            }
            func artwork(_ rect: CGRect) {
                box(rect, accent.opacity(dark ? 0.28 : 0.13), radius: 2)
                var path = Path()
                path.move(to: CGPoint(x: rect.minX + 5, y: rect.maxY - 6))
                path.addCurve(to: CGPoint(x: rect.maxX - 5, y: rect.minY + 7),
                    control1: CGPoint(x: rect.midX - 8, y: rect.minY - 5),
                    control2: CGPoint(x: rect.midX + 8, y: rect.maxY + 5))
                context.stroke(path, with: .color(accent), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            }
            let effectiveOpacity = ThemeSettings.effectiveBoardOpacity(
                preferred: opacity, reduceTransparency: reduceTransparency || contrast == .increased)
            box(CGRect(x: 0, y: 0, width: 200, height: 112), backdrop.opacity(effectiveOpacity))

            switch style {
            case .classic:
                box(CGRect(x: 0, y: 0, width: 200, height: 19), paper, radius: 0)
                label("Projects", 9, 5)
                box(CGRect(x: 0, y: 20, width: 34, height: 92), paper.opacity(0.5), radius: 0)
                for y in [CGFloat(31), 43, 55, 67] { rule(7, y, 20) }
                box(CGRect(x: 42, y: 28, width: 149, height: 73), paper, radius: 3, stroke: line)
                artwork(CGRect(x: 49, y: 35, width: 49, height: 43))
                label("Atlas.svg", 106, 37)
                rule(106, 52, 65); rule(106, 60, 49)
                box(CGRect(x: 49, y: 86, width: 42, height: 7), accent.opacity(0.17), radius: 2)
                rule(106, 86, 53)
            case .orbit:
                box(CGRect(x: 8, y: 6, width: 184, height: 16), paper, radius: 8)
                label("Projects", 17, 10)
                box(CGRect(x: 42, y: 30, width: 143, height: 18), accent.opacity(0.14), radius: 8)
                label("Your prompt", 51, 35, color: ink)
                var bridge = Path()
                bridge.move(to: CGPoint(x: 108, y: 48)); bridge.addLine(to: CGPoint(x: 108, y: 58))
                context.stroke(bridge, with: .color(accent.opacity(0.6)), lineWidth: 2)
                box(CGRect(x: 31, y: 58, width: 154, height: 45), paper, radius: 12, stroke: line)
                artwork(CGRect(x: 39, y: 64, width: 48, height: 31))
                label("Atlas.svg", 95, 67); rule(95, 82, 65); rule(95, 90, 43)
            case .bubble:
                let toolbar = DaBinBubbleShape(role: .command).path(in: CGRect(x: 8, y: 6, width: 184, height: 19))
                context.fill(toolbar, with: .color(paper)); context.stroke(toolbar, with: .color(line), lineWidth: 0.8)
                label("Projects", 22, 12)
                let bubble = DaBinBubbleShape(role: .card).path(in: CGRect(x: 14, y: 35, width: 172, height: 67))
                context.fill(bubble, with: .color(paper)); context.stroke(bubble, with: .color(accent.opacity(0.45)), lineWidth: 1)
                artwork(CGRect(x: 28, y: 47, width: 53, height: 42))
                label("Atlas.svg", 91, 49); rule(91, 65, 68); rule(91, 73, 52)
                box(CGRect(x: 91, y: 84, width: 44, height: 9), accent.opacity(0.17), radius: 4.5)
            case .devin:
                box(CGRect(x: 0, y: 0, width: 200, height: 20), paper, radius: 0)
                context.draw(DaBinLogo.wordmark(dark: dark, accent: accent)
                    .font(.system(size: 8, weight: .bold, design: .rounded)),
                    at: CGPoint(x: 9, y: 5), anchor: .topLeading)
                label("Project / Atlas.svg", 48, 6, mono: true)
                box(CGRect(x: 8, y: 28, width: 184, height: 75), paper, radius: 4, stroke: line)
                box(CGRect(x: 8, y: 28, width: 184, height: 15), accent.opacity(0.1), radius: 3)
                label("Atlas.svg", 15, 32, mono: true)
                artwork(CGRect(x: 15, y: 50, width: 70, height: 45))
                label("Saved file", 94, 51, mono: true)
                rule(94, 65, 77); rule(94, 73, 64)
                box(CGRect(x: 94, y: 86, width: 47, height: 8), accent.opacity(0.15), radius: 2)
            }
        }
        .aspectRatio(200.0 / 112.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .environment(\.daBinWorkspaceStyle, style)
        .environment(\.colorScheme, dark ? .dark : .light)
        .accessibilityHidden(true)
    }
}

@MainActor struct AppearanceSettingsView: View {
    @ObservedObject var theme: ThemeSettings
    @Environment(\.daBinAccent) private var accent
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var namingTheme = false
    @State private var themeName = ""
    @State private var saveMessage: String?
    @State private var saveFailed = false
    @State private var pendingRemoval: SavedThemeSnapshot?
    @FocusState private var nameFocused: Bool

    private var colorName: String {
        if theme.selectedHex == ThemeSettings.devInDefaultHex { return "DAVin green" }
        return ThemePreset.allCases.first { $0.hex == theme.selectedHex }?.name ?? "Custom"
    }

    private var defaultAccentHex: String {
        theme.workspaceStyle == .devin ? ThemeSettings.devInDefaultHex : ThemeSettings.defaultHex
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            appearanceSection("Workspace style", detail: "Each style remembers its own appearance.") {
                themeGallery
                if !theme.savedThemes.isEmpty {
                    Divider()
                    savedThemeGallery
                }
            }.daBinTutorialAnchor(.appearance)
            appearanceSection("Text & color") { customization }
            appearanceSection("Search highlights") { searchHighlights }
            appearanceSection("Transparency") { opacityControl }
            appearanceSection("Save this appearance") { saveTheme }
            appearanceSection("Icon labels") { tooltipPreference }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-appearance-editor")
        .alert("Remove saved theme?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { saved in
            Button("Remove", role: .destructive) {
                do {
                    try theme.removeSavedTheme(id: saved.id)
                    report("Removed \(saved.name).", failed: false)
                } catch { report(error.localizedDescription, failed: true) }
                pendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: { saved in
            Text("Remove “\(saved.name)” from Saved themes? Your current appearance stays applied.")
        }
    }

    private func appearanceSection<Content: View>(_ title: String, detail: String? = nil,
                                                  @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).daBinFont(17, weight: .semibold).accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(detail).daBinFont(12).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content()
        }.modifier(SettingsSectionSurface())
    }

    private var themeGallery: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 10)], spacing: 10) {
            ForEach(theme.availableWorkspaceStyles) { style in
                let snapshot = theme.appearanceSnapshot(for: style)
                themeTile(name: style.title, style: style, hex: snapshot.hex, dark: snapshot.darkModeEnabled,
                          opacity: snapshot.boardOpacity, textSize: snapshot.textSize,
                          showsStyleName: false,
                          selected: theme.activeSavedThemeID == nil && theme.workspaceStyle == style,
                          identifier: "settings-theme-" + style.rawValue) {
                    theme.setWorkspaceStyle(style)
                    saveMessage = nil
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Built-in themes")
        .accessibilityIdentifier("settings-workspace-style")
    }

    private var savedThemeGallery: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Saved themes").daBinFont(15, weight: .semibold).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 10)], spacing: 10) {
                ForEach(theme.savedThemes) { saved in
                    let available = theme.availableWorkspaceStyles.contains(saved.style)
                    VStack(alignment: .trailing, spacing: 3) {
                        themeTile(name: saved.name, style: saved.style, hex: saved.hex, dark: saved.darkModeEnabled,
                                  opacity: saved.boardOpacity, textSize: saved.textSize,
                                  selected: theme.activeSavedThemeID == saved.id, available: available,
                                  identifier: "settings-saved-theme-" + saved.id.uuidString) {
                            do { try theme.selectSavedTheme(id: saved.id); saveMessage = nil }
                            catch { report(error.localizedDescription, failed: true) }
                        }
                        Button { pendingRemoval = saved } label: {
                            Label("Remove…", systemImage: "trash")
                                .daBinFont(12).frame(minHeight: 32).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).foregroundStyle(Palette.muted)
                        .accessibilityLabel("Remove \(saved.name) theme")
                        .accessibilityIdentifier("settings-saved-theme-manage-" + saved.id.uuidString)
                        .buddyHelp("Remove saved theme \(saved.name)")
                    }
                }
            }
        }
    }

    private func themeTile(name: String, style: WorkspaceStyle, hex: String, dark: Bool, opacity: Double,
                           textSize: DaBinTextSize, showsStyleName: Bool = true, selected: Bool, available: Bool = true,
                           identifier: String, action: @escaping () -> Void) -> some View {
        let subtitle = (showsStyleName ? "\(style.title) · " : "") + (dark ? "Dark" : "Light")
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                AppearanceThemeMiniature(style: style, hex: hex, dark: dark, opacity: opacity, textSize: textSize)
                HStack(alignment: .top, spacing: 5) {
                    Text(verbatim: name).daBinFont(14, weight: .semibold).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(accent) }
                }.foregroundStyle(Palette.foreground)
                Text(available ? subtitle : "Unavailable in this build")
                    .daBinFont(11).foregroundStyle(Palette.muted).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? accent.opacity(0.045) : Palette.surface,
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? accent : Palette.line, lineWidth: selected ? 2 : 1) }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain).disabled(!available)
        .accessibilityLabel("Apply \(name) theme")
        .accessibilityValue(selected ? "Active" : available ? "Not active" : "Unavailable in this build")
        .accessibilityHint("\(style.title), \(dark ? "dark" : "light"), \(textSize.rawValue) percent text, \(Int((opacity * 100).rounded())) percent opacity")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
        .buddyHelp(available ? "Use \(name)" : "This theme uses a style unavailable in this build")
    }

    private var customization: some View {
        VStack(alignment: .leading, spacing: 13) {
            SettingsControlRowLayout {
                Text("Color mode").daBinFont(14).accessibilityHidden(true)
                Picker("Color mode", selection: Binding(get: { theme.darkModeEnabled }, set: { theme.setDarkMode($0) })) {
                    Text("Light").tag(false)
                    Text("Dark").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                    .accessibilityLabel("Color mode").accessibilityIdentifier("settings-dark-mode")
            }.frame(minHeight: 32)
            SettingsControlRowLayout {
                Text("Font size").daBinFont(14).accessibilityHidden(true)
                Picker("Font size", selection: Binding(get: { theme.textSize }, set: { theme.setTextSize($0) })) {
                    ForEach(DaBinTextSize.allCases) { size in Text("\(size.rawValue)%").tag(size) }
                }.pickerStyle(.segmented).labelsHidden()
                    .accessibilityLabel("Font size").accessibilityIdentifier("settings-font-size")
            }.frame(minHeight: 28)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Accent color").daBinFont(14)
                    Spacer(minLength: 2)
                    Text(colorName).daBinFont(12).foregroundStyle(Palette.muted)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 32, maximum: 36), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(ThemePreset.allCases) { preset in
                        Button { theme.select(preset) } label: {
                            Circle().fill(preset.swatch).padding(5)
                                .overlay { Circle().strokeBorder(theme.selectedHex == preset.hex ? accent : .clear, lineWidth: 2) }
                                .frame(width: 32, height: 32).contentShape(Rectangle())
                        }.buttonStyle(.plain).buddyHelp(preset.name)
                            .accessibilityLabel("\(preset.name) theme")
                            .accessibilityValue(theme.selectedHex == preset.hex ? "Selected" : "Not selected")
                            .accessibilityIdentifier("settings-accent-" + preset.rawValue)
                    }
                }
                SettingsControlRowLayout {
                    ColorPicker("Custom color", selection: Binding(get: { theme.selection }, set: { theme.setColor($0) }), supportsOpacity: false)
                        .daBinFont(14).controlSize(.small).accessibilityLabel("Custom theme color")
                        .accessibilityIdentifier("settings-custom-color")
                    Button("Reset color") { theme.setHex(defaultAccentHex) }
                        .disabled(theme.selectedHex == defaultAccentHex)
                        .accessibilityIdentifier("settings-reset-color")
                        .accessibilityHint("Restore the default accent for \(theme.workspaceStyle.title)")
                        .buddyHelp("Reset \(theme.workspaceStyle.title) color to \(theme.workspaceStyle == .devin ? "DAVin green" : "Purple")")
                }
            }
        }
    }

    private var searchHighlights: some View {
            VStack(alignment: .leading, spacing: 7) {
                SettingsControlRowLayout {
                    ColorPicker("Search highlight", selection: Binding(get: { theme.searchHighlightColor },
                        set: { theme.setSearchHighlightColor($0) }), supportsOpacity: false)
                        .daBinFont(14).controlSize(.small).accessibilityIdentifier("settings-search-highlight")
                    Button("Reset highlight") { theme.setSearchHighlightHex(ThemeSettings.defaultSearchHighlightHex) }
                        .disabled(theme.searchHighlightHex == ThemeSettings.defaultSearchHighlightHex)
                        .accessibilityIdentifier("settings-reset-search-highlight")
                }
                Text(SearchTextHighlight.attributed("A matching phrase in your search results", terms: ["matching phrase"], hex: theme.searchHighlightHex))
                    .daBinFont(12).accessibilityLabel("Search highlight preview")
                Text("Matching text keeps your chosen color in light and dark mode.")
                    .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
    }

    private var tooltipPreference: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle(isOn: Binding(get: { theme.showTooltips }, set: { theme.setShowTooltips($0) })) {
                Text("Show tooltips").daBinFont(14).frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch).controlSize(.small).frame(minHeight: 28)
                .accessibilityLabel("Show tooltips").accessibilityIdentifier("settings-show-tooltips")
                .accessibilityHint("Shows names when hovering over icons; accessibility labels are always available")
            Text("Tooltip visibility applies to every theme. Accessibility labels always stay available.")
                .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var opacityControl: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Transparency").daBinFont(14)
                Spacer(minLength: 4)
                Text("\(Int((theme.boardOpacity * 100).rounded()))% opacity")
                    .daBinFont(12).monospacedDigit().foregroundStyle(Palette.muted)
            }
            Slider(value: Binding(get: { theme.boardOpacity }, set: { theme.setBoardOpacity($0) }),
                   in: ThemeSettings.minimumBoardOpacity...ThemeSettings.maximumBoardOpacity, step: 0.05) {
                Text("Background opacity")
            } minimumValueLabel: {
                Image(systemName: "circle.dotted").accessibilityLabel("More transparent")
            } maximumValueLabel: {
                Image(systemName: "circle.fill").accessibilityLabel("More solid")
            }.controlSize(.small).accessibilityIdentifier("settings-board-opacity")
                .accessibilityValue("\(Int((theme.boardOpacity * 100).rounded())) percent opaque")
            if reduceTransparency || contrast == .increased {
                Text("macOS accessibility settings are using a solid background. Your opacity preference is kept.")
                    .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            Text("Lower opacity lets the desktop show through. Cards and navigation stay solid.")
                .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            if theme.boardOpacity < 1 {
                Button { theme.setBoardOpacity(1) } label: {
                    Label("Use solid background", systemImage: "circle.fill").frame(minHeight: 32).contentShape(Rectangle())
                }.accessibilityIdentifier("settings-solid-background")
            }
        }
    }

    private var saveTheme: some View {
        VStack(alignment: .leading, spacing: 9) {
            if namingTheme {
                Text("Save as new theme").daBinFont(15, weight: .semibold)
                TextField("Theme name", text: $themeName).textFieldStyle(.roundedBorder)
                    .focused($nameFocused).onSubmit { saveCurrentTheme() }
                    .onKeyPress(.escape, phases: .down) { _ in
                        cancelNaming(); return .handled
                    }
                    .accessibilityLabel("Theme name").accessibilityIdentifier("settings-theme-name")
                HStack(spacing: 10) {
                    Button("Save theme", action: saveCurrentTheme)
                        .disabled(themeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("settings-theme-save-confirm")
                    Button("Cancel", action: cancelNaming)
                        .accessibilityIdentifier("settings-theme-save-cancel")
                }
            } else {
                Button {
                    themeName = ""; saveMessage = nil; namingTheme = true; nameFocused = true
                } label: {
                    Label("Save as new theme…", systemImage: "plus.circle").frame(minHeight: 32).contentShape(Rectangle())
                }.accessibilityIdentifier("settings-theme-save-new")
            }
            if let saveMessage {
                Label(saveMessage, systemImage: saveFailed ? "exclamationmark.circle" : "checkmark.circle")
                    .daBinFont(12).foregroundStyle(saveFailed ? Palette.foreground : Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings-theme-save-feedback")
            }
            Text("Saves this style, color mode, accent, search highlight, font size and opacity on this Mac.")
                .daBinFont(12).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        }.buttonStyle(.bordered).controlSize(.small)
    }

    private func saveCurrentTheme() {
        do {
            let saved = try theme.saveCurrentTheme(named: themeName)
            report("Saved \(saved.name).", failed: false)
            namingTheme = false; themeName = ""
        } catch {
            report(error.localizedDescription, failed: true)
            nameFocused = true
        }
    }

    private func cancelNaming() {
        namingTheme = false; themeName = ""; saveMessage = nil; nameFocused = false
    }

    private func report(_ message: String, failed: Bool) {
        saveFailed = failed; saveMessage = message
        // Post for every attempt, including a repeated validation error whose
        // visible text has not changed. Keep the native field available to fix it.
        AccessibilityAnnouncement.post(message, priority: failed ? .high : .medium)
    }
}
