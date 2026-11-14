import Foundation
import CoreGraphics

struct ReMarkableInkPage {
    struct Point { let x: CGFloat; let y: CGFloat; let width: CGFloat }
    struct Stroke { let points: [Point]; let color: (CGFloat, CGFloat, CGFloat, CGFloat) }
    let strokes: [Stroke]
    let originX: CGFloat
    let height: CGFloat
    let width: CGFloat
    let showsOriginalPDF: Bool
}

/// A deliberately bounded, read-only implementation of the documented v5/v6
/// wire layout. It draws vector handwriting; unsupported visual scene data
/// fails explicitly, so an incomplete preview never replaces a saved notebook.
/// Wire-format reference: github.com/ricklupton/rmscene (MIT, Rick Lupton).
/// See Resources/ReMarkableFormatNotices.txt; no runtime dependency is added.
enum ReMarkableInk {
    static let maximumPoints = 1_000_000
    static let maximumBlocks = 30_000
    private static let headerPrefix = "reMarkable .lines file, version="

    static func parse(_ data: Data) throws -> ReMarkableInkPage {
        guard data.count <= 16 * 1024 * 1024, data.count >= 43,
              let header = String(data: data.prefix(43), encoding: .ascii), header.hasPrefix(headerPrefix) else {
            throw ReMarkableLibraryError.malformed
        }
        var reader = Cursor(data: data, offset: 43, end: data.count)
        let version = header.dropFirst(headerPrefix.count).prefix(1)
        if version == "5" { return try legacy(&reader) }
        guard version == "6" else { throw ReMarkableLibraryError.unsupported("This handwriting version") }
        return try scene(&reader)
    }

    private struct ID: Hashable, Comparable {
        let author: UInt8
        let sequence: UInt64
        static let zero = ID(author: 0, sequence: 0)
        static let root = ID(author: 0, sequence: 1)
        static func < (lhs: ID, rhs: ID) -> Bool {
            lhs.author == rhs.author ? lhs.sequence < rhs.sequence : lhs.author > rhs.author
        }
    }
    private struct Item {
        let id: ID
        let left: ID
        let right: ID
        let group: ID?
        let stroke: ReMarkableInkPage.Stroke?
    }

