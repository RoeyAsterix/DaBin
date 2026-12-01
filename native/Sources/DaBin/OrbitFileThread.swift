import SwiftUI

/// Kept by the app session when compact file details temporarily replace Projects.
struct OrbitBoardReadingState {
    var anchorID: UUID?
    var collapsed = Set<String>()
    var cardLimits: [String: Int] = [:]
    var disclosure = OrbitFileThreadDisclosure()
}

/// Presentation limits belong to the board, so selection and inspector ownership
/// always include the exact same historical files that are mounted inline.
struct OrbitFileThreadDisclosure {
    var earlier = 2
    var later = 2
    var other = 2
    var files: [String: Int] = [:]
}

struct OrbitFileThreadContents {
    struct Section: Identifiable {
        let id: String
        let prompt: String
        let source: String
        let receipt: String
        let files: [Capture]
        let totalFiles: Int
    }

    let anchorID: UUID
    let producing: Section
    let earlier: [Section]
    let later: [Section]
    let other: [Section]
    let earlierCount: Int
    let laterCount: Int
    let otherCount: Int
    var visibleFiles: [Capture] { ([producing] + earlier + later + other).flatMap(\.files) }

    @MainActor static func supports(_ capture: Capture) -> Bool {
        capture.deletedAt == nil && capture.aiWork != nil && AIWorkFileTransfer.representsFile(capture)
    }

    @MainActor init?(anchor: Capture, history: AIWorkThreadHistory,
                     eligibleIDs: Set<UUID>, disclosure: OrbitFileThreadDisclosure) {
        guard Self.supports(anchor), eligibleIDs.contains(anchor.id), let work = anchor.aiWork,
              let index = history.index(ofTurn: work.turnID) else { return nil }
        anchorID = anchor.id
        func members(_ turn: AIWorkThreadHistory.Turn) -> [Capture] {
            turn.members.filter { eligibleIDs.contains($0.id) && $0.deletedAt == nil }
        }
        func section(_ turn: AIWorkThreadHistory.Turn, producer: Bool = false) -> Section? {
            let scoped = members(turn)
            guard let first = producer ? anchor : scoped.first, let metadata = first.aiWork else { return nil }
            let files = scoped.filter { $0.id != anchor.id && Self.supports($0) }
            return Section(id: turn.id, prompt: metadata.prompt, source: metadata.source,
                           receipt: captureReceiptText(first),
                           files: Array(files.prefix(disclosure.files[turn.id] ?? 3)), totalFiles: files.count)
        }
        guard let producer = section(history.turns[index], producer: true) else { return nil }
        producing = producer
        let time = history.turns[index].first.capturedAt
        let candidates = history.turns.filter { $0.id != work.turnID && !members($0).isEmpty }
        let before = candidates.filter { $0.first.capturedAt < time }.reversed()
        let after = candidates.filter { $0.first.capturedAt > time }
        let tied = candidates.filter { $0.first.capturedAt == time }
        earlierCount = before.count
        laterCount = after.count
        otherCount = tied.count
        earlier = before.prefix(disclosure.earlier).compactMap { section($0) }
        later = after.prefix(disclosure.later).compactMap { section($0) }
        other = tied.prefix(disclosure.other).compactMap { section($0) }
    }
}

