import SwiftUI

enum OrbitProjectLineRole: Equatable {
    case project
    case card
}

struct OrbitProjectLineNode {
    let group: String
    let id: String
    let role: OrbitProjectLineRole
    let frame: CGRect
}

/// Project membership has a thin, quiet rail. It does not imply that one card
/// produced another; saved prompt-to-file links keep their separate renderer.
struct OrbitProjectLineGeometry {
    struct Connection {
        let id: String
        let cardFrame: CGRect
        let endpoint: CGPoint
        let departure: CGPoint
    }

    static let gutterWidth: CGFloat = 20
    let origin: CGPoint?
    let spineX: CGFloat
    let connections: [Connection]

    init(group: String, nodes: [OrbitProjectLineNode], bounds: CGRect) {
        let laneX = bounds.origin.x + 8
        spineX = laneX
        guard !group.isEmpty, Self.valid(bounds) else {
            origin = nil; connections = []; return
        }
        let candidates = nodes.filter { $0.group == group }
        guard candidates.allSatisfy({ !$0.id.isEmpty && Self.valid($0.frame)
            && bounds.insetBy(dx: -0.5, dy: -0.5).contains($0.frame)
            && $0.frame.minX >= bounds.minX + Self.gutterWidth - 0.5 }) else {
            origin = nil; connections = []; return
        }
        var unique: [String: OrbitProjectLineNode] = [:]
        for candidate in candidates {
            if let old = unique[candidate.id] {
                guard old.role == candidate.role && old.frame == candidate.frame else {
                    origin = nil; connections = []; return
                }
            } else { unique[candidate.id] = candidate }
        }
        let headers = unique.values.filter { $0.role == .project }
        let cards = unique.values.filter { $0.role == .card }.sorted {
            $0.frame.minY == $1.frame.minY ? $0.id < $1.id : $0.frame.minY < $1.frame.minY
        }
        guard headers.count == 1, let header = headers.first, let first = cards.first,
              header.frame.maxY <= first.frame.minY else {
            origin = nil; connections = []; return
        }
        for pair in zip(cards, cards.dropFirst()) {
            guard pair.0.frame.maxY <= pair.1.frame.minY else {
                origin = nil; connections = []; return
            }
        }
        origin = CGPoint(x: header.frame.minX, y: header.frame.midY)
        connections = cards.map { card in
            let y = card.frame.minY + min(30, card.frame.height / 2)
            return Connection(id: card.id, cardFrame: card.frame,
                endpoint: CGPoint(x: min(card.frame.minX + 0.5, card.frame.maxX), y: y),
                departure: CGPoint(x: laneX, y: y - min(10, card.frame.height / 4)))
        }
    }

    var path: Path {
        guard let origin, let last = connections.last else { return Path() }
        var path = Path()
        let radius = min(8, max(0, last.departure.y - origin.y))
        path.move(to: origin)
        path.addLine(to: CGPoint(x: spineX + radius, y: origin.y))
        path.addQuadCurve(to: CGPoint(x: spineX, y: origin.y + radius),
                          control: CGPoint(x: spineX, y: origin.y))
        path.addLine(to: last.departure)
        for connection in connections {
            path.move(to: connection.departure)
            path.addCurve(to: connection.endpoint,
                control1: CGPoint(x: spineX, y: connection.endpoint.y),
                control2: CGPoint(x: connection.endpoint.x - 8, y: connection.endpoint.y))
        }
        return path
    }

    var endpointDots: Path {
        var path = Path()
        for connection in connections {
            path.addEllipse(in: CGRect(x: connection.endpoint.x - 5, y: connection.endpoint.y - 2.25,
                                       width: 4.5, height: 4.5))
        }
        return path
    }

    private static func valid(_ frame: CGRect) -> Bool {
        frame.origin.x.isFinite && frame.origin.y.isFinite
            && frame.size.width.isFinite && frame.size.height.isFinite
            && frame.size.width > 0 && frame.size.height > 0
            && frame.minX.isFinite && frame.maxX.isFinite
            && frame.minY.isFinite && frame.maxY.isFinite
    }
}

private struct OrbitProjectLineAnchor {
    let group: String
    let id: String
    let role: OrbitProjectLineRole
    let bounds: Anchor<CGRect>
}

private struct OrbitProjectLinePreference: PreferenceKey {
    static let defaultValue: [OrbitProjectLineAnchor] = []
    static func reduce(value: inout [OrbitProjectLineAnchor], nextValue: () -> [OrbitProjectLineAnchor]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    func orbitProjectLineEndpoint(group: String, id: String, role: OrbitProjectLineRole) -> some View {
        anchorPreference(key: OrbitProjectLinePreference.self, value: .bounds) {
            [OrbitProjectLineAnchor(group: group, id: id, role: role, bounds: $0)]
        }
    }
}

/// The gutter is reserved even while a project is folded or a file's own
/// thread is closed, so opening either never pushes the existing card sideways.
struct OrbitProjectLines<Content: View>: View {
    let id: String
    let tint: Color
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .padding(.leading, OrbitProjectLineGeometry.gutterWidth)
            .backgroundPreferenceValue(OrbitProjectLinePreference.self) { anchors in
                GeometryReader { proxy in
                    let geometry = OrbitProjectLineGeometry(group: id, nodes: anchors.filter { $0.group == id }.map {
                        OrbitProjectLineNode(group: $0.group, id: $0.id, role: $0.role, frame: proxy[$0.bounds])
                    }, bounds: CGRect(origin: .zero, size: proxy.size))
                    if !geometry.connections.isEmpty {
                        ZStack {
                            geometry.path.stroke(tint.opacity(opacity), style: StrokeStyle(
                                lineWidth: contrast == .increased ? 2.5 : 1.8,
                                lineCap: .round, lineJoin: .round))
                            geometry.endpointDots.fill(tint.opacity(opacity))
                        }
                        .transition(reduceMotion ? .identity : .opacity)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .transformPreference(OrbitProjectLinePreference.self) { anchors in
                anchors.removeAll { $0.group == id }
            }
    }

    private var opacity: Double {
        contrast == .increased ? 1 : colorScheme == .dark ? 0.9 : 0.82
    }
}