    private static func scene(_ reader: inout Cursor) throws -> ReMarkableInkPage {
        var groups: [ID: [ID: Item]] = [:], visible: [ID: Bool] = [:], referencedGroups = Set<ID>()
        var pointCount = 0, blockCount = 0, showsOriginalPDF = true
        var paperWidth: CGFloat = 1404, paperHeight: CGFloat = 1872
        while reader.remaining > 0 {
            try Task.checkCancellation()
            blockCount += 1; guard blockCount <= maximumBlocks else { throw ReMarkableLibraryError.limit }
            let length = try reader.u32()
            guard try reader.byte() == 0 else { throw ReMarkableLibraryError.malformed }
            let minimum = try reader.byte(), version = try reader.byte(), type = try reader.byte()
            guard minimum <= version else { throw ReMarkableLibraryError.malformed }
            var block = try reader.take(Int(length))
            switch type {
            case 0, 1, 9, 10: break // migration, tree declarations, authors, counts
            case 2:
                let id = try block.id(1)
                _ = try block.sub(2) // layer label, irrelevant to drawing
                var visibility = try block.sub(3)
                _ = try visibility.id(1)
                visible[id] = try visibility.taggedByte(2) != 0
                // Nonempty text is rejected below. Text-anchored layer
                // translation is therefore outside this handwritten subset.
            case 4, 5, 8:
                let parent = try block.id(1), id = try block.id(2)
                let left = try block.id(3), right = try block.id(4)
                let deleted = try block.taggedU32(5)
                var group: ID?, stroke: ReMarkableInkPage.Stroke?
                if block.remaining > 0, try block.peekTag(6, kind: 12) {
                    var value = try block.sub(6)
                    let itemType = try value.byte()
                    if type == 4 {
                        guard itemType == 2 else { throw ReMarkableLibraryError.malformed }
                        group = try value.id(2)
                        if let group { referencedGroups.insert(group) }
                    } else if type == 5 {
                        guard itemType == 3, version == 1 || version == 2 else {
                            throw ReMarkableLibraryError.unsupported("This stroke format")
                        }
                        stroke = try line(&value, version: version, points: &pointCount)
                    } else { throw ReMarkableLibraryError.unsupported("This deleted scene item") }
                }
                groups[parent, default: [:]][id] = Item(id: id, left: left, right: right,
                                                       group: deleted == 0 ? group : nil,
                                                       stroke: deleted == 0 ? stroke : nil)
            case 7:
                try requireEmptyText(&block)
            case 13:
                _ = try block.sub(1)
                for index in [2, 3] where block.remaining > 0 {
                    if try block.peekTag(index, kind: 12) {
                        var flag = try block.sub(index); _ = try flag.id(1)
                        let isVisible = try flag.taggedByte(2) != 0
                        if index == 3 { showsOriginalPDF = isVisible }
                    }
                }
                if block.remaining > 0, try block.peekTag(5, kind: 12) {
                    var size = try block.sub(5)
                    let width = try size.u32(), height = try size.u32()
                    guard width > 0, height > 0, width <= 32_768, height <= 32_768 else { throw ReMarkableLibraryError.limit }
                    paperWidth = CGFloat(width); paperHeight = CGFloat(height)
                }
                // Newer scenes add optional extents. Accept only the neutral
                // values verified by upstream fixtures; transformed/cropped
                // scenes require a PDF export rather than a partial preview.
                if block.remaining > 0, try block.peekTag(6, kind: 12) {
                    var extents = try block.sub(6); _ = try extents.id(1)
                    var rect = try extents.sub(2)
                    for _ in 0..<4 { guard try rect.double() == 0 else { throw ReMarkableLibraryError.unsupported("Transformed notebook pages") } }
                    guard rect.remaining == 0, extents.remaining == 0 else { throw ReMarkableLibraryError.malformed }
                }
                if block.remaining > 0, try block.peekTag(7, kind: 12) {
                    var extent = try block.sub(7)
                    guard try extent.double() == paperWidth, try extent.double() == paperHeight, extent.remaining == 0 else {
                        throw ReMarkableLibraryError.unsupported("Resized notebook pages")
                    }
                }
                if block.remaining > 0, try block.peekTag(8, kind: 12) {
                    var extent = try block.sub(8); _ = try extent.id(1)
                    var size = try extent.sub(2)
                    guard try size.double() == paperWidth, try size.double() == paperHeight, size.remaining == 0, extent.remaining == 0 else {
                        throw ReMarkableLibraryError.unsupported("Resized notebook pages")
                    }
                }
                guard block.remaining == 0 else { throw ReMarkableLibraryError.unsupported("This notebook scene setting") }
            default:
                throw ReMarkableLibraryError.unsupported("This notebook's text, shapes or highlights")
            }
        }
        var output: [ReMarkableInkPage.Stroke] = [], seen = Set<ID>()
        func append(_ group: ID, depth: Int) throws {
            guard depth < 100, seen.insert(group).inserted else { throw ReMarkableLibraryError.malformed }
            guard visible[group] != false else { return }
            for item in try ordered(Array(groups[group, default: [:]].values)) {
                if let child = item.group { try append(child, depth: depth + 1) }
                if let stroke = item.stroke { output.append(stroke) }
            }
        }
        try append(.root, depth: 0)
        // Detached content is safe to omit only when its containing layer was
        // explicitly hidden or removed. An unknown/disconnected tree must not
        // silently replace a notebook with an empty preview.
        let activeGroups = Set(groups.values.flatMap { $0.values.compactMap(\.group) })
        var excluded = Set<ID>()
        func exclude(_ group: ID, depth: Int) throws {
            guard depth < 100 else { throw ReMarkableLibraryError.malformed }
            guard excluded.insert(group).inserted else { return }
            for child in groups[group, default: [:]].values.compactMap(\.group) { try exclude(child, depth: depth + 1) }
        }
        for group in referencedGroups.subtracting(activeGroups) { try exclude(group, depth: 0) }
        for (group, isVisible) in visible where !isVisible { try exclude(group, depth: 0) }
        for (parent, children) in groups where !seen.contains(parent) && !excluded.contains(parent) {
            if children.values.contains(where: { $0.stroke != nil || $0.group != nil }) { throw ReMarkableLibraryError.malformed }
        }
        for (parent, children) in groups where parent != .root && !referencedGroups.contains(parent) {
            if children.values.contains(where: { $0.stroke != nil || $0.group != nil }) { throw ReMarkableLibraryError.malformed }
        }
        let height = max(paperHeight, output.lazy.flatMap(\.points).map(\.y).max() ?? paperHeight)
        return .init(strokes: output, originX: paperWidth / 2, height: min(32_768, height + (height > paperHeight ? 24 : 0)), width: paperWidth, showsOriginalPDF: showsOriginalPDF)
    }

