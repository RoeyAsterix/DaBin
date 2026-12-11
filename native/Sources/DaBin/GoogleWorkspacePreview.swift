import SwiftUI

/// Scalable folded-page artwork for file shortcuts. It remains available
/// offline, including when Google requires the user's browser session.
struct GoogleWorkspaceArtwork: View {
    let product: GoogleWorkspaceFile.Product

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 24, size.height / 32)
            guard scale > 0 else { return }
            context.translateBy(x: (size.width - 24 * scale) / 2, y: (size.height - 32 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            let colors: (face: Color, fold: Color)
            switch product {
            case .docs: colors = (Color(red: 0.26, green: 0.52, blue: 0.96), Color(red: 0.63, green: 0.76, blue: 0.98))
            case .sheets: colors = (Color(red: 0.06, green: 0.62, blue: 0.35), Color(red: 0.53, green: 0.79, blue: 0.64))
            case .slides: colors = (Color(red: 0.98, green: 0.74, blue: 0.02), Color(red: 1, green: 0.87, blue: 0.49))
            }
            var page = Path()
            page.move(to: CGPoint(x: 2, y: 0))
            page.addLine(to: CGPoint(x: 16, y: 0))
            page.addLine(to: CGPoint(x: 24, y: 8))
            page.addLine(to: CGPoint(x: 24, y: 30))
            page.addQuadCurve(to: CGPoint(x: 22, y: 32), control: CGPoint(x: 24, y: 32))
            page.addLine(to: CGPoint(x: 2, y: 32))
            page.addQuadCurve(to: CGPoint(x: 0, y: 30), control: CGPoint(x: 0, y: 32))
            page.addLine(to: CGPoint(x: 0, y: 2))
            page.addQuadCurve(to: CGPoint(x: 2, y: 0), control: .zero)
            page.closeSubpath()
            context.fill(page, with: .color(colors.face))
            var fold = Path()
            fold.move(to: CGPoint(x: 16, y: 0))
            fold.addLine(to: CGPoint(x: 16, y: 8))
            fold.addLine(to: CGPoint(x: 24, y: 8))
            fold.closeSubpath()
            context.fill(fold, with: .color(colors.fold))

            var mark = Path()
            switch product {
            case .docs:
                for (y, width) in [(15, 14), (19, 14), (23, 9)] {
                    mark.addRect(CGRect(x: 5, y: CGFloat(y), width: CGFloat(width), height: 1.7))
                }
                context.fill(mark, with: .color(.white))
            case .sheets:
                mark.addRect(CGRect(x: 5, y: 15, width: 14, height: 10))
                mark.move(to: CGPoint(x: 10, y: 15))
                mark.addLine(to: CGPoint(x: 10, y: 25))
                mark.move(to: CGPoint(x: 5, y: 20))
                mark.addLine(to: CGPoint(x: 19, y: 20))
                context.stroke(mark, with: .color(.white), lineWidth: 1.5)
            case .slides:
                mark.addRoundedRect(in: CGRect(x: 4.5, y: 14, width: 15, height: 11),
                                    cornerSize: CGSize(width: 1, height: 1))
                context.stroke(mark, with: .color(.white), lineWidth: 2.3)
            }
        }
        .accessibilityHidden(true)
    }
}

@MainActor struct GoogleWorkspacePreviewLabel: View {
    let store: CaptureStore
    @ObservedObject var capture: Capture
    let file: GoogleWorkspaceFile
    var compact = false

    var body: some View {
        // Only the capture's own thumbnail is eligible. Shortcut files may
        // have a generic Quick Look icon, so use their actual product artwork.
        let request = file.url == nil ? nil : CapturePreviewFileReference.thumbnail(store: store, capture: capture).map {
            CapturePreviewImageRequest(file: $0, maximumPixelSize: 600, revision: capture.previewState)
        }
        ZStack {
            Palette.soft
            CachedCapturePreviewImage(request: request) {
                if compact {
                    GoogleWorkspaceArtwork(product: file.product).padding(4)
                } else {
                    HStack(spacing: 10) {
                        GoogleWorkspaceArtwork(product: file.product).frame(width: 26, height: 35)
                        Text(file.product.displayName).daBinFont(13, weight: .semibold)
                            .foregroundStyle(Palette.foreground).lineLimit(1)
                        Image(systemName: "arrow.up.right").font(.caption.weight(.medium))
                            .foregroundStyle(Palette.muted)
                    }
                    .padding(.horizontal, 6)
                }
            }
            .id(request)
            .overlayPreferenceValue(CaptureDetailMediaAspect.self) { aspect in
                if aspect != nil && !compact {
                    HStack(spacing: 4) {
                        GoogleWorkspaceArtwork(product: file.product).frame(width: 12, height: 16)
                        Text(file.product.displayName).daBinFont(11, weight: .medium)
                        Image(systemName: "arrow.up.right").font(.caption2)
                    }
                    .foregroundStyle(Palette.foreground)
                    .fixedSize()
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Palette.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1))
                    .padding(5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: compact ? 5 : 9, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

@MainActor struct GoogleWorkspacePreview: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.captionSelection) private var selection
    let store: CaptureStore
    @ObservedObject var capture: Capture
    let file: GoogleWorkspaceFile
    var compact = false
    var select: (() -> Void)? = nil
    @State private var failure: String?

    var body: some View {
        Button {
            CaptureCardInteraction.perform(select: {
                if let select { select() } else { selection?.toggle([capture]) }
            }, open: open)
        } label: {
            GoogleWorkspacePreviewLabel(store: store, capture: capture, file: file, compact: compact)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open in \(file.product.displayName)")
        .accessibilityValue(capture.hasCustomTitle ? capture.title : (capture.originalFilename ?? ""))
        .accessibilityIdentifier("google-workspace-open-" + capture.id.uuidString)
        .buddyHelp("Open in \(file.product.displayName)")
        .alert("Couldn’t open \(file.product.displayName)", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    private func open() {
        if let url = file.url {
            openDestination(url)
        } else {
            Task {
                guard let url = await file.destination(store: store, capture: capture) else {
                    failure = "The saved shortcut doesn’t contain an available link to this file."
                    return
                }
                openDestination(url)
            }
        }
    }

    private func openDestination(_ url: URL) {
        openURL(url) { accepted in
            if !accepted { failure = "macOS couldn’t open this link in your browser." }
        }
    }
}
