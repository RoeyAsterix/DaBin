import AppKit
import Foundation

@main @MainActor
struct CaptureZoomStateTests {
    private static var checks = 0

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else {
            throw NSError(domain: "CaptureZoomStateTests", code: checks + 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
        checks += 1
    }

    private static func close(_ lhs: CGFloat, _ rhs: CGFloat, tolerance: CGFloat = 0.001) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    static func main() throws {
        try checkZoomDisabled()
        try checkOriginalMediaEligibility()
        let state = CaptureZoomState()
        try expect(state.mode == .fit && close(state.scale, 1), "Zoom state begins fitted")

        state.updateGeometry(viewport: CGSize(width: 400, height: 300),
                             content: CGSize(width: 800, height: 400))
        try expect(close(state.scale, 0.5), "Fit uses the limiting viewport dimension")
        try expect(state.pan == .zero && !state.canPan, "Fit centers the complete uncropped content")
        state.adoptFittedScale(0.46)
        try expect(state.mode == .fit && close(state.scale, 0.46),
                   "A native PDF fit measurement remains in Fit mode")

        state.showNative100()
        try expect(state.mode == .native100 && close(state.scale, 1), "100 percent uses native scale")
        try expect(state.canPan, "Native content larger than the viewport can pan")
        state.setPan(CGSize(width: 1_000, height: -1_000))
        try expect(close(state.pan.width, 200) && close(state.pan.height, -50),
                   "Pan is clamped to reachable content edges")

        state.zoom(by: 2, anchor: CGPoint(x: 300, y: 150))
        try expect(state.mode == .custom && close(state.scale, 2), "Pointer zoom enters custom mode")
        try expect(close(state.pan.width, 300) && close(state.pan.height, -100),
                   "Pointer zoom retains the anchored content location within bounds")

        state.updateGeometry(viewport: CGSize(width: 1_200, height: 800),
                             content: CGSize(width: 800, height: 400))
        try expect(state.mode == .custom && close(state.scale, 2), "Resize retains custom zoom")
        try expect(close(state.pan.width, 200) && close(state.pan.height, 0),
                   "Resize clamps only unreachable pan axes")

        state.zoom(by: 1_000)
        try expect(close(state.scale, CaptureZoomState.maximumScale) && !state.canZoomIn,
                   "Zoom has a finite upper bound")
        state.zoom(by: 0.000_001)
        try expect(close(state.scale, CaptureZoomState.minimumScale) && !state.canZoomOut,
                   "Zoom has a finite lower bound")
        let bounded = state.scale
        state.zoom(by: .nan)
        state.zoom(by: -1)
        try expect(close(state.scale, bounded), "Invalid magnification is ignored")

        state.setPDFPageCount(4)
        state.showPDFPage(99)
        try expect(state.pdfPage == 3, "PDF pages clamp at the document end")
        state.previousPDFPage()
        try expect(state.pdfPage == 2, "PDF previous-page navigation is retained")
        state.showPDFPage(-5)
        try expect(state.pdfPage == 0, "PDF pages clamp at the document start")
        state.setPDFPageCount(0)
        try expect(state.pdfPage == 0 && state.pdfPageCount == 0, "Empty PDF state stays valid")

        state.setTextFontSize(80)
        try expect(close(state.textFontSize, CaptureZoomState.maximumTextFontSize),
                   "Vector text size has a readable upper bound")
        state.setTextFontSize(2)
        try expect(close(state.textFontSize, CaptureZoomState.minimumTextFontSize),
                   "Vector text size has a readable lower bound")
        state.setTextContent(true)
        try expect(state.isTextContent, "Text canvases expose native text-size controls")
        state.setTextContent(false)
        try expect(!state.isTextContent, "Non-text canvases hide text-only controls")

        state.setPDFPageCount(3)
        state.showPDFPage(2)
        state.setTextFontSize(25)
        state.reset()
        try expect(state.mode == .fit && state.pan == .zero, "Reset restores fitted centered content")
        try expect(state.pdfPage == 0 && close(state.textFontSize, CaptureZoomState.defaultTextFontSize),
                   "Reset restores page and native vector text size")

        state.updateGeometry(viewport: CGSize(width: 320, height: 240),
                             content: CGSize(width: 640, height: 480))
        state.toggleFitAnd100()
        try expect(state.mode == .native100 && close(state.scale, 1), "Double-click policy toggles fit to 100 percent")
        state.toggleFitAnd100()
        try expect(state.mode == .fit && close(state.scale, 0.5), "Double-click policy toggles 100 percent to fit")

        let large = CaptureZoomState()
        large.updateGeometry(viewport: CGSize(width: 380, height: 430),
                             content: CGSize(width: 10_000, height: 7_500))
        try expect(close(large.scale, 0.038) && !large.canPan,
                   "Fit contains a large original below the former five-percent floor")
        try expect(large.scaledContentSize.width <= 380 && large.scaledContentSize.height <= 430,
                   "A narrow viewport retains the entire original extent")
        try expect(CaptureImageResolution.maximumPixelSize(content: large.contentSize,
                    scale: large.scale, displayScale: 2) == 1_200,
                   "Retina Fit requests viewport-sized pixels instead of an 8192-pixel bitmap")
        let anchor = CGPoint(x: 285, y: 215)
        let anchoredSourceX = (anchor.x - large.viewportSize.width / 2 - large.pan.width) / large.scale
        large.zoom(by: 1.25, anchor: anchor)
        try expect(close(large.scale, 0.0475),
                   "The first gesture above a sub-five-percent Fit advances smoothly without a scale jump")
        let afterSourceX = (anchor.x - large.viewportSize.width / 2 - large.pan.width) / large.scale
        try expect(close(anchoredSourceX, afterSourceX),
                   "Pointer zoom retains the same source pixel when Fit starts below five percent")
        let retainedScale = large.scale
        large.updateGeometry(viewport: CGSize(width: 760, height: 680), content: large.contentSize)
        try expect(close(large.scale, retainedScale), "Resize retains custom zoom below five percent")
        large.zoom(by: 1.1)
        try expect(close(large.scale, retainedScale * 1.1), "Zoom after resize keeps the same continuous scale")
        large.showNative100()
        try expect(large.contentSize == CGSize(width: 10_000, height: 7_500) && large.scale == 1,
                   "100 percent uses original geometry rather than the current decoded bitmap size")
        try expect(CaptureImageResolution.maximumPixelSize(content: large.contentSize,
                    scale: large.scale, displayScale: 2) == 3_200,
                   "Whole-image previews stay bounded; native detail is supplied by visible source-region tiles")
        large.setPan(CGSize(width: 800, height: -300))
        let savedPan = large.pan
        large.updateGeometry(viewport: large.viewportSize, content: large.contentSize)
        try expect(large.scale == 1 && large.pan == savedPan,
                   "Refreshing resolution with unchanged original geometry preserves scale and pan")
        large.fitToScreen()
        try expect(!large.canPan && large.pan == .zero, "Returning from high zoom restores full-image Fit")
        try expect(CaptureImageResolution.maximumPixelSize(content: CGSize(width: 300, height: 100),
                    scale: 4, displayScale: 2) == 300,
                   "Small source images are never decoded above their original dimensions")
        try expect(CaptureImageResolution.maximumPixelSize(content: CGSize(width: 10_000, height: 7_500),
                    scale: 0.037, displayScale: 2) == CaptureImageResolution.maximumPixelSize(
                        content: CGSize(width: 10_000, height: 7_500), scale: 0.039, displayScale: 2),
                   "Nearby gesture scales share a stable resolution bucket")
        try expect(CaptureImageResolution.maximumPixelSize(content: .zero, scale: 1, displayScale: 2) == nil &&
                   CaptureImageResolution.maximumPixelSize(content: CGSize(width: 100, height: 100),
                        scale: .nan, displayScale: 2) == nil,
                   "Missing or nonfinite geometry cannot request a large speculative decode")

        let imageFit = CaptureImageViewportGeometry.rect(viewport: CGSize(width: 380, height: 430),
            content: CGSize(width: 10_000, height: 7_500), scale: 0.038, pan: .zero)
        try expect(close(imageFit.width, 380) && close(imageFit.height, 285) &&
                   close(imageFit.minX, 0) && close(imageFit.minY, 72.5),
                   "The native viewport centers the complete source at sub-five-percent Fit")
        let nativeImage = CaptureImageViewportGeometry.rect(viewport: CGSize(width: 380, height: 430),
            content: CGSize(width: 10_000, height: 7_500), scale: 1, pan: CGSize(width: 44, height: 28))
        try expect(close(nativeImage.midX, 234) && close(nativeImage.midY, 187) &&
                   nativeImage.size == CGSize(width: 10_000, height: 7_500),
                   "Native drawing preserves original100% geometry and converts downward pan to AppKit coordinates")
        let viewport = CaptureImageViewportView(frame: CGRect(x: 0, y: 0, width: 380, height: 430))
        guard let pixels = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        else { throw NSError(domain: "CaptureZoomStateTests", code: 900) }
        viewport.configure(image: NSImage(cgImage: pixels, size: CGSize(width: 2, height: 2)),
            content: CGSize(width: 10_000, height: 7_500), scale: 16,
            pan: CGSize(width: 500, height: -200), title: "Synthetic pixel fixture")
        try expect(viewport.bounds.size == CGSize(width: 380, height: 430),
                   "The native image drawing surface has viewport bounds, not original image bounds")

        let mouseWheel = CaptureZoomNativeInput.wheelIntent(deltaX: 0, deltaY: 2, isPrecise: false)
        if case .zoom(let factor) = mouseWheel {
            try expect(factor > 1, "A mouse wheel notch maps to bounded zoom")
        } else { try expect(false, "A mouse wheel should zoom") }
        let trackpad = CaptureZoomNativeInput.wheelIntent(deltaX: 7, deltaY: -5, isPrecise: true)
        try expect(trackpad == .pan(CGSize(width: -7, height: -5)),
                   "Precise two-axis scrolling maps to canvas pan")
        let modifiedTrackpad = CaptureZoomNativeInput.wheelIntent(deltaX: 2, deltaY: -3,
                                                                  isPrecise: true, forceZoom: true)
        if case .zoom(let factor) = modifiedTrackpad {
            try expect(factor < 1, "Modified precise scrolling maps to zoom")
        } else { try expect(false, "Modified trackpad input should zoom") }

        state.updateGeometry(viewport: CGSize(width: CGFloat.infinity, height: CGFloat.nan),
                             content: CGSize(width: -10, height: CGFloat.infinity))
        try expect(state.viewportSize == .zero && state.contentSize == .zero,
                   "Non-finite geometry is safely normalized")

        try checkFirstCoupledLetterboxAnchor()
        try checkNaturalPinch()
        print("PASS: \(checks) capture extended-canvas zoom, fit, pan, resize, PDF, text and native-input checks")
    }

    private static func checkOriginalMediaEligibility() throws {
        let settings = WorkspaceZoomSettings(defaults: nil)
        for kind in CaptureKind.allCases {
            let allowsZoom = kind == .image || kind == .pdf
            try expect(kind.supportsPreviewZoom == allowsZoom, "Only image and PDF originals support magnification")
            let state = CaptureZoomState(settings: settings, allowsMagnification: kind.supportsPreviewZoom)
            state.updateGeometry(viewport: CGSize(width: 200, height: 150), content: CGSize(width: 800, height: 600))
            var frameChanges = 0
            state.onUserZoom = { _ in frameChanges += 1 }
            settings.isZoomEnabled = false
            settings.isZoomEnabled = true
            let baseline = state.scale
            state.zoomIn()
            if allowsZoom {
                try expect(state.isEnabled && state.scale > baseline && frameChanges == 1,
                    "Reenabling zoom restores magnification for \(kind.rawValue)")
            } else {
                state.showNative100()
                state.zoom(by: 2, isContinuous: true)
                state.adoptNativeScale(1.8)
                state.toggleFitAnd100()
                state.increaseTextSize()
                state.reset()
                try expect(!state.isEnabled && !state.canZoomIn && !state.canZoomOut && state.mode == .fit
                    && baseline == 1 && state.scale == baseline && state.textFontSize == CaptureZoomState.defaultTextFontSize
                    && frameChanges == 0,
                    "A \(kind.rawValue) reader keeps natural size without sending window-resize requests")
            }
        }
    }

    private static func checkZoomDisabled() throws {
        let settings = WorkspaceZoomSettings(defaults: nil)
        let state = CaptureZoomState(settings: settings)
        state.updateGeometry(viewport: CGSize(width: 200, height: 150), content: CGSize(width: 800, height: 600))
        state.showNative100()
        state.setPDFPageCount(3)
        var changes = 0
        state.onUserZoom = { _ in changes += 1 }
        settings.isZoomEnabled = false
        try expect(!state.isEnabled && !state.canZoomIn && !state.canZoomOut && state.scale == 1,
            "A mounted preview immediately locks magnification without resetting its scale")
        state.zoomIn(); state.zoomOut(); state.zoom(by: 2); state.showNative100()
        state.toggleFitAnd100(); state.adoptNativeScale(2)
        try expect(state.scale == 1 && state.mode == .native100 && changes == 0,
            "Disabled toolbar, pinch, double click and native PDF scale cannot request zoom or window expansion")
        state.pan(by: CGSize(width: 20, height: 20)); state.nextPDFPage(); state.increaseTextSize()
        try expect(state.pan != .zero && state.pdfPage == 1 && state.textFontSize == 17,
            "Disabling magnification preserves panning, PDF pagination and explicit text reading controls")
        state.fitToScreen()
        try expect(state.mode == .fit && close(state.scale, 0.25) && state.pdfPage == 1 && changes == 1,
            "Fit remains an explicit recovery action while zoom is disabled")
        state.reset()
        try expect(state.pdfPage == 0 && state.textFontSize == 16 && state.mode == .fit,
            "Reset remains available to restore the complete readable view")
        let openedWhileDisabled = CaptureZoomState(settings: settings)
        try expect(!openedWhileDisabled.isEnabled, "New previews inherit the disabled setting immediately")
        settings.isZoomEnabled = true
        try expect(state.isEnabled && openedWhileDisabled.isEnabled && state.canZoomIn,
            "Reenabling all zoom updates both cached and newly opened preview states")
        state.zoomIn()
        try expect(state.scale > 0.25, "A reenabled preview accepts a fresh zoom without stale gesture state")
    }

    private static func checkNaturalPinch() throws {
        let zoom = CaptureZoomState()
        zoom.updateGeometry(viewport: CGSize(width: 400, height: 300),
                            content: CGSize(width: 800, height: 600))
        var input = CapturePinchInput()
        var callbacks = 0
        zoom.onUserZoom = { _ in callbacks += 1 }
        func apply(_ delta: CGFloat, _ phase: NSEvent.Phase) {
            if let factor = input.factor(magnification: delta, phase: phase, scale: zoom.scale) {
                zoom.zoom(by: factor, anchor: CGPoint(x: 200, y: 150))
            }
        }
        zoom.zoom(by: 1, anchor: CGPoint(x: 300, y: 200))
        apply(0, .began)
        apply(0, .ended)
        try expect(zoom.mode == .fit && close(zoom.scale, 0.5) && callbacks == 0,
                   "No-op factors and a zero-only native pinch retain Fit without resize callbacks")

        apply(0.1, .began)
        apply(0.2, .changed)
        try expect(close(zoom.scale, 0.65), "A pinch adds each delta using one starting sensitivity")
        apply(-0.3, .changed)
        try expect(close(zoom.scale, 0.5), "Equal opposite pinch movement returns exactly to its starting scale")
        apply(0.05, .ended)
        try expect(close(zoom.scale, 0.525), "The final pinch delta is applied before releasing its reference")
        apply(0.1, .began)
        try expect(close(zoom.scale, 0.5775), "A new pinch uses the current reading scale as its reference")
        let beforeCancel = zoom.scale
        apply(-0.9, .cancelled)
        try expect(close(zoom.scale, beforeCancel), "Cancellation retains the visible scale and ignores terminal movement")
        apply(0.1, .changed)
        try expect(close(zoom.scale, beforeCancel * 1.1), "A fresh sequence after cancellation cannot reuse the previous reference")
        apply(0, .ended)

        zoom.showNative100()
        apply(100, .began)
        try expect(close(zoom.scale, CaptureZoomState.maximumScale), "Pinch movement remains bounded at maximum scale")
        apply(-0.01, .changed)
        try expect(close(zoom.scale, 15.99), "Reversal responds immediately after maximum zoom instead of repaying hidden overshoot")
        apply(0, .ended)
        zoom.showNative100()
        apply(-100, .began)
        try expect(close(zoom.scale, CaptureZoomState.minimumScale), "Pinch movement remains bounded at minimum scale")
        apply(0.01, .changed)
        try expect(close(zoom.scale, 0.06), "Reversal responds immediately after minimum zoom")
        apply(0, .ended)

        zoom.updateGeometry(viewport: CGSize(width: 380, height: 430),
                            content: CGSize(width: 10_000, height: 7_500))
        zoom.fitToScreen()
        let tinyFit = zoom.scale
        apply(0.1, .began)
        try expect(close(zoom.scale, tinyFit * 1.1), "A large original advances gently from a sub-five-percent fitted scale")
        apply(-0.1, .ended)
        try expect(close(zoom.scale, tinyFit), "A large original reverses without cumulative pinch drift")
        let beforeInvalid = zoom.scale
        apply(.nan, .began)
        apply(.infinity, .changed)
        apply(0.5, .mayBegin)
        apply(0, .ended)
        try expect(close(zoom.scale, beforeInvalid), "Invalid and may-begin deltas do not change the visible preview")
        apply(0.1, [])
        let firstPulse = zoom.scale
        apply(0.1, [])
        try expect(close(zoom.scale, firstPulse * 1.1), "Phaseless pulses do not leave a stale gesture reference")
    }

    @MainActor private static func checkFirstCoupledLetterboxAnchor() throws {
        @MainActor func source(_ zoom: CaptureZoomState, at point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x - zoom.viewportSize.width / 2 - zoom.pan.width) / zoom.scale + zoom.contentSize.width / 2,
                    y: (point.y - zoom.viewportSize.height / 2 - zoom.pan.height) / zoom.scale + zoom.contentSize.height / 2)
        }
        let content = CGSize(width: 800, height: 600)
        let initialViewport = CGSize(width: 400, height: 500)
        let pointer = CGPoint(x: 300, y: 300)
        let zoom = CaptureZoomState()
        zoom.updateGeometry(viewport: initialViewport, content: content)
        zoom.updateViewportScreenOrigin(CGPoint(x: 100, y: 100))
        try expect(close(zoom.scale, 0.5) && zoom.scaledContentSize.height < initialViewport.height,
                   "The first coupled pinch begins on a real vertically letterboxed Fit")
        let before = source(zoom, at: pointer)
        var callbacks = 0
        zoom.onUserZoom = { _ in
            callbacks += 1
            zoom.preservePointDuringViewportResize()
            // Match the real controller's synchronous owner opt-in. Geometry
            // and display-edge origin changes can arrive inside this callback.
            zoom.updateGeometry(viewport: CGSize(width: 440, height: 550), content: content)
            zoom.updateViewportScreenOrigin(CGPoint(x: 80, y: 70))
        }
        zoom.zoom(by: 1.1, anchor: pointer)
        let movedPointer = CGPoint(x: pointer.x + 20, y: pointer.y + 30)
        let after = source(zoom, at: movedPointer)
        try expect(callbacks == 1 && close(zoom.scale, 0.55) && zoom.mode == .custom,
                   "One coupled pinch publishes exactly one owner callback and retains its requested scale")
        try expect(close(before.x, after.x) && close(before.y, after.y),
                   "First coupled letterbox zoom preserves both source axes through synchronous viewport and screen-origin changes")
        try expect(close(zoom.pan.width, -10) && close(zoom.pan.height, 0),
                   "Recovering initial anchor pan adds only the lost delta and preserves the callback's geometry compensation")
        zoom.releaseViewportPreservation()
        try expect(close(zoom.pan.width, 0, tolerance: 0.000_000_001)
            && close(zoom.pan.height, 0, tolerance: 0.000_000_001),
                   "Releasing coupled preservation restores ordinary strict pan bounds; pan=\(zoom.pan), scaled=\(zoom.scaledContentSize), viewport=\(zoom.viewportSize)")

        let uncoupled = CaptureZoomState()
        uncoupled.updateGeometry(viewport: initialViewport, content: content)
        var uncoupledCallbacks = 0
        uncoupled.onUserZoom = { _ in uncoupledCallbacks += 1 }
        uncoupled.zoom(by: 1.1, anchor: pointer)
        try expect(uncoupledCallbacks == 1 && close(uncoupled.pan.height, 0)
                   && abs(uncoupled.pan.width) <= (uncoupled.scaledContentSize.width - initialViewport.width) / 2,
                   "An uncoupled first pinch still publishes once and keeps strict letterbox pan bounds")
        uncoupled.updateGeometry(viewport: CGSize(width: 440, height: 550), content: content)
        try expect(close(uncoupled.pan.width, 0, tolerance: 0.000_000_001)
            && close(uncoupled.pan.height, 0, tolerance: 0.000_000_001),
                   "An ordinary uncoupled viewport refresh cannot retain temporary anchor overscroll; pan=\(uncoupled.pan), scaled=\(uncoupled.scaledContentSize), viewport=\(uncoupled.viewportSize)")
    }

}
