import Foundation
import SwiftUI

/// Relationship identity and visible, content-safe geometry are tested without
/// launching a window or touching the user's archive or pasteboard.
@main @MainActor struct OrbitThreadConnectionsTests {
    private static var checks = 0
    private static let group = "fictional-turn"
    private static let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else {
            throw NSError(domain: "OrbitThreadConnectionsTests", code: checks,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    private static func node(_ id: String, _ role: OrbitThreadNodeRole, y: CGFloat,
                             height: CGFloat = 100, x: CGFloat = 24,
                             group: String = "fictional-turn") -> OrbitThreadConnectionNode {
        OrbitThreadConnectionNode(group: group, id: id, role: role,
                                  frame: CGRect(x: x, y: y, width: 360 - x, height: height))
    }

    private static func geometry(_ nodes: [OrbitThreadConnectionNode], bounds: CGRect = CGRect(x: 0, y: 0, width: 400, height: 800)) -> OrbitThreadConnectionGeometry {
        OrbitThreadConnectionGeometry(group: group, nodes: nodes, bounds: bounds)
    }

    private static func expectEmpty(_ nodes: [OrbitThreadConnectionNode], bounds: CGRect = CGRect(x: 0, y: 0, width: 400, height: 800),
                                    _ reason: String) throws {
        let value = geometry(nodes, bounds: bounds)
        try expect(value.branches.isEmpty && value.path.isEmpty, reason)
    }

    private static func assertVisibleAndSafe(_ value: OrbitThreadConnectionGeometry, in bounds: CGRect) throws {
        try expect(!value.path.isEmpty && value.branches.count >= 2, "A real prompt/output relationship is visible")
        let stroke = value.path.strokedPath(StrokeStyle(lineWidth: OrbitThreadConnectionGeometry.lineWidth,
                                                       lineCap: .round, lineJoin: .round))
        try expect(bounds.insetBy(dx: -0.001, dy: -0.001).contains(stroke.boundingRect),
                   "The complete visible stroke stays within the measured reading area")
        var closesSubpath = false
        value.path.forEach { element in
            if case .closeSubpath = element { closesSubpath = true }
        }
        try expect(!closesSubpath, "Prompt/file connections use open lines without a filled contour")
        guard let first = value.branches.first, let last = value.branches.last else { return }
        for y in stride(from: first.terminal.y + first.cornerRadius,
                        through: last.terminal.y - last.cornerRadius, by: 0.5) {
            try expect(stroke.contains(CGPoint(x: value.spineCenterX, y: y)),
                       "The spine stays visually continuous between every exact endpoint")
            if value.branches.allSatisfy({ abs($0.terminal.y - y) > $0.cornerRadius + 2 }) {
                try expect(!stroke.contains(CGPoint(x: value.spineCenterX - 2, y: y))
                    && !stroke.contains(CGPoint(x: value.spineCenterX + 2, y: y)),
                           "The spine remains a thin line between card joins")
            }
        }
        for branch in value.branches {
            let edgeX = branch.cardFrame.minX - 0.1
            try expect(stroke.contains(CGPoint(x: edgeX, y: branch.terminal.y)),
                       "The line reaches the actual card edge without a detached gap")
            try expect(!stroke.contains(CGPoint(x: edgeX, y: branch.terminal.y - 2))
                && !stroke.contains(CGPoint(x: edgeX, y: branch.terminal.y + 2)),
                       "Every card join remains thin instead of flaring into the card")
            for y in stride(from: branch.cardFrame.minY, to: branch.cardFrame.maxY, by: 2) {
                try expect(!stroke.contains(CGPoint(x: branch.cardFrame.minX + 6, y: y)),
                           "The connector never covers card text, previews or controls")
            }
        }
    }

    static func main() throws {
        let producer = node("prompt", .prompt, y: 10, height: 150)
        let outputs = [node("cover.pdf", .output, y: 200, height: 180),
                       node("caption.txt", .output, y: 400),
                       node("social.png", .output, y: 530)]
        let value = geometry([producer] + outputs)
        try expect(value.branches.map(\.id) == ["prompt", "cover.pdf", "caption.txt", "social.png"],
                   "Only exact grouped nodes are connected in their current vertical order")
        try assertVisibleAndSafe(value, in: bounds)

        let reversed = geometry([node("prompt", .prompt, y: 500), node("cover.pdf", .output, y: 20)])
        try expect(reversed.branches.map(\.role) == [.output, .prompt],
                   "Preview-first cards connect correctly when the file precedes its prompt")
        try assertVisibleAndSafe(reversed, in: bounds)

        let foreign = [node("foreign-prompt", .prompt, y: 50, group: "other-client"),
                       node("foreign-output", .output, y: 90, group: "other-client")]
        try expect(geometry([producer] + outputs + foreign).branches.map(\.id) == value.branches.map(\.id),
                   "Another project's endpoints cannot join this receipt, even when their geometry overlaps")
        try expectEmpty([producer, node("foreign", .output, y: 300, group: "other-client")],
                        "A producing prompt cannot adopt an output from another group")
        try expectEmpty(outputs, "Files with no saved producing prompt have no invented relationship")
        try expectEmpty([producer], "A prompt with no mounted file has no dangling connection")
        try expectEmpty([producer, node("another-prompt", .prompt, y: 170), outputs[1]],
                        "Two prompts in one lane are ambiguous and fail closed")
        try expectEmpty([producer, outputs[0], node("cover.pdf", .output, y: 420)],
                        "Conflicting duplicate capture identities cannot silently merge")
        try expect(geometry([producer, outputs[0], outputs[0]]).branches.count == 2,
                   "An identical repeated preference does not duplicate the connection")

        for bad in [CGRect.zero, CGRect.null, CGRect.infinite,
                    CGRect(x: 24, y: 10, width: -20, height: 30),
                    CGRect(x: 24, y: 10, width: 20, height: -30),
                    CGRect(x: CGFloat.nan, y: 10, width: 20, height: 30),
                    CGRect(x: 24, y: CGFloat.infinity, width: 20, height: 30),
                    CGRect(x: CGFloat.greatestFiniteMagnitude, y: 10, width: CGFloat.greatestFiniteMagnitude, height: 30),
                    CGRect(x: 8, y: 220, width: 100, height: 100),
                    CGRect(x: 24, y: 790, width: 100, height: 30)] {
            let invalid = OrbitThreadConnectionNode(group: group, id: "bad", role: .output, frame: bad)
            try expectEmpty([producer, invalid], "Invalid, reserved-gutter or outside frames do not draw")
        }
        try expectEmpty([producer, outputs[0]], bounds: CGRect(x: 0, y: 0, width: -400, height: 800),
                        "Negative raw container sizes are rejected before CGRect standardization")
        try expectEmpty([producer, node("overlapping", .output, y: 100)],
                        "Overlapping nodes cannot create a line over a card")
        try expectEmpty([producer, node("side-by-side", .output, y: 10, x: 220)],
                        "A one-lane connection does not cross text to reach another grid column")

        for width: CGFloat in [320, 400, 760, 1024] {
            for promptHeight: CGFloat in [60, 120, 240] {
                let measured = CGRect(x: 0, y: 0, width: width, height: 800)
                let resized = [OrbitThreadConnectionNode(group: group, id: "prompt", role: .prompt,
                                   frame: CGRect(x: 24, y: 10, width: width - 24, height: promptHeight)),
                               OrbitThreadConnectionNode(group: group, id: "output", role: .output,
                                   frame: CGRect(x: 24, y: promptHeight + 35, width: width - 24, height: 200))]
                try assertVisibleAndSafe(geometry(resized, bounds: measured), in: measured)
            }
        }
        let movedBounds = CGRect(x: 100, y: 75, width: 400, height: 700)
        let moved = [OrbitThreadConnectionNode(group: group, id: "prompt", role: .prompt,
                         frame: CGRect(x: 124, y: 85, width: 350, height: 120)),
                     OrbitThreadConnectionNode(group: group, id: "file", role: .output,
                         frame: CGRect(x: 124, y: 240, width: 350, height: 160))]
        try assertVisibleAndSafe(geometry(moved, bounds: movedBounds), in: movedBounds)
        let tiny = geometry([node("tiny-prompt", .prompt, y: 0, height: 0.1),
                             node("tiny-file", .output, y: 0.2, height: 0.1)])
        try expect(!tiny.path.isEmpty && bounds.contains(tiny.path.boundingRect),
                   "Very small transient rows keep finite, contained caps instead of overflowing the view")
        print("PASS: \(checks) grouped prompt/file connection identity, thin-stroke continuity, content-safety and responsive geometry checks.")
    }
}
