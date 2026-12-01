import SwiftUI
import Foundation

/// Project membership is verified independently of AI prompt ownership and of
/// window/pasteboard state. Native BoardView pixel tests cover actual mounting.
@main @MainActor struct OrbitProjectLinesTests {
    private static var checks = 0
    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        if !value() { throw NSError(domain: "OrbitProjectLinesTests", code: checks,
                                    userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    private static func node(_ id: String, _ role: OrbitProjectLineRole, _ frame: CGRect,
                             group: String = "client-a") -> OrbitProjectLineNode {
        OrbitProjectLineNode(group: group, id: id, role: role, frame: frame)
    }
    static func main() throws {
        for width: CGFloat in [320, 400, 760, 1024] {
            let bounds = CGRect(x: 0, y: 0, width: width, height: 900)
            let header = node("project", .project, CGRect(x: 20, y: 0, width: width - 20, height: 32))
            let cards = [node("image", .card, CGRect(x: 20, y: 44, width: width - 20, height: 260)),
                         node("text", .card, CGRect(x: 20, y: 316, width: width - 20, height: 120)),
                         node("task", .card, CGRect(x: 20, y: 448, width: width - 20, height: 180))]
            let geometry = OrbitProjectLineGeometry(group: "client-a", nodes: [header] + cards, bounds: bounds)
            try expect(geometry.connections.map(\.id) == ["image", "text", "task"],
                       "Ordinary cards use explicit project membership, without AI metadata")
            try expect(!geometry.path.isEmpty && !geometry.endpointDots.isEmpty,
                       "One visible rail joins the project and its cards")
            let stroke = geometry.path.strokedPath(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            if let origin = geometry.origin, let end = geometry.connections.last {
                for y in stride(from: origin.y + 8, through: end.departure.y, by: 1) {
                    try expect(stroke.contains(CGPoint(x: geometry.spineX, y: y)),
                               "The rail remains continuous through the empty gaps between cards")
                }
            }
            for connection in geometry.connections {
                try expect(stroke.contains(connection.endpoint), "Each curve reaches its own card edge")
                try expect(!stroke.contains(CGPoint(x: connection.cardFrame.minX + 6, y: connection.endpoint.y)),
                           "The line does not cover card content or the selection target")
                try expect(!geometry.endpointDots.contains(CGPoint(x: connection.cardFrame.minX + 2, y: connection.endpoint.y)),
                           "Endpoint dots stay outside the card content")
            }
            let foreign = node("other-client", .card, CGRect(x: 20, y: 44, width: width - 20, height: 260), group: "client-b")
            try expect(OrbitProjectLineGeometry(group: "client-a", nodes: [header] + cards + [foreign], bounds: bounds)
                .connections.map(\.id) == geometry.connections.map(\.id), "Another project cannot enter this lane")
            for nodes in [[header], cards, [header, header, cards[0], cards[0]],
                          [header, node("second-header", .project, header.frame), cards[0]],
                          [header, cards[0], node("overlap", .card, CGRect(x: 20, y: 80, width: 100, height: 200))]] {
                let value = OrbitProjectLineGeometry(group: "client-a", nodes: nodes, bounds: bounds)
                let repeatedIdentical = nodes.count == 4 && nodes[0].id == nodes[1].id
                try expect(repeatedIdentical ? value.connections.count == 1 : value.path.isEmpty,
                           "Folded/missing/ambiguous ownership cannot create a false project rail")
            }
            for bad in [CGRect.zero, CGRect.null, CGRect.infinite,
                        CGRect(x: 20, y: 50, width: -10, height: 40),
                        CGRect(x: CGFloat.infinity, y: 50, width: 20, height: 40),
                        CGRect(x: 20, y: 50, width: 40, height: -10)] {
                try expect(OrbitProjectLineGeometry(group: "client-a", nodes: [header, node("bad", .card, bad)], bounds: bounds).path.isEmpty,
                           "Invalid native frames fail closed")
            }
        }
        print("PASS: \(checks) project-line membership, continuity, card-edge, content-safety and invalid-geometry checks.")
    }
}