/// Saved conversation context unfolds from its file, never from an inferred
/// relationship between neighbouring project cards. Original UUIDs stay intact.
@MainActor struct OrbitFileThread<FileCard: View>: View {
    let contents: OrbitFileThreadContents
    let tint: Color
    @Binding var disclosure: OrbitFileThreadDisclosure
    var producingConnectionGroup: String? = nil
    @ViewBuilder let fileCard: (Capture) -> FileCard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedPrompts = Set<String>()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            section(contents.producing, label: "Producing prompt", outputLabel: "Also from this turn", externalGroup: producingConnectionGroup)
            if contents.earlierCount > 0 {
                Divider()
                Text("Earlier saved turns").daBinFont(11, weight: .semibold).foregroundStyle(Palette.muted)
                ForEach(contents.earlier) { section($0, label: "Earlier saved turn", outputLabel: "Files from this turn") }
                if contents.earlier.count < contents.earlierCount {
                    Button("Show more earlier saved turns") { disclosure.earlier += 2 }
                        .accessibilityIdentifier("orbit-file-thread-earlier-more-" + contents.anchorID.uuidString)
                }
            }
            if contents.laterCount > 0 {
                Divider()
                Text("Later saved turns").daBinFont(11, weight: .semibold).foregroundStyle(Palette.muted)
                ForEach(contents.later) { section($0, label: "Later saved turn", outputLabel: "Files from this turn") }
                if contents.later.count < contents.laterCount {
                    Button("Show more later saved turns") { disclosure.later += 2 }
                        .accessibilityIdentifier("orbit-file-thread-later-more-" + contents.anchorID.uuidString)
                }
            }
            if contents.otherCount > 0 {
                Divider()
                Text("Other saved turns · order not recorded").daBinFont(11, weight: .semibold).foregroundStyle(Palette.muted)
                ForEach(contents.other) { section($0, label: "Other saved turn", outputLabel: "Files from this turn") }
                if contents.other.count < contents.otherCount {
                    Button("Show more other saved turns") { disclosure.other += 2 }
                }
            }
        }
        .buttonStyle(DaBinActionButtonStyle(compact: true))
        .padding(.trailing, 4).padding(.vertical, 10)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: expandedPrompts)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Saved thread for this file")
        .accessibilityIdentifier("orbit-file-thread-" + contents.anchorID.uuidString)
    }

    @ViewBuilder private func section(_ value: OrbitFileThreadContents.Section, label: String, outputLabel: String,
                                      externalGroup: String? = nil) -> some View {
        let group = externalGroup ?? "orbit-turn-" + contents.anchorID.uuidString + "-" + value.id
        if externalGroup != nil {
            sectionContent(value, label: label, outputLabel: outputLabel, group: group)
        } else {
            OrbitConnectedThread(id: group, tint: tint) {
                sectionContent(value, label: label, outputLabel: outputLabel, group: group)
            }
        }
    }

    private func sectionContent(_ value: OrbitFileThreadContents.Section, label: String,
                                outputLabel: String, group: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(label).fontWeight(.semibold)
                    Spacer(minLength: 2)
                    Text(verbatim: value.source)
                }.daBinFont(11).foregroundStyle(Palette.muted)
                if value.prompt.isEmpty {
                    Text("No producing prompt was saved for this exchange.").daBinFont(13).foregroundStyle(Palette.muted)
                } else {
                    Text(verbatim: value.prompt).daBinFont(13).textSelection(.enabled)
                        .lineLimit(expandedPrompts.contains(value.id) ? nil : 5)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(expandedPrompts.contains(value.id) ? "Collapse prompt" : "Read full prompt") {
                        if !expandedPrompts.insert(value.id).inserted { expandedPrompts.remove(value.id) }
                    }.buttonStyle(DaBinActionButtonStyle(compact: true))
                }
                Text(verbatim: value.receipt).daBinFont(11).foregroundStyle(Palette.muted)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(tint.opacity(0.25)).allowsHitTesting(false))
            .orbitThreadEndpoint(group: value.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : group,
                                 id: "prompt-" + value.id, role: .prompt)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("orbit-file-thread-turn-" + contents.anchorID.uuidString + "-" + value.id)
            if !value.files.isEmpty {
                Text(outputLabel).daBinFont(11, weight: .medium).foregroundStyle(Palette.muted).padding(.top, 3)
                ForEach(value.files) { file in
                    fileCard(file).orbitThreadEndpoint(group: group, id: file.id.uuidString, role: .output)
                }
            }
            if value.files.count < value.totalFiles {
                Button("Show more files from this turn") { disclosure.files[value.id, default: 3] += 3 }
                    .daBinFont(11).foregroundStyle(tint)
                    .accessibilityIdentifier("orbit-file-thread-files-more-" + contents.anchorID.uuidString + "-" + value.id)
            }
        }
    }
}
