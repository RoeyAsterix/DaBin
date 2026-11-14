import AppKit
import ImageIO
import QuartzCore

@main @MainActor
struct WalkthroughRobotPlaybackTests {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(message) }
    }

    private static func pixels(_ image: CGImage) throws -> Data {
        guard let canvas = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8,
                                     bytesPerRow: 512, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = canvas.data else { throw Failure("Cannot compare robot frame pixels") }
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: 128, height: 128))
        return Data(bytes: data, count: 128 * 512)
    }

    private static func frameImage(_ value: Any?) throws -> CGImage {
        guard let value, CFGetTypeID(value as CFTypeRef) == CGImage.typeID else {
            throw Failure("A native animation frame does not contain an image")
        }
        return value as! CGImage
    }

    private static func assertFrame(_ candidate: Any?, matches sheet: CGImage, row: Int, column: Int) throws {
        let bounds = CGRect(x: column * 128, y: row * 128, width: 128, height: 128)
        guard let reference = sheet.cropping(to: bounds) else { throw Failure("Missing reference tile") }
        try expect(try pixels(frameImage(candidate)) == pixels(reference),
                   "Wrong Blender frame for row \(row), column \(column)")
    }

    static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        guard let url = Bundle.main.url(forResource: "DaBinWalkthroughRobot", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil),
              sheet.width == 3072, sheet.height == 896 else { throw Failure("Walkthrough atlas is missing or malformed") }
        let view = WalkthroughRobotCanvas(frame: CGRect(x: 0, y: 0, width: 68, height: 68))
        guard let sprite = view.layer?.sublayers?.first else { throw Failure("Missing walkthrough sprite layer") }
        let chapters: [(DaBinTutorialStep, Int)] = [
            (.createProject, 0), (.search, 1), (.dragOut, 2), (.today, 3), (.voice, 4), (.finish, 5), (.remarkable, 6)
        ]
        let key = "walkthrough.gesture"
        for (step, row) in chapters {
            let cue = WalkthroughRobotCue(step: step, beat: step == .createProject ? .before : .action, replay: 0)
            view.display(cue, reducedMotion: false, facingLeft: false)
            guard let animation = sprite.animation(forKey: key) as? CAKeyframeAnimation,
                  let frames = animation.values else { throw Failure("No native animation for \(step)") }
            try expect(animation.keyPath == "contents" && animation.calculationMode == .discrete
                       && animation.keyTimes?.count == 17 && frames.count == 17,
                       "Frame track must span all sixteen action poses and its endpoint")
            let actionDuration = step == .createProject ? 0.62 : 1.04
            try expect(abs(animation.duration - actionDuration) < 0.001 && animation.repeatCount == 0
                       && animation.repeatDuration == 0 && animation.isRemovedOnCompletion,
                       "The guide must perform once and settle")
            for column in 0..<16 {
                try assertFrame(frames[column], matches: sheet, row: row, column: column)
            }
            try assertFrame(frames[16], matches: sheet, row: row, column: 15)
            try assertFrame(sprite.contents, matches: sheet, row: row, column: 15)
            view.display(cue, reducedMotion: false, facingLeft: true)
            try expect(sprite.affineTransform().a == -1, "Guide must face a target to its left")
            view.display(cue, reducedMotion: true, facingLeft: true)
            try expect(sprite.animationKeys()?.isEmpty ?? true, "Reduce Motion must immediately cancel playback")
            try assertFrame(sprite.contents, matches: sheet, row: row, column: cue.stillFrame)
            view.display(cue, reducedMotion: false, facingLeft: false)
            try expect(sprite.animation(forKey: key) != nil && sprite.affineTransform().a == 1,
                       "Normal playback and rightward targeting should resume")
            // Greeting switches to pointing when the project picker opens.
            let resultCue = WalkthroughRobotCue(step: step, beat: .result, replay: 0)
            view.display(resultCue, reducedMotion: false, facingLeft: false)
            guard let reaction = sprite.animation(forKey: key) as? CAKeyframeAnimation,
                  let response = reaction.values else { throw Failure("Missing result response") }
            try expect(response.count == 9 && reaction.keyTimes?.count == 9
                       && abs(reaction.duration - 0.56) < 0.001 && reaction.repeatCount == 0
                       && reaction.repeatDuration == 0 && reaction.isRemovedOnCompletion,
                       "Results must acknowledge once and settle")
            for index in 0..<8 {
                try assertFrame(response[index], matches: sheet, row: resultCue.gesture.rawValue, column: index+16)
            }
            try assertFrame(response[8], matches: sheet, row: resultCue.gesture.rawValue, column: 23)
            try assertFrame(sprite.contents, matches: sheet, row: resultCue.gesture.rawValue, column: 23)
            view.display(resultCue, reducedMotion: true, facingLeft: false)
            try expect(sprite.animationKeys()?.isEmpty ?? true, "Reduce Motion must cancel the result response")
            try assertFrame(sprite.contents, matches: sheet, row: resultCue.gesture.rawValue, column: 23)
        }
        view.display(WalkthroughRobotCue(step: .voice, beat: .action, replay: 1),
                     reducedMotion: false, facingLeft: true)
        view.stop()
        try expect(sprite.animationKeys()?.isEmpty ?? true, "Dismissing a guide must immediately stop its gesture")
        print("PASS: seven Blender performances, action and result tracks, target facing, Reduced Motion and dismissal")
    }
}
