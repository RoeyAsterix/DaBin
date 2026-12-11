import Foundation

@main struct LocalAssistanceServiceTests {
    static func main() async throws {
        let source = LocalAssistanceSource(id: UUID(), title: "Poster proof", text: "Please shorten the introduction and send the proof on Friday.")
        let context = try LocalAssistanceContext([source])
        let prompt = try context.prompt()
        precondition(prompt.contains("S1") && !prompt.contains(source.id.uuidString))
        let summary = try context.text(from: Data(#"{"text":"Shorten the introduction.","sources":["S1","S1"]}"#.utf8))
        precondition(summary.sourceIDs == [source.id])
        try rejects { _ = try context.text(from: Data(#"{"text":"Unknown","sources":["S2"]}"#.utf8)) }
        try rejects { _ = try context.text(from: Data(#"{"text":"Uncited","sources":[]}"#.utf8)) }
        let suggestion = #"{"title":"Shorten the introduction","source":"S1","evidence":"shorten the introduction"}"#
        let accepted = try context.tasks(from: Data("{\"tasks\":[\(suggestion),\(suggestion)]}".utf8))
        precondition(accepted == [.init(title: "Shorten the introduction", sourceID: source.id, evidence: "shorten the introduction")])
        try rejects { _ = try context.tasks(from: Data(#"{"tasks":[{"title":"Send a poster","source":"S1","evidence":"Tomorrow"}]}"#.utf8)) }
        try rejects { _ = try LocalAssistanceContext([]) }
        try rejects { _ = try LocalAssistanceContext([.init(id: UUID(), title: "", text: " ")]) }
        let noActions = try context.tasks(from: Data(#"{"tasks":[]}"#.utf8))
        precondition(noActions.isEmpty)
        try rejects { _ = try LocalAssistanceContext(Array(repeating: source, count: 9)) }
        try rejects { _ = try LocalAssistanceContext([source, source]) }
        let many = (0..<8).map { _ in LocalAssistanceSource(id: UUID(), title: "Marsh", text: String(repeating: "🍃", count: 2000)) }
        let bounded = try LocalAssistanceContext(many)
        precondition(bounded.excerpts.count == 8 && bounded.excerpts.allSatisfy { !$0.text.contains("�") })
        precondition(bounded.excerpts.reduce(0) { $0 + $1.text.utf8.count } <= 6000)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await LocalAssistanceService.recap(sources: [source])
        }
        do { _ = try await cancelled.value; throw Failure.expectedRejection }
        catch is CancellationError { }
        print("PASS cancellation, source identities, duplicate handling, evidence, empty/foreign citations, source ceiling and Unicode excerpt bounds")
        if ProcessInfo.processInfo.environment["DABIN_TEST_LOCAL_MODEL"] == "1" {
            if let reason = LocalAssistanceService.unavailableReason {
                do { _ = try await LocalAssistanceService.recap(sources: [source]); throw Failure.expectedRejection }
                catch LocalAssistanceError.unavailable(let message) { precondition(message == reason) }
                print("UNAVAILABLE live on-device model: \(reason)")
            } else {
                let recap = try await LocalAssistanceService.recap(sources: [source])
                precondition(recap.sourceIDs == [source.id])
                print("PASS live recap: \(recap.text)")
                let tasks = try await LocalAssistanceService.suggestTasks(sources: [source])
                precondition(!tasks.isEmpty && tasks.allSatisfy { $0.sourceID == source.id && source.text.contains($0.evidence) })
                print("PASS live grounded suggestions: \(tasks.map(\.title))")
                let brief = try await LocalAssistanceService.draftHandoff(sources: [source])
                precondition(brief.sourceIDs == [source.id])
                print("PASS live handoff: \(brief.text)")
                let design = LocalAssistanceSource(id: UUID(), title: "cover.svg", text: "Included as cover.svg\nRecorded prompt: Design a green cover for Cedar Field Journal with a simple circle.")
                let copy = LocalAssistanceSource(id: UUID(), title: "caption.txt", text: "Included as caption.txt\nRecorded prompt: Write a short caption for Cedar Field Journal.\nNext action from the user: Prepare a launch post using these files.")
                let combined = try await LocalAssistanceService.draftHandoff(sources: [design, copy])
                precondition(!combined.text.isEmpty && !combined.sourceIDs.isEmpty && Set(combined.sourceIDs).isSubset(of: [design.id, copy.id]))
                precondition(!combined.text.localizedCaseInsensitiveContains("contains the prompt"),
                             "A recorded prompt must not be presented as file contents")
                precondition(!combined.text.localizedCaseInsensitiveContains("cover.svg includes") &&
                             !combined.text.localizedCaseInsensitiveContains("caption.txt includes"),
                             "Uninspected files must not be presented as verified contents")
                print("PASS live multi-file handoff: \(combined.text)")
            }
        }
    }

    private enum Failure: Error { case expectedRejection }
    private static func rejects(_ work: () throws -> Void) throws {
        do { try work(); throw Failure.expectedRejection }
        catch is LocalAssistanceError { return }
    }
}
