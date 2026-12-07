import CoreGraphics

/// Articulates the registered Blender renders around joints in the original
/// model. All destinations use the same point space as drawing and hit testing.
struct IslandReminderRig {
    private static let modelScale: CGFloat = 33.8 / 362
    let atlas: IslandReminderAtlas
    init(atlas: IslandReminderAtlas) { self.atlas = atlas }

    private struct Arm {
        let side: CGFloat
        let shoulder, elbow, wrist, grip: CGPoint
        let upper, forearm, shoulderCap, elbowCap, wristCap, hand: IslandReminderSprite

        static let left = Arm(side: -1, shoulder: .init(x: 180.74, y: 261.24), elbow: .init(x: 132.8, y: 184.4),
                              wrist: .init(x: 136.92, y: 77.67), grip: .init(x: 130.62, y: 66.43),
                              upper: .leftUpper, forearm: .leftForearm, shoulderCap: .leftShoulder,
                              elbowCap: .leftElbow, wristCap: .leftWrist, hand: .leftHand)
        static let right = Arm(side: 1, shoulder: .init(x: 464.43, y: 272.99), elbow: .init(x: 535.88, y: 277.36),
                               wrist: .init(x: 528.89, y: 351.02), grip: .init(x: 524.15, y: 339.11),
                               upper: .rightUpper, forearm: .rightForearm, shoulderCap: .rightShoulder,
                               elbowCap: .rightElbow, wristCap: .rightWrist, hand: .rightHand)
    }

    func draw(_ pose: IslandReminderPose, at origin: CGPoint, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.interpolationQuality = .high
        context.translateBy(x: origin.x, y: origin.y)
        arm(.left, target: pose.leftHand, body: pose.body, in: context)
        arm(.right, target: pose.rightHand, body: pose.body, in: context)
        body(pose, in: context)
        clock(pose, in: context)
        pin(.leftHand, anchor: Arm.left.grip, at: pose.leftHand, angle: pose.gaze.x * 12, in: context)
        pin(.rightHand, anchor: Arm.right.grip, at: pose.rightHand, angle: -pose.gaze.x * 13, in: context)
    }

    private func arm(_ arm: Arm, target: CGPoint, body: CGPoint, in c: CGContext) {
        let shoulder = CGPoint(x: body.x + arm.side * 13, y: body.y + 8)
        let wrist = CGPoint(x: target.x - arm.side * 1.25, y: target.y + 1.1)
        let elbow = CGPoint(x: shoulder.x + (wrist.x - shoulder.x) * 0.49 + arm.side * 3.7,
                            y: shoulder.y + (wrist.y - shoulder.y) * 0.49 + 4.4)
        link(arm.upper, from: arm.shoulder, to: arm.elbow, start: shoulder, end: elbow, in: c)
        link(arm.forearm, from: arm.elbow, to: arm.wrist, start: elbow, end: wrist, in: c)
        pin(arm.shoulderCap, anchor: arm.shoulder, at: shoulder, in: c)
        pin(arm.elbowCap, anchor: arm.elbow, at: elbow, in: c)
        pin(arm.wristCap, anchor: arm.wrist, at: wrist, in: c)
    }

    private func pin(_ sprite: IslandReminderSprite, anchor: CGPoint, at position: CGPoint, angle: CGFloat = 0, in c: CGContext) {
        c.saveGState()
        c.translateBy(x: position.x, y: position.y)
        c.rotate(by: angle * .pi / 180)
        c.scaleBy(x: Self.modelScale, y: Self.modelScale)
        c.translateBy(x: -anchor.x, y: -anchor.y)
        atlas.draw(sprite, in: c)
        c.restoreGState()
    }

    private func link(_ sprite: IslandReminderSprite, from a: CGPoint, to b: CGPoint, start: CGPoint, end: CGPoint, in c: CGContext) {
        let sourceAngle = atan2(b.y - a.y, b.x - a.x)
        let angle = atan2(end.y - start.y, end.x - start.x)
        let scale = hypot(end.x - start.x, end.y - start.y) / hypot(b.x - a.x, b.y - a.y)
        c.saveGState()
        c.translateBy(x: start.x, y: start.y)
        c.rotate(by: angle)
        c.scaleBy(x: scale, y: Self.modelScale)
        c.rotate(by: -sourceAngle)
        c.translateBy(x: -a.x, y: -a.y)
        atlas.draw(sprite, in: c)
        c.restoreGState()
    }

    private func body(_ pose: IslandReminderPose, in c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: pose.body.x, y: pose.body.y)
        c.scaleBy(x: Self.modelScale, y: Self.modelScale)
        c.translateBy(x: -320.47, y: -185.15)
        rotate(.leftFoot, around: CGPoint(x: 246, y: 396), by: pose.kick, in: c)
        rotate(.rightFoot, around: CGPoint(x: 391, y: 397), by: -pose.kick * 0.72, in: c)
        atlas.draw(.torso, in: c)
        c.translateBy(x: 322.08, y: 297.83)
        c.rotate(by: pose.headTilt * .pi / 180)
        c.translateBy(x: -322.08, y: -297.83)
        atlas.draw(.headBare, in: c)
        eye(.leftEye, at: CGPoint(x: 240, y: 210), pose: pose, in: c)
        eye(.rightEye, at: CGPoint(x: 373, y: 215), pose: pose, in: c)
    }

    private func eye(_ eye: IslandReminderSprite, at center: CGPoint, pose: IslandReminderPose, in c: CGContext) {
        c.saveGState()
        c.translateBy(x: center.x + pose.gaze.x * 19, y: center.y + pose.gaze.y * 15)
        c.scaleBy(x: 1, y: pose.blink)
        c.translateBy(x: -center.x, y: -center.y)
        atlas.draw(eye, in: c)
        c.restoreGState()
    }

    private func clock(_ pose: IslandReminderPose, in c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: pose.dial.x, y: pose.dial.y)
        c.rotate(by: pose.dialTilt * .pi / 180)
        let scale: CGFloat = 45.66541 / 540
        c.scaleBy(x: scale, y: scale)
        c.translateBy(x: -263.266, y: -301.154)
        rotate(.clockLeft, around: CGPoint(x: 178.929, y: 164.641), by: -12 * pose.rattle, in: c)
        rotate(.clockRight, around: CGPoint(x: 360.717, y: 167.67), by: 12 * pose.rattle, in: c)
        rotate(.striker, around: CGPoint(x: 267.927, y: 142.434), by: 24 * pose.rattle, in: c)
        atlas.draw(.clockBody, in: c)
    }

    private func rotate(_ sprite: IslandReminderSprite, around pivot: CGPoint, by degrees: CGFloat, in c: CGContext) {
        c.saveGState()
        c.translateBy(x: pivot.x, y: pivot.y)
        c.rotate(by: degrees * .pi / 180)
        c.translateBy(x: -pivot.x, y: -pivot.y)
        atlas.draw(sprite, in: c)
        c.restoreGState()
    }
}
