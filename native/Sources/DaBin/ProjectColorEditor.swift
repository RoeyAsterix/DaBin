import AppKit
import SwiftUI

@MainActor
struct ProjectColorPresets: View {
    let selectedHex: String
    let onSelect: (String) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach(ProjectColorChoice.palette) { choice in
                let selected = selectedHex == choice.hex
                Button { onSelect(choice.hex) } label: {
                    Circle().fill(ProjectColorChoice.color(for: choice.hex))
                        .frame(width: 21, height: 21)
                        .overlay {
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            }
                        }
                        .frame(width: 27, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(choice.name) project color")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
    }
}

@MainActor
struct ProjectColorEditor: View {
    @State private var draft: ProjectColorDraft
    let onApply: (String) -> Void
    let onCancel: () -> Void

    init(initialHex: String, onApply: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        _draft = State(initialValue: ProjectColorDraft(hex: initialHex))
        self.onApply = onApply
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Project color").font(.headline)
            saturationBrightnessPicker
            huePicker
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 5).fill(draft.color)
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Palette.line) }
                    .frame(width: 28, height: 22).accessibilityHidden(true)
                Text("Hex").font(.caption).foregroundStyle(Palette.muted)
                TextField("RRGGBB", text: Binding(get: { draft.text }, set: { draft.setHex($0) }))
                    .modifier(ProjectEditorFieldStyle()).font(.body.monospaced())
                    .onSubmit(apply)
                    .accessibilityLabel("Hex color")
                    .accessibilityIdentifier("project-color-hex")
            }
            if draft.normalizedHex == nil {
                Text("Enter six hex digits, such as #198F91.")
                    .font(.caption).foregroundStyle(Palette.task)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ProjectColorPresets(selectedHex: draft.normalizedHex ?? "", onSelect: { draft.setHex($0) })
            HStack {
                ProjectEditorButton("Cancel", action: onCancel)
                    .accessibilityIdentifier("project-color-cancel")
                Spacer()
                ProjectEditorButton("Apply", primary: true, action: apply)
                    .disabled(draft.normalizedHex == nil)
                    .accessibilityIdentifier("project-color-apply")
            }
        }
    }

    private func apply() {
        if let hex = draft.normalizedHex { onApply(hex) }
    }

    private var saturationBrightnessPicker: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                LinearGradient(colors: [.white, draft.hueColor], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
                marker.position(
                    x: min(max(8, draft.saturation * size.width), size.width - 8),
                    y: min(max(8, (1 - draft.brightness) * size.height), size.height - 8)
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.line) }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                guard size.width > 0, size.height > 0 else { return }
                draft.saturation = min(1, max(0, gesture.location.x / size.width))
                draft.brightness = min(1, max(0, 1 - gesture.location.y / size.height))
                draft.updateHex()
            })
        }
        .frame(height: 90)
        .accessibilityRepresentation {
            VStack {
                Slider(value: Binding(get: { draft.saturation }, set: {
                    draft.saturation = $0
                    draft.updateHex()
                })) { Text("Saturation") }
                Slider(value: Binding(get: { draft.brightness }, set: {
                    draft.brightness = $0
                    draft.updateHex()
                })) { Text("Brightness") }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Saturation and brightness")
            .accessibilityIdentifier("project-color-area")
        }
    }

    private var huePicker: some View {
        GeometryReader { geometry in
            let travel = max(1, geometry.size.width - 16)
            ZStack {
                Capsule().fill(LinearGradient(colors: Self.spectrum, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 10).padding(.horizontal, 8)
                marker.position(x: 8 + draft.hue * travel, y: geometry.size.height / 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                setHue((gesture.location.x - 8) / travel)
            })
        }
        .frame(height: 22)
        .focusable()
        .onKeyPress(.leftArrow) { setHue(draft.hue - 1 / 360); return .handled }
        .onKeyPress(.rightArrow) { setHue(draft.hue + 1 / 360); return .handled }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { draft.hue }, set: { setHue($0) }), in: 0...1, step: 1 / 360) {
                Text("Hue")
            }
            .accessibilityValue("\(Int((draft.hue * 360).rounded())) degrees")
            .accessibilityIdentifier("project-color-hue")
        }
    }

    private static let spectrum = (0...6).map {
        Color(hue: Double($0) / 6, saturation: 1, brightness: 1)
    }

    private func setHue(_ value: CGFloat) {
        draft.hue = min(1, max(0, value))
        draft.updateHex()
    }

    private var marker: some View {
        Circle().strokeBorder(.white, lineWidth: 2)
            .background(Circle().strokeBorder(.black.opacity(0.7), lineWidth: 3))
            .shadow(color: .black.opacity(0.55), radius: 1)
            .frame(width: 16, height: 16).allowsHitTesting(false)
    }
}

/// A draft keeps a hue even for gray, white, or black, whose RGB values carry no hue.
private struct ProjectColorDraft {
    var hue: CGFloat = 0
    var saturation: CGFloat = 0
    var brightness: CGFloat = 1
    var text = ""

    init(hex: String) { setHex(ThemeSettings.normalizedHex(hex) ?? WorkspaceStore.defaultProjectColorHex) }

    var normalizedHex: String? { ThemeSettings.normalizedHex(text) }
    var hueColor: Color { Color(hue: hue, saturation: 1, brightness: 1) }
    var color: Color { Color(hue: hue, saturation: saturation, brightness: brightness) }

    mutating func setHex(_ newText: String) {
        text = newText
        guard let hex = normalizedHex else { return }
        let rgb = ProjectColorChoice.nsColor(for: hex)
        brightness = rgb.brightnessComponent
        if brightness > 0 { saturation = rgb.saturationComponent }
        if brightness > 0 && saturation > 0 { hue = rgb.hueComponent }
    }

    mutating func updateHex() {
        let rgb = NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
        if let hex = ProjectColorChoice.hex(for: rgb) { text = hex }
    }
}

/// Keep native field editing and button actions in both workspace appearances.
struct ProjectEditorFieldStyle: ViewModifier {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent

    func body(content: Content) -> some View {
        if workspaceStyle.usesRoundedSurfaces {
            content.textFieldStyle(.plain)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background { DaBinBubbleSurface(tint: accent, role: .command) }
        } else {
            content.textFieldStyle(.roundedBorder)
        }
    }
}

struct ProjectEditorButton: View {
    @Environment(\.daBinWorkspaceStyle) private var workspaceStyle
    @Environment(\.daBinAccent) private var accent
    let title: LocalizedStringKey
    let primary: Bool
    let action: () -> Void

    init(_ title: LocalizedStringKey, primary: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.primary = primary
        self.action = action
    }

    var body: some View {
        if workspaceStyle.usesRoundedSurfaces {
            Button(action: action) {
                Text(title).padding(.horizontal, 13).padding(.vertical, 7)
            }.buttonStyle(DaBinMenuRowButtonStyle(highlighted: primary))
        } else if primary {
            Button(title, action: action).buttonStyle(.borderedProminent).tint(accent)
        } else {
            Button(title, action: action)
        }
    }
}
