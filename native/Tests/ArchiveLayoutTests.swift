import Foundation

@main struct ArchiveLayoutTests {
    @MainActor static var checks = 0
    @MainActor static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        checks += 1
        if try !value() { throw NSError(domain: "DaBinArchiveTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor static func rejects(_ action: () throws -> Void, _ message: String) throws {
        var rejected = false
        do { try action() } catch { rejected = true }
        try expect(rejected, message)
    }
    static func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    @MainActor private static func checkGeneratedFileIntegrity(in scratch: URL) throws {
        let files = FileManager.default
        let root = scratch.appendingPathComponent("GeneratedFileIntegrity", isDirectory: true)
        let capture = Capture(capturedAt: date("2026-10-17T10:00:00Z"), kind: .text,
            originalText: "Exact fictional generated original.\n", title: "Fictional sidecar integrity")
        let archive = DailyArchive(root: root)
        try archive.synchronize(capture)
        let path = try DailyArchive.captureRelativePath(id: capture.id, capturedAt: capture.capturedAt,
            captureDay: capture.captureDay, utcOffset: capture.captureUTCOffsetSeconds)
        let markdown = try archive.safeURL(path + "/Capture.md")
        let manifest = try archive.safeURL(path + "/.dabin-generated.json")
        let originalManifest = try Data(contentsOf: manifest)
        let lateEdit = Data("Fictional edit arriving after the first generated-file inspection.\n".utf8)
        capture.comment = "A new committed comment requiring regenerated Markdown."
        var injected = false
        let racing = DailyArchive(root: root, beforeGeneratedWrite: { relative in
            if relative == path + "/Capture.md", !injected {
                injected = true
                try lateEdit.write(to: markdown, options: .atomic)
            }
        })
        try rejects({ try racing.synchronize(capture) }, "A late outside edit blocks generated replacement instead of being silently overwritten")
        try expect(injected && (try Data(contentsOf: markdown)) == lateEdit,
            "The exact late outside edit remains at its original pathname after rejected refresh")
        try expect(try Data(contentsOf: manifest) == originalManifest,
            "A failed refresh does not advance the generated ownership manifest")
        try archive.synchronize(capture)
        let edits = try archive.safeURL(path + "/Local edits")
        let recovered = try files.contentsOfDirectory(at: edits, includingPropertiesForKeys: nil)
        try expect(try recovered.contains { try Data(contentsOf: $0) == lateEdit },
            "A subsequent stable refresh preserves the complete late edit in Local edits")
        try expect(try String(contentsOf: markdown, encoding: .utf8).contains(capture.comment),
            "After preservation the generated document still contains the current committed comment")

        // Equal bytes do not authorize replacing a different outside inode.
        let expectedBytes = try Data(contentsOf: markdown)
        capture.comment = "A second committed comment."
        var replaced = false
        let replacement = DailyArchive(root: root, beforeGeneratedWrite: { relative in
            if relative == path + "/Capture.md", !replaced {
                replaced = true
                try files.removeItem(at: markdown)
                try expectedBytes.write(to: markdown, options: .withoutOverwriting)
            }
        })
        try rejects({ try replacement.synchronize(capture) }, "An outside inode replacement is rejected even when its bytes match the earlier version")
        try expect(replaced && (try Data(contentsOf: markdown)) == expectedBytes,
            "The substituted outside inode remains untouched after rejection")
        try archive.synchronize(capture)

        // No small limit is imposed on user-authored generated Markdown edits.
        let large = try FileHandle(forWritingTo: markdown)
        let prefix = Data("FICTIONAL LARGE OUTSIDE EDIT\n".utf8)
        let suffix = Data("\nFICTIONAL OUTSIDE EDIT END".utf8)
        try large.truncate(atOffset: 0)
        try large.write(contentsOf: prefix)
        try large.truncate(atOffset: 8 * 1_024 * 1_024)
        try large.seek(toOffset: 8 * 1_024 * 1_024 - UInt64(suffix.count))
        try large.write(contentsOf: suffix)
        try large.close()
        let largeBefore = try OriginalFileStorage.verify(markdown)
        try archive.synchronize(capture)
        var matchingLargeCopies: [URL] = []
        for file in try files.contentsOfDirectory(at: edits, includingPropertiesForKeys: nil) {
            let value = try OriginalFileStorage.verify(file)
            if value.byteCount == largeBefore.byteCount && value.sha256 == largeBefore.sha256 { matchingLargeCopies.append(file) }
        }
        try expect(largeBefore.byteCount == 8 * 1_024 * 1_024 && matchingLargeCopies.count == 1,
            "An eight-MiB outside Markdown edit is preserved byte-for-byte without a new small document cap")
        let largeCopy = try FileHandle(forReadingFrom: matchingLargeCopies[0])
        try expect(try largeCopy.read(upToCount: prefix.count) == prefix, "The large preserved edit retains its exact first bytes")
        try largeCopy.seek(toOffset: UInt64(largeBefore.byteCount) - UInt64(suffix.count))
        try expect(try largeCopy.read(upToCount: suffix.count) == suffix, "The large preserved edit retains its exact final bytes")
        try largeCopy.close()
        let copiesBeforeRepeat = try files.contentsOfDirectory(at: edits, includingPropertiesForKeys: nil).count
        try archive.synchronize(capture)
        try expect(try files.contentsOfDirectory(at: edits, includingPropertiesForKeys: nil).count == copiesBeforeRepeat,
            "An unchanged repeat refresh does not duplicate a large preservation copy")

        // Creation is also conditional: a fresh outside file must not be
        // replaced merely because the first inspection saw no generated file.
        let fresh = Capture(capturedAt: date("2026-10-18T10:00:00Z"), kind: .text,
            originalText: "Fictional fresh original", title: "Fictional appearing sidecar")
        let freshPath = try DailyArchive.captureRelativePath(id: fresh.id, capturedAt: fresh.capturedAt,
            captureDay: fresh.captureDay, utcOffset: fresh.captureUTCOffsetSeconds)
        let appearingContent = root.appendingPathComponent(freshPath + "/Content.txt")
        let appeared = Data("An outside file appeared during first refresh".utf8)
        let creationRace = DailyArchive(root: root, beforeGeneratedWrite: { relative in
            if relative == freshPath + "/Content.txt" { try appeared.write(to: appearingContent, options: .withoutOverwriting) }
        })
        try rejects({ try creationRace.synchronize(fresh) }, "A first refresh refuses a newly appearing outside sidecar")
        try expect(try Data(contentsOf: appearingContent) == appeared,
            "The first-refresh creation race leaves the exact newly appearing outside bytes intact")
        try expect(!files.fileExists(atPath: root.appendingPathComponent(freshPath + "/.dabin-generated.json").path),
            "First-refresh rejection does not publish an ownership manifest claiming the outside file")

        let fixture = root.appendingPathComponent("DescriptorFixture.json")
        let bytes = Data("{\"fictional\":true}".utf8)
        try bytes.write(to: fixture)
        guard let snapshot = try GeneratedFileSnapshot.inspectIfPresent(fixture) else {
            throw NSError(domain: "DaBinArchiveTests", code: 2)
        }
        try expect(try snapshot.metadataIfWithinLimit(at: fixture, maximumBytes: bytes.count) == bytes,
            "Bounded manifest decoding accepts exact-limit bytes bound to the inspected inode and digest")
        try expect(try snapshot.metadataIfWithinLimit(at: fixture, maximumBytes: bytes.count - 1) == nil,
            "A larger outside manifest is unknown ownership rather than a truncated decode")
        try Data("changed after inspection".utf8).write(to: fixture)
        try rejects({ _ = try snapshot.metadataIfWithinLimit(at: fixture, maximumBytes: 1_024) },
            "Manifest replacement/change never supplies ownership hashes from a different snapshot")
        try rejects({ try GeneratedFileSnapshot.require(snapshot, at: fixture) },
            "Changed expected bytes cannot authorize generated replacement")
        let absent = root.appendingPathComponent("Appearing.txt")
        try GeneratedFileSnapshot.require(nil, at: absent)
        try bytes.write(to: absent)
        try rejects({ try GeneratedFileSnapshot.require(nil, at: absent) },
            "A file appearing at a formerly absent generated pathname cannot be overwritten")
        let occupied = root.appendingPathComponent("Occupied recovery copy.txt")
        let occupiedBytes = Data("Fictional preexisting recovery copy".utf8)
        try occupiedBytes.write(to: occupied)
        guard let current = try GeneratedFileSnapshot.inspectIfPresent(fixture) else {
            throw NSError(domain: "DaBinArchiveTests", code: 3)
        }
        try rejects({ try current.preserve(from: fixture, to: occupied) },
            "Preservation never overwrites an existing recovery destination")
        try expect(try Data(contentsOf: occupied) == occupiedBytes,
            "A recovery-destination collision leaves its original bytes untouched")
        let link = root.appendingPathComponent("DescriptorLink.json")
        try files.createSymbolicLink(at: link, withDestinationURL: fixture)
        try rejects({ _ = try GeneratedFileSnapshot.inspectIfPresent(link) },
            "Descriptor snapshots reject symbolic-link entries without following their targets")
        try expect(try Data(contentsOf: fixture) == Data("changed after inspection".utf8),
            "Rejected metadata/identity checks preserve the exact outside target bytes")
    }

    @MainActor static func main() throws {
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appendingPathComponent("DaBinArchiveTests-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: scratch) }
        let root = scratch.appendingPathComponent("Library", isDirectory: true)
        let archive = DailyArchive(root: root)
        let id = UUID(uuidString: "12345678-1234-1234-1234-123456789ABC")!
        let capturedAt = date("2026-09-22T08:04:05Z")
        let path = try DailyArchive.captureRelativePath(id: id, capturedAt: capturedAt, captureDay: "2026-09-22", utcOffset: 10_800)
        try expect(path == "Archive/2026/09 September/22 Tuesday September 2026/11-04-05 - \(id.uuidString)", "Readable year/month/day/time hierarchy")
        try expect(try DailyArchive.dayRelativePath(captureDay: "2024-02-29") == "Archive/2024/02 February/29 Thursday February 2024", "Leap day and weekday")
        try expect(try DailyArchive.dayRelativePath(captureDay: "2027-01-01") == "Archive/2027/01 January/01 Friday January 2027", "Year boundary and chronological prefixes")
        for invalid in ["2026-02-29", "2026-02-30", "2026-04-31", "2026-00-01", "2026-13-01", "2026-01-00", "2026-1-01", "26-01-01", "0000-01-01", "2026-09-22/../bad", "２０２６-０９-２２"] {
            try rejects({ _ = try DailyArchive.dayRelativePath(captureDay: invalid) }, "Reject invalid stored day \(invalid)")
        }
        try rejects({ _ = try DailyArchive.captureRelativePath(id: id, capturedAt: capturedAt, captureDay: "2026-09-22", utcOffset: 100_000) }, "Reject invalid UTC offset")
        let localYear = try DailyArchive.captureRelativePath(id: id, capturedAt: date("2026-01-01T00:30:00Z"), captureDay: "2025-12-31", utcOffset: -28_800)
        try expect(localYear.contains("Archive/2025/12 December/31 Wednesday December 2025/16-30-00"), "Stored day and offset survive a different current timezone")
        let dstFirst = try DailyArchive.captureRelativePath(id: id, capturedAt: date("2026-11-01T05:30:00Z"), captureDay: "2026-11-01", utcOffset: -14_400)
        let dstSecond = try DailyArchive.captureRelativePath(id: UUID(), capturedAt: date("2026-11-01T06:30:00Z"), captureDay: "2026-11-01", utcOffset: -18_000)
        try expect(dstFirst.contains("01-30-00") && dstSecond.contains("01-30-00") && dstFirst != dstSecond, "Repeated DST hour remains collision free")
        let originalPath = try DailyArchive.originalRelativePath(id: id, capturedAt: capturedAt, captureDay: "2026-09-22", utcOffset: 10_800, filename: "../../private:notes.pdf")
        try expect(originalPath == path + "/Original/_.._private_notes.pdf", "Original filename loses path semantics")
        for unsafe in ["", "/etc/passwd", "../outside", "Archive/../outside", "Archive//empty", "Archive/./item", "Archive/trailing/", "Archive\\outside", "Archive/nul\0", "Archive/line\nbreak"] {
            try rejects({ _ = try archive.safeURL(unsafe) }, "Reject unsafe relative path")
        }
        let original = try archive.ensureDirectory(path + "/Original").appendingPathComponent("notes.pdf")
        let originalBytes = Data("unchanged original".utf8)
        try originalBytes.write(to: original)
        let exactText = "  Copied text\nwith `literal` content, 🟣, and a final newline.\n"
        let capture = Capture(id: id, capturedAt: capturedAt, timeZone: TimeZone(secondsFromGMT: 10_800)!, kind: .text,
                              originalText: exactText, title: "Copied text", sourceFilePath: "/Users/demo/Notes/source.txt")
        try archive.synchronize(capture)
        let record = try archive.safeURL(path)
        let contentURL = record.appendingPathComponent("Content.txt")
        let jsonURL = record.appendingPathComponent("Capture.json")
        let markdownURL = record.appendingPathComponent("Capture.md")
        try expect(try Data(contentsOf: contentURL) == Data(exactText.utf8), "Content.txt preserves original bytes without whitespace normalization")
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(CaptureSnapshot.self, from: Data(contentsOf: jsonURL))
        try expect(snapshot.id == id && snapshot.originalText == exactText && snapshot.sourceFilePath == capture.sourceFilePath, "Snapshot metadata decodes independently")
        let markdown = try String(contentsOf: markdownURL, encoding: .utf8)
        try expect(markdown.contains("Captured time: 11:04:05") && markdown.contains("Source path: /Users/demo/Notes/source.txt"), "Readable capture time and source path")
        let fixedModificationDate = date("2020-01-01T00:00:00Z")
        try files.setAttributes([.modificationDate: fixedModificationDate], ofItemAtPath: jsonURL.path)
        try archive.synchronize(capture)
        try expect((try files.attributesOfItem(atPath: jsonURL.path))[.modificationDate] as? Date == fixedModificationDate, "Identical synchronization does not rewrite files")
        try expect(!files.fileExists(atPath: record.appendingPathComponent("Local edits").path), "Unchanged synchronization creates no edit backups")
        capture.comment = "A comment from DaBin"
        try archive.synchronize(capture)
        try expect(!files.fileExists(atPath: record.appendingPathComponent("Local edits").path), "Owned generated sidecars update without needless backups")
        try expect(try String(contentsOf: markdownURL, encoding: .utf8).contains(capture.comment), "Comment changes reach Markdown")
        let external = Data("An externally edited archive note".utf8)
        try external.write(to: markdownURL)
        try archive.synchronize(capture)
        let backups = record.appendingPathComponent("Local edits")
        let preserved = try files.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
        try expect(preserved.count == 1 && (try Data(contentsOf: preserved[0])) == external, "External edit preserved before regenerated sidecar replacement")
        try archive.synchronize(capture)
        try expect(try files.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil).count == 1, "Repeated sync does not duplicate the same edit backup")
        let manifest = record.appendingPathComponent(".dabin-generated.json")
        let malformed = Data("user-created manifest text".utf8)
        try malformed.write(to: manifest)
        try archive.synchronize(capture)
        let afterMalformed = try files.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
        try expect(afterMalformed.count == 2 && (try afterMalformed.contains { try Data(contentsOf: $0) == malformed }), "Unknown ownership manifest is preserved")
        try expect(try Data(contentsOf: original) == originalBytes, "Sidecar synchronization never changes originals")
        let task = Capture(capturedAt: capturedAt, timeZone: TimeZone(secondsFromGMT: 0)!, kind: .task, originalText: "Make something", title: "Make something")
        task.isCompleted = true; task.reminderAt = date("2026-09-23T10:00:00Z"); task.reminderTimeZoneID = "Asia/Jerusalem"; task.notificationState = "paused"
        try archive.synchronize(task)
        let taskPath = try DailyArchive.captureRelativePath(id: task.id, capturedAt: task.capturedAt, captureDay: task.captureDay, utcOffset: task.captureUTCOffsetSeconds)
        let taskMD = try String(contentsOf: archive.safeURL(taskPath + "/Capture.md"), encoding: .utf8)
        try expect(taskMD.contains("Status: Completed") && taskMD.contains("Reminder: 2026-09-23T10:00:00Z") && taskMD.contains("Reminder state: paused"), "Task completion and reminder remain readable")
        let link = Capture(capturedAt: capturedAt, kind: .link, originalURL: "https://example.test/page?a=1&b=2", originalText: " https://example.test/page?a=1&b=2 ", title: "Example")
        try archive.synchronize(link)
        let linkPath = try DailyArchive.captureRelativePath(id: link.id, capturedAt: link.capturedAt, captureDay: link.captureDay, utcOffset: link.captureUTCOffsetSeconds)
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: archive.safeURL(linkPath + "/Link.webloc")), format: nil) as? [String: String]
        try expect(plist?["URL"] == link.originalURL, "Link file is a valid XML web location preserving URL characters")
        try expect(try String(contentsOf: archive.safeURL(linkPath + "/Content.txt"), encoding: .utf8) == link.originalText, "Link capture also keeps exact text")
        let outside = scratch.appendingPathComponent("Outside", isDirectory: true)
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: root.appendingPathComponent("Escape"), withDestinationURL: outside)
        try rejects({ _ = try archive.safeURL("Escape/file") }, "Reject symlink ancestor escaping root")
        try rejects({ _ = try archive.ensureDirectory("Escape/new") }, "Directory creation cannot cross symlink")
        try expect(!files.fileExists(atPath: outside.appendingPathComponent("new").path), "Symlink rejection leaves external directory untouched")
        try files.createSymbolicLink(at: root.appendingPathComponent("Dangling"), withDestinationURL: scratch.appendingPathComponent("Missing"))
        try rejects({ _ = try archive.safeURL("Dangling") }, "Reject dangling symlink")
        let outsideText = outside.appendingPathComponent("external.txt")
        try external.write(to: outsideText)
        try files.removeItem(at: markdownURL)
        try files.createSymbolicLink(at: markdownURL, withDestinationURL: outsideText)
        try rejects({ try archive.synchronize(capture) }, "Reject generated sidecar replaced by symlink")
        try expect(try Data(contentsOf: outsideText) == external, "Sidecar symlink cannot overwrite external file")
        let rootLink = scratch.appendingPathComponent("RootLink")
        try files.createSymbolicLink(at: rootLink, withDestinationURL: root)
        try rejects({ _ = try DailyArchive(root: rootLink).safeURL("Archive") }, "Reject symbolic archive root")
        try Data("file occupies folder".utf8).write(to: root.appendingPathComponent("Occupied"))
        try rejects({ _ = try archive.ensureDirectory("Occupied/child") }, "Existing regular file cannot become parent directory")
        try checkGeneratedFileIntegrity(in: scratch)
        print("PASS: \(checks) archive layout, provenance, exact-content, edit preservation, and path safety checks")
    }
}