    private static func line(_ reader: inout Cursor, version: UInt8, points total: inout Int) throws -> ReMarkableInkPage.Stroke {
        let tool = try reader.taggedU32(1), colorID = try reader.taggedU32(2)
        let thickness = try reader.taggedDouble(3)
        _ = try reader.taggedFloat(4)
        var points = try reader.sub(5)
        let pointSize = version == 1 ? 24 : 14
        guard points.remaining % pointSize == 0 else { throw ReMarkableLibraryError.malformed }
        let count = points.remaining / pointSize
        total += count; guard total <= maximumPoints else { throw ReMarkableLibraryError.limit }
        guard ![6, 8].contains(tool), [0, 1, 2, 3, 4, 5, 7, 12, 13, 14, 15, 16, 17, 18, 21, 23].contains(tool) else {
            throw ReMarkableLibraryError.unsupported("This pen or eraser")
        }
        var result: [ReMarkableInkPage.Point] = []; result.reserveCapacity(count)
        for index in 0..<count {
            if index % 2048 == 0 { try Task.checkCancellation() }
            let x = try points.float(), y = try points.float()
            let width: Double
            if version == 1 {
                _ = try points.float(); _ = try points.float()
                width = try points.float(); _ = try points.float()
            } else {
                _ = try points.u16(); width = Double(try points.u16()) / 4
                _ = try points.byte(); _ = try points.byte()
            }
            guard abs(x) <= 32_768, y >= -32_768, y <= 32_768, width >= 0, width <= 1024 else { throw ReMarkableLibraryError.limit }
            result.append(.init(x: x, y: y, width: max(0.2, width * max(0.01, min(10, thickness)))))
        }
        _ = try reader.id(6)
        if reader.remaining > 0, try reader.peekTag(7, kind: 15) { _ = try reader.id(7) }
        var color = try palette(colorID, highlighter: [5, 18].contains(tool))
        if reader.remaining > 0, try reader.peekTag(8, kind: 4) {
            let rgba = try reader.taggedU32(8)
            color = (CGFloat(rgba & 255) / 255, CGFloat((rgba >> 8) & 255) / 255,
                     CGFloat((rgba >> 16) & 255) / 255, [5, 18].contains(tool) ? 0.35 : CGFloat((rgba >> 24) & 255) / 255)
        }
        guard reader.remaining == 0 else { throw ReMarkableLibraryError.unsupported("This extended stroke format") }
        return .init(points: result, color: color)
    }

