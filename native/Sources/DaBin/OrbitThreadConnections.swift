import SwiftUI

enum OrbitThreadNodeRole: Equatable {
    case prompt
    case output
}

/// Explicit receipt ownership accompanies the measured frame. Neighbouring
/// cards never become related merely because they are close on screen.
struct OrbitThreadConnectionNode {
    let group: String
    let id: String
    let role: OrbitThreadNodeRole
    let frame: CGRect
}

/// A thin, rounded line joins the saved prompt to its files in the reserved
/// gutter. This value owns no layout state, timer or application data.
struct OrbitThreadConnectionGeometry {
    struct Branch {
        let id: String
        let role: OrbitThreadNodeRole
        let cardFrame: CGRect
        let terminal: CGPoint
        let cornerRadius: CGFloat
    }

    static let gutterWidth: CGFloat = 24
    static let lineWidth: CGFloat = 1.5
    let branches: [Branch]
    let spineCenterX: CGFloat

    init(group: String, nodes: [OrbitThreadConnectionNode], bounds: CGRect) {
        spineCenterX = bounds.origin.x + 8
        guard !group.isEmpty, Self.valid(bounds) else { branches = []; return }
        let candidates = nodes.filter { $0.group == group }
        guard !candidates.isEmpty,
              candidates.allSatisfy({ !$0.id.isEmpty && Self.valid($0.frame)
                  && bounds.insetBy(dx: -0.5, dy: -0.5).contains($0.frame)
                  && $0.frame.minX >= bounds.minX + Self.gutterWidth - 0.5 }) else {
            branches = []; return
        }
        var unique: [String: OrbitThreadConnectionNode] = [:]
        for node in candidates {
            if let previous = unique[node.id] {
                guard previous.role == node.role && previous.frame == node.frame else { branches = []; return }
            } else { unique[node.id] = node }
        }
        let ordered = unique.values.sorted {
            $0.frame.midY == $1.frame.midY ? $0.id < $1.id : $0.frame.midY < $1.frame.midY
        }
        guard ordered.filter({ $0.role == .prompt }).count == 1,
              ordered.contains(where: { $0.role == .output }) else { branches = []; return }
        // A vertical reading lane is required. Joining side-by-side or
        // overlapping cards across one lane could paint over another card.
        for pair in zip(ordered, ordered.dropFirst()) {
            guard pair.0.frame.maxY <= pair.1.frame.minY,
                  pair.0.frame.midY < pair.1.frame.midY else { branches = []; return }
        }
        branches = ordered.enumerated().map { index, node in
            let previousGap = index > 0 ? node.frame.midY - ordered[index - 1].frame.midY : .greatestFiniteMagnitude
            let nextGap = index + 1 < ordered.count ? ordered[index + 1].frame.midY - node.frame.midY : .greatestFiniteMagnitude
            return Branch(id: node.id, role: node.role, cardFrame: node.frame,
                terminal: CGPoint(x: min(node.frame.minX + 0.5, node.frame.maxX), y: node.frame.midY),
                cornerRadius: min(8, node.frame.height / 4, min(previousGap, nextGap) / 4))
        }
    }

    var path: Path {
        guard let first = branches.first, let last = branches.last else { return Path() }
        var path = Path()
        path.move(to: first.terminal)
        path.addLine(to: CGPoint(x: spineCenterX + first.cornerRadius, y: first.terminal.y))
        path.addQuadCurve(to: CGPoint(x: spineCenterX, y: first.terminal.y + first.cornerRadius),
                          control: CGPoint(x: spineCenterX, y: first.terminal.y))
        path.addLine(to: CGPoint(x: spineCenterX, y: last.terminal.y - last.cornerRadius))
        for branch in branches.dropFirst() {
            let y = branch.terminal.y
            path.move(to: CGPoint(x: spineCenterX, y: y - branch.cornerRadius))
            path.addQuadCurve(to: CGPoint(x: spineCenterX + branch.cornerRadius, y: y),
                              control: CGPoint(x: spineCenterX, y: y))
            path.addLine(to: branch.terminal)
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

private struct OrbitThreadEndpointAnchor {
    let group: String
    let id: String
    let role: OrbitThreadNodeRole
    let bounds: Anchor<CGRect>
}

private struct OrbitThreadEndpointKey: PreferenceKey {
    static let defaultValue: [OrbitThreadEndpointAnchor] = []
    static func reduce(value: inout [OrbitThreadEndpointAnchor], nextValue: () -> [OrbitThreadEndpointAnchor]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    @ViewBuilder func orbitThreadEndpoint(group: String?, id: String, role: OrbitThreadNodeRole) -> some View {
        if let group, !group.isEmpty {
            anchorPreference(key: OrbitThreadEndpointKey.self, value: .bounds) {
                [OrbitThreadEndpointAnchor(group: group, id: id, role: role, bounds: $0)]
            }
        } else { self }
    }
}

/// The caller supplies one actual producing turn and its exact file nodes.
/// The measured decoration stays behind the content in a reserved gutter.
struct OrbitConnectedThread<Content: View>: View {
    let id: String
    let tint: Color
    var enabled = true
    @ViewBuilder let content: Content
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        content
            .padding(.leading, enabled ? OrbitThreadConnectionGeometry.gutterWidth : 0)
            .backgroundPreferenceValue(OrbitThreadEndpointKey.self) { endpoints in
                if enabled {
                    GeometryReader { proxy in
                        let nodes = endpoints.filter { $0.group == id }.map {
                            OrbitThreadConnectionNode(group: $0.group, id: $0.id, role: $0.role,
                                                      frame: proxy[$0.bounds])
                        }
                        let geometry = OrbitThreadConnectionGeometry(group: id, nodes: nodes,
                            bounds: CGRect(origin: .zero, size: proxy.size))
                        geometry.path
                            .stroke(tint.opacity(contrast == .increased || reduceTransparency ? 1 : 0.7),
                                    style: StrokeStyle(lineWidth: contrast == .increased ? 2 : OrbitThreadConnectionGeometry.lineWidth,
                                                       lineCap: .round, lineJoin: .round))
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            // A nested thread owns its anchors even if a caller reuses an ID.
            // Its endpoints cannot leak outward into another relationship.
            .transformPreference(OrbitThreadEndpointKey.self) { endpoints in
                endpoints.removeAll { $0.group == id }
            }
    }
}
