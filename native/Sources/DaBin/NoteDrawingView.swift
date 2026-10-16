import AppKit
import SwiftUI

struct NoteDrawingStroke {
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat
}

/// Drawings are rendered into an embedded PNG at insertion. There are no
/// external files to go missing when notes are moved, backed up or restored.
@MainActor struct NoteDrawingView: View {
    let insert: (Data) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var strokes: [NoteDrawingStroke] = []
    @State private var current: [CGPoint] = []
    @State private var color = Color.black
    @State private var width = 3.0
    @State private var message: String?
    @State private var size = CGSize(width: 640, height: 340)

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Draw in your note").font(.headline)
                Spacer()
                ColorPicker("Ink", selection: $color).labelsHidden().frame(width: 36)
                Slider(value: $width, in: 1...14).frame(width: 90).accessibilityLabel("Pen width")
                Button("Undo") { if !strokes.isEmpty { strokes.removeLast() } }.disabled(strokes.isEmpty)
                Button("Clear") { strokes.removeAll() }.disabled(strokes.isEmpty)
            }
            GeometryReader { geometry in
                Canvas { context, _ in
                    for stroke in strokes + (current.isEmpty ? [] : [NoteDrawingStroke(points: current, color: NSColor(color), width: width)]) {
                        var path = Path()
                        if let first = stroke.points.first {
                            path.move(to: first)
                            if stroke.points.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y)) }
                            else { for point in stroke.points.dropFirst() { path.addLine(to: point) } }
                        }
                        context.stroke(path, with: .color(Color(nsColor: stroke.color)), style: StrokeStyle(lineWidth: stroke.width, lineCap: .round, lineJoin: .round))
                    }
                }
                .background(.white).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    current.append(value.location)
                }.onEnded { _ in
                    strokes.append(NoteDrawingStroke(points: current, color: NSColor(color), width: width)); current.removeAll()
                })
                .onAppear { size = geometry.size }.onChange(of: geometry.size) { _, value in size = value }
                .accessibilityLabel("Drawing canvas. Drag to draw.")
                .accessibilityIdentifier("note-drawing-canvas")
            }.clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.gray.opacity(0.3)))
            HStack {
                Text("Use your mouse or trackpad. Your drawing is saved inside the note.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Insert drawing") {
                    if let data = Self.png(strokes: strokes, size: size), insert(data) { dismiss() }
                    else { message = "Couldn’t add this drawing. Your strokes are kept here; reduce the note’s attachments and try again." }
                }.buttonStyle(.borderedProminent).disabled(strokes.isEmpty)
                    .accessibilityIdentifier("note-drawing-insert")
            }
            if let message { Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }.padding(16).frame(minWidth: 480, idealWidth: 720, minHeight: 400, idealHeight: 520)
    }

    static func png(strokes: [NoteDrawingStroke], size: CGSize) -> Data? {
        guard size.width > 0, size.height > 0, size.width <= 2400, size.height <= 2400 else { return nil }
        let image = NSImage(size: size, flipped: true) { bounds in
            NSColor.white.setFill(); bounds.fill()
            for stroke in strokes {
                guard let first = stroke.points.first else { continue }
                let path = NSBezierPath(); path.lineWidth = stroke.width
                path.lineCapStyle = .round; path.lineJoinStyle = .round
                path.move(to: first)
                if stroke.points.count == 1 { path.line(to: CGPoint(x: first.x + 0.1, y: first.y)) }
                else { for point in stroke.points.dropFirst() { path.line(to: point) } }
                stroke.color.setStroke(); path.stroke()
            }
            return true
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}