    /// A root text block can be present even on a handwritten-only page. Empty
    /// strings and formatting markers are harmless; actual text needs an export
    /// until the complete text layout engine is supported.
    private static func requireEmptyText(_ block: inout Cursor) throws {
        _ = try block.id(1)
        var content = try block.sub(2)
        var section = try content.sub(1), items = try section.sub(1)
        let count = try items.varint()
        guard count <= 30_000 else { throw ReMarkableLibraryError.limit }
        for _ in 0..<count {
            var item = try items.sub(0)
            _ = try item.id(2); _ = try item.id(3); _ = try item.id(4)
            let deleted = try item.taggedU32(5)
            if item.remaining > 0, try item.peekTag(6, kind: 12) {
                var string = try item.sub(6)
                let length = try string.varint()
                guard length <= UInt64(string.remaining) else { throw ReMarkableLibraryError.malformed }
                _ = try string.byte()
                if deleted == 0 && length > 0 {
                    for _ in 0..<length {
                        guard [9, 10, 13, 32].contains(try string.byte()) else { throw ReMarkableLibraryError.unsupported("Typed notebook text") }
                    }
                }
            }
        }
    }

    private static func legacy(_ reader: inout Cursor) throws -> ReMarkableInkPage {
        let layers = try reader.u32()
        guard layers <= 100 else { throw ReMarkableLibraryError.limit }
        var strokes: [ReMarkableInkPage.Stroke] = [], total = 0
        for _ in 0..<layers {
            let lines = try reader.u32()
            guard lines <= maximumBlocks else { throw ReMarkableLibraryError.limit }
            for _ in 0..<lines {
                let tool = try reader.u32(), color = try reader.u32()
                _ = try reader.u32(); let thickness = try reader.float(); _ = try reader.float()
                let count = try reader.u32()
                guard count <= maximumPoints, total <= maximumPoints - Int(count) else { throw ReMarkableLibraryError.limit }
                total += Int(count)
                guard ![6, 8].contains(tool) else { throw ReMarkableLibraryError.unsupported("Eraser strokes") }
                var points: [ReMarkableInkPage.Point] = []
                for index in 0..<count {
                    if index % 2048 == 0 { try Task.checkCancellation() }
                    let x = try reader.float(), y = try reader.float()
                    _ = try reader.float(); _ = try reader.float()
                    let width = try reader.float(); _ = try reader.float()
                    guard x >= 0, x <= 32_768, y >= 0, y <= 32_768, width >= 0, width <= 1024 else { throw ReMarkableLibraryError.limit }
                    points.append(.init(x: x, y: y, width: max(0.2, width > 0 ? width : thickness)))
                }
                strokes.append(.init(points: points, color: try palette(color, highlighter: [5, 18].contains(tool))))
            }
        }
        guard reader.remaining == 0 else { throw ReMarkableLibraryError.malformed }
        return .init(strokes: strokes, originX: 0, height: max(1872, strokes.lazy.flatMap(\.points).map(\.y).max() ?? 1872), width: 1404, showsOriginalPDF: true)
    }

