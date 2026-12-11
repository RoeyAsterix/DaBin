import SwiftUI

/// Width-driven preview proposals avoid GeometryReader state and never load
/// originals synchronously. A compact media card still displays real content.
struct CaptureCardMediaLayout: Layout {
    var compact = false
    var factor: CGFloat = 1
    var bubbleAspect: CGFloat?
    var previewFocused = false
    var intrinsicContent = false
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 320
        let scale = factor.isFinite ? min(2, max(0.75, factor)) : 1
        if previewFocused {
            // A failed preview, short excerpt or loading indicator has no
            // image canvas. Measure its actual copy instead of reserving one.
            if intrinsicContent, let content = subviews.first {
                let ideal = content.sizeThatFits(.unspecified)
                let contentWidth = min(width, max(32, ideal.width.isFinite ? ideal.width : width))
                let measured = content.sizeThatFits(.init(width: contentWidth, height: nil))
                return CGSize(width: contentWidth, height: max(32, measured.height.isFinite ? measured.height : 32))
            }
            let aspect = bubbleAspect.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1.32
            let height = min(230 * min(1.15, scale), width / aspect)
            return CGSize(width: min(width, height * aspect), height: max(32, height))
        }
        if let ratio = bubbleAspect {
            let heightLimit = (compact ? 64.0 : 86.0) * scale
            let imageWidth = min(width, heightLimit * ratio, 164 * scale)
            return CGSize(width: imageWidth, height: min(heightLimit, imageWidth / ratio))
        }
        return CGSize(width: width, height: compact ? min(150, max(100, width * 0.58))
            : min(260, max(160, width * 0.67)) * min(1.15, scale))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }
}

