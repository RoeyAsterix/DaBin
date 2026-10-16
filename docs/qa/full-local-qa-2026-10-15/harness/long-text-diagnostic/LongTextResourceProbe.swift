@testable import DaBinTestCore
import Foundation
import Darwin
import CryptoKit

/// Model-only fixture. Never constructs an archive, application coordinator,
/// NSApplication, pasteboard, preferences domain, or notification service.
@main @MainActor private struct LongTextResourceProbe {
    struct Failure: Error, CustomStringConvertible { let description: String }
    static let count = 256
    static let characterLengths = [48_000, 80_000, 112_000, 144_000]
    static var samples: [[String: Any]] = []

    static func sample(_ phase: String) throws -> [String: Any] {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw Failure(description: "getrusage failed") }
        var memory = task_vm_info_data_t()
        var length = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &memory) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(length)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &length)
            }
        }
        guard status == KERN_SUCCESS, memory.phys_footprint > 0 else { throw Failure(description: "task_info failed") }
        let result: [String: Any] = ["phase": phase, "monotonicSeconds": ProcessInfo.processInfo.systemUptime,
            "cpuSeconds": Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000,
            "residentBytes": memory.resident_size, "footprintBytes": memory.phys_footprint,
            "peakResidentBytes": usage.ru_maxrss, "thermalState": ProcessInfo.processInfo.thermalState.rawValue,
            "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled]
        samples.append(result)
        return result
    }

    static func emit(_ value: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([10]))
    }

    static func settle(_ phase: String) async throws -> [[String: Any]] {
        var result: [[String: Any]] = []
        for index in 0..<5 {
            try await Task.sleep(nanoseconds: 200_000_000)
            result.append(try sample("\(phase)-\(index)"))
        }
        return result
    }

    static func identity(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "11901012-0000-4000-8000-%012x", index + 1))!
    }

    static func main() async {
        do { try await run() }
        catch {
            try? emit(["event": "failure", "error": String(describing: error), "samples": samples])
            exit(1)
        }
    }

    static func run() async throws {
        _ = try sample("empty-process")
        var captures: [Capture] = []
        var corpusDigest = SHA256()
        var corpusUTF8Bytes = 0
        var corpusCharacters = 0
        for index in 0..<count {
            let capture = autoreleasepool {
                let unicode = index % 3 == 0
                let marker = String(format: "folio%03d", index)
                let introduction = "\(marker) Planning review of delivery schedules, product requirements, customer research and project documentation. "
                let paragraph = introduction + (unicode
                    ? "Café résumé jalapeño équipe. מפתדרכים ותכנון עבודה. 東京の設計資料。 🧭\n"
                    : "Research interviews and design reviews inform the engineering plan and documentation.\n")
                let characterCount = characterLengths[index % characterLengths.count]
                let text = String(String(repeating: paragraph, count: characterCount / paragraph.count + 1).prefix(characterCount))
                corpusCharacters += text.count
                corpusUTF8Bytes += text.utf8.count
                corpusDigest.update(data: Data(text.utf8))
                let isOriginalNote = index % 4 == 1
                let capture = Capture(id: identity(index),
                    capturedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)),
                    timeZone: TimeZone(secondsFromGMT: 0)!, kind: isOriginalNote ? .text : .document,
                    originalText: isOriginalNote ? text : nil,
                    originalFilename: isOriginalNote ? nil : "document-\(index).pdf",
                    title: "Synthetic \(isOriginalNote ? "note" : "document") \(index)")
                if !isOriginalNote { capture.indexedText = text }
                return capture
            }
            captures.append(capture)
        }
        let corpusSHA256 = corpusDigest.finalize().map { String(format: "%02x", $0) }.joined()
        let construction = try await settle("constructed")
        try emit(["event": "constructed", "count": captures.count, "corpusCharacters": corpusCharacters,
            "corpusUTF8Bytes": corpusUTF8Bytes, "corpusSHA256": corpusSHA256, "samples": construction])

        let unicodeIDs = Set((0..<count).filter { $0 % 3 == 0 }.map(identity))
        let queries: [(String, Set<UUID>)] = [
            ("roadmapzeta", []),
            ("folio017", [identity(17)]),
            ("cafe", unicodeIDs),
            ("מפתדרכים", unicodeIDs),
            ("folio255", [identity(255)]),
            ("budgetomega", [])
        ]
        var results: [[String: Any]] = []
        var firstSearchSettled: [[String: Any]] = []
        for round in 0..<3 {
            for (index, query) in queries.enumerated() {
                let before = try sample("query-\(round)-\(index)-before")
                let started = ProcessInfo.processInfo.systemUptime
                let matches: Set<UUID> = autoreleasepool {
                    let groups = CaptureSearch.groups(captures: captures, query: query.0,
                        filter: .all, includeContext: false)
                    return Set(groups.flatMap(\.entries).filter(\.isMatch).map(\.id))
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                guard matches == query.1 else { throw Failure(description: "Search identity mismatch: \(query.0), round \(round)") }
                let after = try sample("query-\(round)-\(index)-after")
                let cpu = (after["cpuSeconds"] as! Double) - (before["cpuSeconds"] as! Double)
                let result: [String: Any] = ["query": query.0, "round": round, "queryIndex": index,
                    "milliseconds": elapsed * 1_000, "cpuSeconds": cpu,
                    "cpuPercentOneCore": 100 * cpu / elapsed, "matchCount": matches.count,
                    "exactIDsVerified": true, "before": before, "after": after]
                results.append(result)
                try emit(["event": "query", "result": result])
                if round == 0 && index == 0 { firstSearchSettled = try await settle("first-search-settled") }
            }
        }
        let repeatedSearchSettled = try await settle("repeated-search-settled")
        guard captures.count == count else { throw Failure(description: "Capture count changed") }
        captures.removeAll()
        let released = try await settle("models-released")
        try emit(["event": "complete", "scope": "production-domain-only-no-archive-or-UI",
            "captureCount": count, "documentCount": count * 3 / 4, "originalNoteCount": count / 4,
            "unicodeCaptureCount": unicodeIDs.count, "characterLengths": characterLengths,
            "corpusCharacters": corpusCharacters, "corpusUTF8Bytes": corpusUTF8Bytes, "corpusSHA256": corpusSHA256,
            "constructed": construction, "firstSearchSettled": firstSearchSettled,
            "repeatedSearchSettled": repeatedSearchSettled, "released": released,
            "queries": results, "samples": samples,
            "limitations": ["Small model-only fixture, not end-to-end installed-app or large-archive acceptance",
                "Footprint sampled at boundaries may miss transient peaks; process peak RSS is also recorded",
                "Search results are exact-ID checked; CPU and wall timing are uncontrolled local diagnostics",
                "Allocator retention after model release is not evidence of a leak"]])
    }
}
