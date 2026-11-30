import AppKit
import Foundation
import QuartzCore

@main
struct RobotMotionTests {
    @MainActor private static var checks = 0

    @MainActor private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "DaBinRobotMotionTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    @MainActor private static func layers(in layer: CALayer?) -> [CALayer] {
        guard let layer else { return [] }
        return [layer] + (layer.sublayers ?? []).flatMap { layers(in: $0) }
    }

    @MainActor private static func animationKeys(in robot: RobotCharacterView) -> [String] {
        layers(in: robot.layer).flatMap { $0.animationKeys() ?? [] }
    }

    /// Real compositor tracks must belong only to the current action. These
    /// checks also cover rapid input while a save's result remains on screen.
    @MainActor private static func verifyInteractionAnimationOwnership() throws {
        var reduceMotion = false
        let robot = RobotCharacterView(frame: NSRect(x: 0, y: 0, width: 64, height: 78),
                                       reduceMotion: { reduceMotion })
        robot.send(.reveal(.right))
        robot.send(.hover(true, pointer: .zero))
        try expect(!animationKeys(in: robot).contains { $0.hasPrefix("robot.reveal") },
                   "A pointer greeting takes ownership from entrance motion")
        robot.send(.saving(true))
        try expect(animationKeys(in: robot).contains { $0.hasPrefix("robot.digest") }
                   && !animationKeys(in: robot).contains { $0.hasPrefix("robot.greeting") },
                   "Saving cancels a greeting immediately and owns the intake animation")

        for result in [RobotCaptureResult.success, .partialSuccess, .failure] {
            robot.send(.result(result))
            let starts = robot.feedbackAnimationStartCount
            try expect(!animationKeys(in: robot).contains { $0.hasPrefix("robot.digest") },
                       "The completed save removes its chewing and intake tracks before feedback")
            for index in 0..<1_000 {
                robot.send(.hover(true, pointer: CGPoint(x: CGFloat(index % 11) / 10, y: 0.5)))
                robot.send(.acceptedDrag(false))
                robot.send(.saving(false))
            }
            try expect(robot.feedbackAnimationStartCount == starts,
                       "Pointer movement and drag completion never replay a \(result) reaction")
            robot.send(.acceptedDrag(true))
            try expect(robot.mood == .hungry && !animationKeys(in: robot).contains {
                $0.hasPrefix("robot.delight") || $0.hasPrefix("robot.partial") || $0.hasPrefix("robot.puzzled")
            }, "A new accepted drag immediately removes the previous result's animation")
            robot.send(.saving(true))
        }

        robot.send(.result(.success))
        robot.send(.feedbackExpired)
        guard let mouth = layers(in: robot.layer).first(where: { $0.name == "quietOrbit.mouth" }),
              let existingTrack = mouth.animation(forKey: "robot.mouth.expression"),
              let mouthTrack = existingTrack.copy() as? CAAnimation else {
            throw NSError(domain: "DaBinRobotMotionTests", code: 5,
                userInfo: [NSLocalizedDescriptionKey: "The rendered mouth must retain its feedback-expiry expression track"])
        }
        // Core Animation returns an immutable installed track. Mark a mutable
        // copy, then verify pointer input leaves that installed copy untouched.
        mouthTrack.speed = 0.75
        mouth.add(mouthTrack, forKey: "robot.mouth.expression")
        for index in 0..<1_000 {
            robot.send(.hover(true, pointer: CGPoint(x: CGFloat(index % 21) / 10 - 1, y: 0)))
        }
        try expect(mouth.animation(forKey: "robot.mouth.expression")?.speed == 0.75,
                   "Fast pointer input changes gaze without replacing the expression timeline")
        try expect(animationKeys(in: robot).count < 20 && !robot.hasActiveAmbientMotion,
                   "A thousand pointer updates retain bounded compositor work and no idle timer")

        reduceMotion = true
        robot.refreshMotionPreference()
        robot.send(.result(.success))
        let eyes = layers(in: robot.layer).filter { $0.name == "quietOrbit.eye.left" || $0.name == "quietOrbit.eye.right" }
        try expect(eyes.count == 2 && eyes.allSatisfy { abs($0.transform.m22 - 0.30) < 0.001 },
                   "Success keeps its happy eye expression after the gaze transform is applied")
        robot.send(.result(.failure))
        guard let left = eyes.first(where: { $0.name == "quietOrbit.eye.left" }),
              let right = eyes.first(where: { $0.name == "quietOrbit.eye.right" }) else {
            throw NSError(domain: "DaBinRobotMotionTests", code: 6,
                userInfo: [NSLocalizedDescriptionKey: "The rendered face must contain both canonical eye layers"])
        }
        try expect(abs(left.transform.m22 - 1) < 0.001 && abs(right.transform.m22 - 0.48) < 0.001,
                   "Failure keeps the asymmetric puzzled expression with Reduce Motion")
        try expect(animationKeys(in: robot).isEmpty,
                   "Reduce Motion removes all action tracks while retaining meaningful expressions")
        robot.applyCompanionPose(revealProgress: 1, pointer: .zero, entrance: .top)
        try expect(robot.mood == .curious(pointer: .zero),
                   "A new pointer encounter clears the preceding capture's result state")
        robot.send(.reveal(.top))
        try expect(robot.currentCompanionPose == nil,
                   "An explicit reveal can replace a companion pose for a held project sign")
        robot.stopMotion()
    }

    @MainActor private static func verifyManualReceiptReactions() throws {
        var reduced = false
        let frame = NSRect(x: 0, y: 0, width: 64, height: 78)
        let robot = RobotCharacterView(frame: frame, reduceMotion: { reduced })
        robot.send(.reveal(.top))
        let cases: [RobotReceiptReaction] = [.captionToss, .fileHug, .captionShuffle, .fileBalance, .captionToss]
        for reaction in cases {
            robot.send(.saving(true))
            robot.send(.result(.success), receiptContent: reaction.content)
            try expect(robot.currentReceiptReaction == reaction && robot.mood == .delighted,
                       "Each type rotates independently at the successful save")
            guard let token = layers(in: robot.layer).first(where: { $0.name == "receipt.token" }) as? CAShapeLayer,
                  let track = token.animation(forKey: "robot.delight.token") as? CAKeyframeAnimation,
                  let alpha = token.animation(forKey: "robot.delight.token-opacity") as? CAKeyframeAnimation,
                  let poses = track.values as? [NSValue], let times = track.keyTimes else {
                throw NSError(domain: "DaBinRobotMotionTests", code: 12,
                              userInfo: [NSLocalizedDescriptionKey: "The native receipt and its finite compositor tracks are missing"])
            }
            let beats = reaction.beats
            try expect(token.opacity == 0 && token.path != nil && alpha.values?.last as? Int == 0
                       && track.repeatCount == 0 && track.duration == reaction.duration && track.duration < 1.3,
                       "The prop disappears within the existing receipt lifetime without recurring work")
            try expect(times.map(\.doubleValue) == beats.map(\.time) && poses.count == beats.count
                       && times.first?.doubleValue == 0 && times.last?.doubleValue == 1,
                       "Every authored catch reaches the native token track at its scheduled beat")
            try expect(zip(poses, beats).allSatisfy { value, beat in
                let transform = value.caTransform3DValue
                let center = CGPoint(x: 32 + transform.m41, y: 55 + transform.m42)
                return abs(transform.m41 - beat.token.translation.x) < 0.001
                    && abs(transform.m42 - beat.token.translation.y) < 0.001
                    && frame.insetBy(dx: 9, dy: 9).contains(center)
            }, "Each receipt stays inside the existing character canvas")
            let keys = animationKeys(in: robot)
            try expect(["body", "head", "feet", "left-arm", "right-arm", "gaze-left", "gaze-right"].allSatisfy {
                keys.contains("robot.delight." + $0)
            } && robot.frame == frame, "The whole original rig participates without moving its hit target")
        }
        robot.send(.result(.partialSuccess), receiptContent: .file)
        try expect(robot.currentReceiptReaction == nil && !animationKeys(in: robot).contains {
            $0.hasPrefix("robot.delight")
        }, "Partial success retires the entire decorative receipt")
        robot.send(.result(.success), receiptContent: .file)
        robot.send(.result(.failure))
        try expect(robot.currentReceiptReaction == nil && robot.mood == .puzzled,
                   "Failure immediately takes ownership from a clean receipt")
        robot.send(.result(.success), receiptContent: .file)
        reduced = true
        robot.refreshMotionPreference()
        try expect(robot.currentReceiptReaction == nil && animationKeys(in: robot).isEmpty,
                   "Switching to reduced motion clears the page, gaze and hand animation immediately")
        robot.send(.result(.success), receiptContent: .caption)
        try expect(robot.mood == .delighted && robot.currentReceiptReaction == nil,
                   "Reduce Motion retains a still happy confirmation")
        robot.stopMotion()
    }

    @MainActor private static func verifyIslandRetreatMirroring() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        guard let orbit = QuietOrbitLayout(cameraIsland: CGRect(x: 88, y: 186, width: 144, height: 34),
            displayFrame: CGRect(x: 0, y: 0, width: 320, height: 220)) else {
            throw NSError(domain: "DaBinRobotMotionTests", code: 8)
        }
        for perch in [QuietOrbitPerch.left, .right] {
            let stage = NSView(frame: CGRect(origin: .zero, size: orbit.panelFrame.size))
            stage.wantsLayer = true
            let robot = RobotView(frame: stage.bounds, reduceMotion: { false })
            stage.addSubview(robot)
            let host = NSWindow(contentRect: CGRect(x: -10000, y: -10000,
                width: stage.bounds.width, height: stage.bounds.height),
                styleMask: [.borderless], backing: .buffered, defer: false)
            host.isReleasedWhenClosed = false
            host.contentView = stage
            host.orderFront(nil)
            defer {
                robot.stopFeedback()
                host.orderOut(nil)
                host.contentView = nil
                host.close()
            }
            robot.presentCompanion(from: .left, orbit: orbit, perch: perch)
            guard let renderer = robot.subviews.compactMap({ $0 as? RobotCharacterView }).first,
                  let art = layers(in: renderer.layer).first(where: { $0.name == "robot.artwork" }),
                  let head = layers(in: renderer.layer).first(where: { $0.name == "quietOrbit.head" }) else {
                throw NSError(domain: "DaBinRobotMotionTests", code: 9,
                    userInfo: [NSLocalizedDescriptionKey: "The island fixture requires the actual artwork and head layers"])
            }
            let interactionBounds = robot.interactionBounds
            var headCenters: [CGFloat] = []
            for progress in [CGFloat(1), 0.3] {
                robot.updateCompanion(.init(phase: progress == 1 ? .reaching : .retreating,
                                            progress: progress, pointer: .zero))
                // Assigning even the same native frame used to erase the flip.
                let frame = renderer.frame
                renderer.frame = frame
                robot.needsLayout = true
                stage.layoutSubtreeIfNeeded()
                try expect(renderer.isArtworkMirrored == perch.isMirrored
                           && (art.transform.m11 < 0) == perch.isMirrored,
                           "\(perch) keeps its artwork orientation after native frame and layout updates")
                try expect(renderer.layer?.transform.m11 == 1 && robot.interactionBounds == interactionBounds,
                           "\(perch) reflection leaves AppKit geometry and the click target unchanged")
                for layer in layers(in: stage.layer) { layer.removeAllAnimations() }
                CATransaction.flush()
                guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                    pixelsWide: Int(stage.bounds.width * 2), pixelsHigh: Int(stage.bounds.height * 2),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                    throw NSError(domain: "DaBinRobotMotionTests", code: 10)
                }
                bitmap.size = stage.bounds.size
                stage.cacheDisplay(in: stage.bounds, to: bitmap)
                try expect((art.transform.m11 < 0) == perch.isMirrored,
                           "\(perch) keeps the same reflection after native rasterization")
                headCenters.append(head.convert(CGPoint(x: 32, y: 34), to: stage.layer).x)
            }
            try expect(perch == .left ? headCenters[1] > headCenters[0] : headCenters[1] < headCenters[0],
                       "\(perch) retreats toward the camera housing, never toward the outer stage edge")
            robot.present(from: .right)
            try expect(!renderer.isArtworkMirrored && art.transform.m11 > 0,
                       "Returning from \(perch) to an external corner clears the artwork reflection")
        }
    }

    @MainActor private static func verifyFollowingTheIslandEdge() throws {
        let camera = CGRect(x: 590, y: 868, width: 185, height: 32)
        let display = CGRect(x: -200, y: 0, width: 1800, height: 900)
        let layout = QuietOrbitLayout(cameraIsland: camera, displayFrame: display)!
        let route = QuietOrbitEdgeRoute(layout: layout)
        for perch in QuietOrbitPerch.allCases {
            let actual = route.pose(at: route.distance(for: perch))
            try expect(actual.perch == perch && actual.artwork == layout.visibleRobotFrame(for: perch),
                       "The housing route passes exactly through the native \(perch) perch")
        }

        var reduced = false
        let robot = RobotView(frame: CGRect(origin: .zero, size: layout.panelFrame.size), reduceMotion: { reduced })
        robot.presentCompanion(from: .left, orbit: layout, perch: .left)
        let target = CGPoint(x: camera.maxX, y: camera.midY)
        let snapshot = RobotCompanionEncounter.Snapshot(phase: .reaching, progress: 1, pointer: CGPoint(x: 1, y: 0))
        let initial = robot.bodyBounds
        var previous = initial
        var crossedMiddle = false
        for tick in 0...38 {
            robot.updateCompanion(snapshot, following: target, at: Double(tick) * 0.1)
            let actual = robot.bodyBounds
            try expect(actual.size == initial.size && actual.midX >= previous.midX,
                       "Tracing clockwise moves around the housing at the installed size")
            try expect(hypot(actual.midX - previous.midX, actual.midY - previous.midY) <= 12.501,
                       "Artwork travel stays within 125 points/second even around a housing corner")
            if abs(actual.midX - layout.cameraFrameInPanel.midX) < 16 {
                crossedMiddle = true
                try expect(actual.midY < layout.cameraFrameInPanel.minY, "The crossing takes the exposed underside")
            }
            previous = actual
        }
        try expect(crossedMiddle && robot.bodyBounds.midX > initial.midX
                   && robot.bodyBounds.minX >= layout.cameraFrameInPanel.minX
                   && robot.bodyBounds.maxX <= layout.cameraFrameInPanel.maxX
                   && robot.bodyBounds.maxY < layout.cameraFrameInPanel.minY,
                   "The same encounter follows the pointer in its centered underside lane without entering either menu-bar side")
        try expect(!robot.containsInteraction(CGPoint(x: layout.cameraFrameInPanel.midX, y: layout.cameraFrameInPanel.midY)),
                   "The camera remains pass-through during travel")
        let held = robot.bodyBounds
        robot.updateCompanion(snapshot, at: 4)
        try expect(robot.bodyBounds == held, "A pointer on the robot pins the click destination")
        let reverse = CGPoint(x: camera.minX, y: camera.midY)
        for tick in 41...50 { robot.updateCompanion(snapshot, following: reverse, at: Double(tick) * 0.1) }
        try expect(robot.bodyBounds.midX < held.midX - 20, "A reversal follows the same lip back")
        reduced = true
        robot.refreshMotionPreference()
        let quiet = robot.bodyBounds
        robot.updateCompanion(snapshot, following: reverse, at: 5.2)
        try expect(quiet == robot.bodyBounds, "Reduce Motion retains a stationary, accessible perch")
        robot.stopFeedback()
    }

    @MainActor private static func verifyIslandHandoff() throws {
        let housing = CGRect(x: 88, y: 186, width: 144, height: 34)
        let display = CGRect(x: 0, y: 0, width: 320, height: 220)
        let orbit = QuietOrbitLayout(cameraIsland: housing, displayFrame: display)!
        for perch in QuietOrbitPerch.allCases {
            let robot = RobotView(frame: CGRect(origin: .zero, size: orbit.panelFrame.size),
                                  reduceMotion: { false })
            robot.presentCompanion(from: .top, orbit: orbit, perch: perch)
            let renderer = robot.subviews.compactMap { $0 as? RobotCharacterView }.first!
            let tucked = orbit.robotFrame(for: perch, hidden: true, local: true)
            let origin = renderer.currentCompanionPose!.body.translation
            let scale = renderer.frame.width / 64
            let dx = origin.x * scale * (perch.isMirrored ? -1 : 1)
            try expect(abs(renderer.frame.midX + dx - tucked.midX) < 0.001
                       && abs(renderer.frame.midY - origin.y * scale - tucked.midY) < 0.001,
                       "\(perch) starts at the camera's measured tucked position")
            try expect(!renderer.hasActiveCompanionAnimations,
                       "\(perch) installs the concealed pose before the first visible frame")
            let target = robot.interactionBounds
            func sample(_ progress: CGFloat, _ phase: RobotCompanionEncounter.Phase) -> CGRect {
                robot.updateCompanion(.init(phase: phase, progress: progress, pointer: .zero))
                return robot.transitionBodyBounds
            }
            let peek = sample(0.18, .peeking)
            let eyes = layers(in: renderer.layer).compactMap { $0 as? CAShapeLayer }
                .filter { $0.name?.hasPrefix("robot.companion.peek-eye") == true }
                .reduce(CGRect.null) { $0.union($1.convert($1.path!.boundingBoxOfPath, to: robot.layer)) }
            try expect(peek.width > 0 && abs(peek.midX - eyes.midX) < 0.001
                       && abs(peek.midY - eyes.midY) < 0.001,
                       "\(perch) clicking an eyes-only peek starts from the actual eyes")
            let open = sample(1, .reaching)
            let actual = RobotCharacterView.transitionArtworkFrame(in: renderer.frame, mirrored: perch.isMirrored)
            try expect(abs(open.midX - actual.midX) < 0.001 && abs(open.midY - actual.midY) < 0.001
                       && abs(open.width - actual.width) < 0.001 && abs(open.height - actual.height) < 0.001,
                       "\(perch) fully emerged handoff matches the artwork, including its mirror")
            let retreat = sample(0.47, .retreating)
            _ = sample(0.30, .retreating)
            let reversed = sample(0.47, .climbing)
            try expect(retreat == reversed && retreat.width > peek.width && retreat != open
                       && robot.interactionBounds == target,
                       "\(perch) reversal follows the same visible path without moving the click target")
            robot.stopFeedback()
        }
    }

    /// Offscreen synthetic stages exercise the production renderer and mask.
    /// They never read the desktop, clipboard, capture archive or installed app.
    @MainActor private static func renderCompanionFixtures() throws {
        guard let path = ProcessInfo.processInfo.environment["DABIN_COMPANION_QA_OUTPUT"] else { return }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        let display = CGRect(x: 0, y: 0, width: 320, height: 220)
        let housing = CGRect(x: 88, y: 186, width: 144, height: 34)
        let orbit = QuietOrbitLayout(cameraIsland: housing, displayFrame: display)!
        var files: [String] = []
        let placements: [(String, QuietOrbitPerch?, RobotEntrance)] = [
            ("island-bottom", .bottom, .top), ("island-right", .right, .left),
            ("island-left", .left, .left), ("screen-left", nil, .left), ("screen-right", nil, .right)
        ]
        func removeAnimations(_ target: CALayer?) {
            guard let target else { return }
            target.removeAllAnimations()
            for child in target.sublayers ?? [] { removeAnimations(child) }
        }
        func raster(_ view: NSView) throws -> NSBitmapImageRep {
            view.layoutSubtreeIfNeeded()
            removeAnimations(view.layer)
            CATransaction.flush()
            view.displayIfNeeded()
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                throw NSError(domain: "DaBinRobotMotionTests", code: 2)
            }
            bitmap.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return bitmap
        }
        for theme in ["light", "dark"] {
            for (placement, perch, entrance) in placements {
                let size = perch == nil ? CGSize(width: 160, height: 120) : orbit.panelFrame.size
                let stage = NSView(frame: CGRect(origin: .zero, size: size))
                stage.wantsLayer = true
                stage.layer?.backgroundColor = (theme == "light"
                    ? NSColor(calibratedWhite: 0.96, alpha: 1)
                    : NSColor(calibratedWhite: 0.09, alpha: 1)).cgColor
                let hardware = CALayer()
                hardware.backgroundColor = NSColor.black.cgColor
                hardware.cornerRadius = 4
                if perch != nil { hardware.frame = orbit.cameraFrameInPanel }
                else { hardware.frame = CGRect(x: entrance == .left ? 0 : size.width - 8,
                                               y: 0, width: 8, height: size.height) }
                stage.layer?.addSublayer(hardware)
                let robot = RobotView(frame: perch == nil
                    ? CGRect(x: entrance == .left ? 0 : size.width - 72, y: 16, width: 72, height: 88)
                    : stage.bounds, reduceMotion: { false })
                stage.addSubview(robot)
                let host = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: size.width, height: size.height),
                                    styleMask: [.borderless], backing: .buffered, defer: false)
                host.isReleasedWhenClosed = false
                host.contentView = stage
                host.appearance = NSAppearance(named: theme == "light" ? .aqua : .darkAqua)
                host.orderFront(nil)
                if let perch { robot.presentCompanion(from: entrance, orbit: orbit, perch: perch) }
                else { robot.presentCompanion(from: entrance) }
                let fixedTarget = robot.interactionBounds
                var firstRaster: Data?
                for (label, progress, pointer, expressionOnly) in [
                    ("peek", CGFloat(0.18), CGPoint(x: 0.7, y: -0.2), false),
                    ("climb", CGFloat(0.48), CGPoint(x: 0.7, y: -0.2), false),
                    ("reach", CGFloat(1), CGPoint(x: 0.7, y: -0.2), false),
                    ("retreat", CGFloat(0.30), CGPoint(x: -0.9, y: 0.5), false),
                    ("quiet", CGFloat(1), CGPoint(x: 0.7, y: -0.2), true)
                ] {
                    let snapshot = RobotCompanionEncounter.Snapshot(phase: label == "retreat" ? .retreating : .reaching,
                        progress: progress, pointer: pointer)
                    robot.updateCompanion(snapshot)
                    guard let character = robot.subviews.compactMap({ $0 as? RobotCharacterView }).first,
                          let pose = character.currentCompanionPose else {
                        throw NSError(domain: "DaBinRobotMotionTests", code: 3)
                    }
                    if expressionOnly {
                        character.applyCompanionPose(revealProgress: progress, pointer: pointer, entrance: entrance,
                            expressionOnly: true, duration: 0,
                            gripPoint: pose.grippingHandIndex == 0 ? pose.leftHand : pose.rightHand)
                    }
                    try expect(robot.interactionBounds == fixedTarget,
                               "\(placement) \(label) keeps the production click target steady")
                    let bitmap = try raster(stage)
                    guard let png = bitmap.representation(using: .png, properties: [:]) else {
                        throw NSError(domain: "DaBinRobotMotionTests", code: 4)
                    }
                    if label == "peek" { firstRaster = png }
                    if label == "reach" {
                        try expect(png != firstRaster && png.count > 400,
                                   "\(placement) full-body acting produces a distinct native raster after the eyes-only peek")
                    }
                    let name = "\(theme)-\(placement)-\(label)@2x.png"
                    try png.write(to: output.appendingPathComponent(name), options: .atomic)
                    files.append(name)
                }
                robot.stopFeedback()
                host.orderOut(nil)
                host.contentView = nil
                host.close()
            }
        }
        try JSONSerialization.data(withJSONObject: ["files": files, "pixelScale": 2,
            "source": "Production RobotView and RobotCharacterView in isolated synthetic stages",
            "privacy": "No desktop pixels, clipboard or saved captures accessed"], options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("companion-renders.json"), options: .atomic)
    }

    @MainActor static func main() throws {
        var state = RobotMotionState()
        try expect(state.mood == .hidden && !state.isVisible, "A new robot starts hidden")

        state.send(.reveal(.top))
        try expect(state.mood == .idle && state.isVisible && state.entrance == .top,
                   "Top reveal enters the idle camera-island pose")
        state.send(.hover(true, pointer: CGPoint(x: 4, y: -3)))
        try expect(state.mood == .curious(pointer: CGPoint(x: 1, y: -1)),
                   "Pointer gaze clamps to the normalized face range")
        state.send(.acceptedDrag(true))
        try expect(state.mood == .hungry && state.isAcceptingDrag,
                   "An accepted drag takes priority over hover")
        state.send(.saving(true))
        try expect(state.mood == .digesting && state.isSaving && !state.isAcceptingDrag,
                   "Saving takes priority and clears drag anticipation")
        state.send(.result(.success))
        try expect(state.mood == .delighted && !state.isSaving,
                   "A successful capture becomes a delighted result")
        state.send(.hover(false))
        try expect(state.mood == .delighted, "Result feedback remains higher priority than hover")
        state.send(.feedbackExpired)
        try expect(state.mood == .idle, "Expired feedback settles to idle")

        state.send(.result(.partialSuccess))
        try expect(state.mood == .partialSuccess, "Partial import has its own friendly shrug")
        state.send(.acceptedDrag(true))
        try expect(state.mood == .hungry, "A new drag cancels stale result feedback")
        state.send(.acceptedDrag(false))
        state.send(.result(.failure))
        try expect(state.mood == .puzzled, "A failed import uses the puzzled state")
        state.send(.saving(true))
        try expect(state.mood == .digesting, "A new save cancels stale failure feedback")
        state.send(.hide)
        try expect(state.mood == .hidden && !state.isVisible && !state.isHovered
                   && !state.isAcceptingDrag && !state.isSaving && state.result == nil,
                   "Hide clears every transient interaction state")

        for entrance in RobotEntrance.allCases {
            let reveal = RobotMotionDescriptor.make(for: .reveal(entrance), reduceMotion: false)
            try expect(reveal.isAnimated && reveal.duration == 0.30 && reveal.usesKeyframes,
                       "\(entrance.rawValue) reveal uses the short spring motion")
            try expect(reveal.initialBody.translation == entrance.hiddenTranslation,
                       "\(entrance.rawValue) reveal starts behind its matching edge")
            let reduced = RobotMotionDescriptor.make(for: .reveal(entrance), reduceMotion: true)
            try expect(!reduced.isAnimated && reduced.duration == 0 && reduced.initialBody == .identity,
                       "Reduce Motion removes \(entrance.rawValue) travel and spring")
        }

        let curious = RobotMotionDescriptor.make(for: .mood(.curious(pointer: CGPoint(x: 0.8, y: -0.5))),
                                                  reduceMotion: false)
        try expect(curious.pupilOffset.x > 0 && curious.pupilOffset.y < 0
                   && curious.rightArm.rotationDegrees > 0,
                   "Curious pose follows the pointer and gives one greeting wave")
        let hungry = RobotMotionDescriptor.make(for: .mood(.hungry), reduceMotion: false)
        try expect(hungry.lid.translation.y < 0 && hungry.leftArm.rotationDegrees < 0
                   && hungry.rightArm.rotationDegrees > 0,
                   "Hungry pose opens the lid and raises both arms")
        let digesting = RobotMotionDescriptor.make(for: .mood(.digesting), reduceMotion: false)
        try expect(digesting.usesKeyframes && digesting.intakeProgress == 1 && digesting.duration == 0.66,
                   "Digesting uses the card and two-chew sequence")
        let delighted = RobotMotionDescriptor.make(for: .mood(.delighted), reduceMotion: false)
        try expect(delighted.usesKeyframes && delighted.body.translation.y < 0
                   && delighted.shadowScale < 1,
                   "Success lifts the robot into a short happy hop")
        let reducedHungry = RobotMotionDescriptor.make(for: .mood(.hungry), reduceMotion: true)
        try expect(!reducedHungry.isAnimated && reducedHungry.body == .identity
                   && reducedHungry.leftArm == .identity && reducedHungry.rightArm == .identity,
                   "Reduce Motion retains an instant expression without body or arm movement")

        for entrance in RobotEntrance.allCases {
            let concealed = RobotCompanionPose.make(revealProgress: 0, pointer: .zero,
                                                    entrance: entrance, expressionOnly: false)
            let eyes = RobotCompanionPose.make(revealProgress: 0.18, pointer: CGPoint(x: 0.6, y: -0.3),
                                               entrance: entrance, expressionOnly: false)
            let head = RobotCompanionPose.make(revealProgress: 0.40, pointer: .zero,
                                               entrance: entrance, expressionOnly: false)
            let weight = RobotCompanionPose.make(revealProgress: 0.48, pointer: .zero,
                                                 entrance: entrance, expressionOnly: false)
            let settled = RobotCompanionPose.make(revealProgress: 1, pointer: .zero,
                                                  entrance: entrance, expressionOnly: false)
            try expect(concealed.headOpacity == 0 && concealed.torsoOpacity == 0 && concealed.peekEyeOpacity == 0,
                       "\(entrance) encounter starts completely concealed")
            try expect(eyes.peekEyeOpacity > 0.9 && eyes.headOpacity == 0 && eyes.torsoOpacity == 0,
                       "\(entrance) eyes peek before any head or torso is revealed")
            try expect(head.headOpacity > 0 && head.torsoOpacity == 0,
                       "\(entrance) head emerges before the supporting torso")
            try expect(weight.body.scaleY < 0.98 && weight.body.scaleX > 1.01,
                       "\(entrance) climb anticipates with compressed weight")
            try expect(abs(settled.body.translation.x) < 0.001 && abs(settled.body.translation.y) < 0.001
                       && abs(settled.body.scaleX - 1) < 0.001 && abs(settled.body.scaleY - 1) < 0.001,
                       "\(entrance) weight settles gently into a neutral body")
            try expect(settled.headOpacity == 1 && settled.torsoOpacity == 1 && settled.handOpacity == 1
                       && settled.peekEyeOpacity == 0,
                       "\(entrance) full reveal switches from peeking eyes to the complete character")

            let fixedGrip = CGPoint(x: entrance == .right ? 58 : 6, y: 17)
            let first = RobotCompanionPose.make(revealProgress: 0.70, pointer: CGPoint(x: -1, y: -1),
                                                entrance: entrance, expressionOnly: false, gripPoint: fixedGrip)
            let second = RobotCompanionPose.make(revealProgress: 1, pointer: CGPoint(x: 1, y: 1),
                                                 entrance: entrance, expressionOnly: false, gripPoint: fixedGrip)
            let firstGrip = first.grippingHandIndex == 0 ? first.leftHand : first.rightHand
            let secondGrip = second.grippingHandIndex == 0 ? second.leftHand : second.rightHand
            let firstReach = first.grippingHandIndex == 0 ? first.rightHand : first.leftHand
            let secondReach = second.grippingHandIndex == 0 ? second.rightHand : second.leftHand
            try expect(firstGrip == fixedGrip && secondGrip == fixedGrip,
                       "\(entrance) grip remains attached to the same physical edge during weight and gaze changes")
            try expect(firstReach != secondReach && second.gaze.x > first.gaze.x && second.gaze.y > first.gaze.y,
                       "\(entrance) the free hand, head and gaze respond to the cursor without relocating the grip")
            try expect(second.grippingHandIndex == (entrance == .right ? 1 : 0),
                       "\(entrance) uses the hand nearest the chosen edge as its grip")

            for x: CGFloat in [-1, 0, 1] {
                for y: CGFloat in [-1, 0, 1] {
                    let edgeReach = RobotCompanionPose.make(revealProgress: 1,
                        pointer: CGPoint(x: x, y: y), entrance: entrance, expressionOnly: false)
                    let palm = edgeReach.grippingHandIndex == 0 ? edgeReach.rightHand : edgeReach.leftHand
                    try expect(palm.x >= 3 && palm.x <= 61 && palm.y >= 3 && palm.y <= 75,
                               "\(entrance) reaching toward every cursor direction retains room for the complete palm in the fixed stage")
                }
            }

            let still = RobotCompanionPose.make(revealProgress: 0.6, pointer: CGPoint(x: 0.8, y: 0.6),
                                                entrance: entrance, expressionOnly: true)
            try expect(still.isExpressionOnly && still.body == .identity && still.head == .identity
                       && still.feet == .identity && still.handOpacity == 0 && still.eyeBrightness > 1,
                       "\(entrance) Quiet Mode and Reduce Motion retain only a simple bright expression")
        }
        let invalidPose = RobotCompanionPose.make(revealProgress: CGFloat.infinity,
            pointer: CGPoint(x: CGFloat.nan, y: -CGFloat.infinity), entrance: .top, expressionOnly: false,
            gripPoint: CGPoint(x: CGFloat.nan, y: CGFloat.infinity))
        try expect(invalidPose.headOpacity == 0 && invalidPose.body == .identity
                   && invalidPose.leftHand.x.isFinite && invalidPose.rightHand.y.isFinite,
                   "Invalid approach geometry cannot create an unbounded compositor transform")

        let animated = RobotCharacterView(frame: NSRect(x: 0, y: 0, width: 64, height: 78),
                                          reduceMotion: { false })
        animated.layoutSubtreeIfNeeded()
        animated.send(.reveal(.left))
        try expect(animated.mood == .idle && !animated.hasActiveAmbientMotion,
                   "Quiet Orbit remains still without idle rendering timers")
        animated.send(.hover(true, pointer: CGPoint(x: 0.4, y: 0.2)))
        try expect(animated.mood == .curious(pointer: CGPoint(x: 0.4, y: 0.2)),
                   "Character view exposes its curious pointer state")
        animated.send(.acceptedDrag(true))
        try expect(animated.mood == .hungry, "Character view reacts before a drop is committed")
        animated.send(.saving(true))
        try expect(animated.mood == .digesting, "Character view begins chewing while an import saves")
        animated.send(.result(.success))
        try expect(animated.mood == .delighted, "Character view hops after a successful import")
        animated.send(.feedbackExpired)
        try expect(animated.mood == .curious(pointer: CGPoint(x: 0.4, y: 0.2)),
                   "Feedback expiry returns to the still-active hover expression")
        animated.stopMotion()
        try expect(animated.mood == .hidden && !animated.hasActiveAmbientMotion,
                   "Stopping the character cancels ambient work and hides its state")

        let fixedCharacterFrame = animated.frame
        animated.applyCompanionPose(revealProgress: 0.18, pointer: CGPoint(x: 0.4, y: -0.2),
                                    entrance: .top, duration: 0)
        try expect(animated.currentCompanionPose?.peekEyeOpacity == 1
                   && animated.mood == .curious(pointer: CGPoint(x: 0.4, y: -0.2)),
                   "The native renderer exposes an eyes-first curious encounter")
        animated.applyCompanionPose(revealProgress: 1, pointer: CGPoint(x: -0.7, y: 0.3),
                                    entrance: .left, duration: 0, gripPoint: CGPoint(x: 8, y: 19))
        try expect(animated.frame == fixedCharacterFrame && animated.currentCompanionPose?.leftHand == CGPoint(x: 8, y: 19),
                   "Whole-body acting preserves the fixed native frame while its stage-space hand grips the edge")
        animated.applyCompanionPose(revealProgress: 0.55, pointer: .zero, entrance: .left, duration: 0.15)
        try expect(animated.hasActiveCompanionAnimations,
                   "An ordinary approach interpolates finite compositor poses")
        animated.applyCompanionPose(revealProgress: 0.55, pointer: .zero, entrance: .left, expressionOnly: true)
        try expect(!animated.hasActiveCompanionAnimations && animated.currentCompanionPose?.body == .identity,
                   "Quiet Mode interrupts an in-flight approach and cancels its compositor movement")
        animated.send(.saving(true))
        try expect(animated.currentCompanionPose == nil && animated.mood == .digesting,
                   "A capture immediately interrupts the invitation and restores ordinary save rendering")
        animated.applyCompanionPose(revealProgress: 0, pointer: .zero, entrance: .left, duration: 0)
        try expect(animated.mood == .hidden && animated.currentCompanionPose?.headOpacity == 0,
                   "A completed retreat clears the semantic hover state")
        animated.stopMotion()
        try expect(animated.currentCompanionPose == nil && !animated.hasActiveAmbientMotion,
                   "Closing the surface cancels every invitation pose")

        let reduced = RobotCharacterView(frame: NSRect(x: 0, y: 0, width: 64, height: 78),
                                         reduceMotion: { true })
        reduced.send(.reveal(.top))
        try expect(reduced.mood == .idle && !reduced.hasActiveAmbientMotion,
                   "Reduced-motion character appears without scheduling ambient animation")
        reduced.send(.acceptedDrag(true))
        reduced.send(.saving(true))
        reduced.send(.result(.failure))
        try expect(reduced.mood == .puzzled && !reduced.hasActiveAmbientMotion,
                   "Reduced-motion character keeps meaningful states without looping motion")
        reduced.applyCompanionPose(revealProgress: 0.65, pointer: CGPoint(x: 1, y: -1), entrance: .right)
        try expect(reduced.currentCompanionPose?.isExpressionOnly == true
                   && reduced.currentCompanionPose?.body == .identity
                   && reduced.currentCompanionPose?.feet == .identity && !reduced.hasActiveCompanionAnimations,
                   "The renderer's Reduce Motion provider independently removes invitation travel and foot movement")
        reduced.stopMotion()

        let target = RobotView(frame: NSRect(x: 0, y: 0, width: 72, height: 88), reduceMotion: { true })
        target.present(from: .top)
        try expect(target.isPresented && target.mood == .idle,
                   "Robot interaction surface forwards camera-island reveal")
        target.isSaving = true
        try expect(target.mood == .digesting, "Robot interaction surface forwards busy state")
        target.isSaving = false
        target.digest(success: true)
        try expect(target.mood == .delighted, "Robot interaction surface forwards save results")
        guard let badge = target.subviews.compactMap({ $0 as? NSTextField }).first else {
            throw NSError(domain: "DaBinRobotMotionTests", code: 7,
                userInfo: [NSLocalizedDescriptionKey: "The robot interaction view must contain its feedback badge"])
        }
        try expect(badge.stringValue == "✓", "A completed capture shows its success badge")
        target.isSaving = true
        try expect(target.mood == .digesting && badge.stringValue == "…",
                   "A new save clears the old success badge immediately")
        target.isSaving = false
        target.digest(success: false)
        target.hideCharacter()
        try expect(badge.isHidden, "Hiding the robot clears pending feedback and its badge")
        try expect(!target.isPresented && target.mood == .hidden,
                   "Robot interaction surface hides and clears character work")
        target.stopFeedback()

        try verifyInteractionAnimationOwnership()
        try verifyManualReceiptReactions()
        try verifyIslandRetreatMirroring()
        try verifyFollowingTheIslandEdge()
        try verifyIslandHandoff()
        try renderCompanionFixtures()

        print("PASS: \(checks) robot motion and personality checks")
    }
}