    private static func palette(_ index: UInt32, highlighter: Bool) throws -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        let colors: [(CGFloat, CGFloat, CGFloat)] = [(0,0,0), (0.55,0.55,0.55), (1,1,1), (1,0.85,0), (0.2,0.7,0.3), (1,0.4,0.65), (0.15,0.3,0.85), (0.85,0.1,0.12), (0.5,0.5,0.5), (1,0.85,0), (0.2,0.6,0.3), (0,0.7,0.8), (0.8,0.1,0.7), (1,0.85,0)]
        guard Int(index) < colors.count else { throw ReMarkableLibraryError.unsupported("This ink color") }
        let color = colors[Int(index)]
        return (color.0, color.1, color.2, highlighter ? 0.35 : 1)
    }

    /// Kahn ordering follows left/right CRDT constraints. A small heap keeps
    /// concurrent insertions deterministic without quadratic sorting/scanning.
    private static func ordered(_ items: [Item]) throws -> [Item] {
        guard !items.isEmpty else { return [] }
        let items = items.sorted { $0.id < $1.id }
        let indices = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset + 2) })
        var next = [[Int]](repeating: [], count: items.count + 2), incoming = [Int](repeating: 0, count: items.count + 2)
        for (offset, item) in items.enumerated() {
            let node = offset + 2, left = indices[item.left] ?? 0, right = indices[item.right] ?? 1
            next[left].append(node); incoming[node] += 1
            next[node].append(right); incoming[right] += 1
        }
        var heap: [Int] = [], result: [Item] = []
        func push(_ value: Int) {
            heap.append(value); var index = heap.count - 1
            while index > 0 {
                let parent = (index - 1) / 2
                if heap[parent] <= heap[index] { break }
                heap.swapAt(parent, index); index = parent
            }
        }
        for index in incoming.indices where incoming[index] == 0 { push(index) }
        while !heap.isEmpty {
            let node = heap[0], last = heap.removeLast()
            if !heap.isEmpty {
                heap[0] = last; var index = 0
                while index * 2 + 1 < heap.count {
                    var child = index * 2 + 1
                    if child + 1 < heap.count && heap[child + 1] < heap[child] { child += 1 }
                    if heap[index] <= heap[child] { break }
                    heap.swapAt(index, child); index = child
                }
            }
            if node >= 2 { result.append(items[node - 2]) }
            for dependent in next[node] { incoming[dependent] -= 1; if incoming[dependent] == 0 { push(dependent) } }
        }
        guard result.count == items.count else { throw ReMarkableLibraryError.malformed }
        return result
    }

    private struct Cursor {
        let data: Data
        var offset: Int
        let end: Int
        var remaining: Int { end - offset }
        mutating func byte() throws -> UInt8 {
            guard offset < end else { throw ReMarkableLibraryError.malformed }
            defer { offset += 1 }; return data[data.startIndex + offset]
        }
        mutating func u16() throws -> UInt16 { UInt16(try byte()) | (UInt16(try byte()) << 8) }
        mutating func u32() throws -> UInt32 { UInt32(try u16()) | (UInt32(try u16()) << 16) }
        mutating func u64() throws -> UInt64 { UInt64(try u32()) | (UInt64(try u32()) << 32) }
        mutating func float() throws -> Double {
            let value = Double(Float(bitPattern: try u32()))
            guard value.isFinite else { throw ReMarkableLibraryError.malformed }; return value
        }
        mutating func double() throws -> Double {
            let value = Double(bitPattern: try u64())
            guard value.isFinite else { throw ReMarkableLibraryError.malformed }; return value
        }
        mutating func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                let byte = try byte()
                guard shift < 63 || byte <= 1 else { throw ReMarkableLibraryError.malformed }
                value |= UInt64(byte & 127) << shift
                if byte & 128 == 0 { return value }
            }
            throw ReMarkableLibraryError.malformed
        }
        mutating func tag(_ index: Int, kind: UInt64) throws {
            guard try varint() == UInt64(index) << 4 | kind else { throw ReMarkableLibraryError.malformed }
        }
        mutating func peekTag(_ index: Int, kind: UInt64) throws -> Bool {
            let position = offset; defer { offset = position }
            return try varint() == UInt64(index) << 4 | kind
        }
        mutating func id(_ index: Int) throws -> ID {
            try tag(index, kind: 15); return ID(author: try byte(), sequence: try varint())
        }
        mutating func taggedByte(_ index: Int) throws -> UInt8 { try tag(index, kind: 1); return try byte() }
        mutating func taggedU32(_ index: Int) throws -> UInt32 { try tag(index, kind: 4); return try u32() }
        mutating func taggedFloat(_ index: Int) throws -> Double { try tag(index, kind: 4); return try float() }
        mutating func taggedDouble(_ index: Int) throws -> Double { try tag(index, kind: 8); return try double() }
        mutating func sub(_ index: Int) throws -> Cursor { try tag(index, kind: 12); return try take(Int(u32())) }
        mutating func take(_ count: Int) throws -> Cursor {
            guard count >= 0, count <= remaining else { throw ReMarkableLibraryError.malformed }
            defer { offset += count }; return Cursor(data: data, offset: offset, end: offset + count)
        }
    }
}
