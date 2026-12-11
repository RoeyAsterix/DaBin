import Foundation
import Combine
import UniformTypeIdentifiers

enum CaptureKind: String, Codable, CaseIterable, Sendable {
    case link, text, image, video, pdf, document, ai, file, task

    var supportsPreviewZoom: Bool { self == .image || self == .pdf }
}

/// How an immutable capture receipt entered DaBin. Manual is the safe legacy
/// default; automatic origins are only assigned by the opt-in monitor.
enum CaptureOrigin: String, Codable, CaseIterable, Sendable {
    case manual
    case automaticClipboard
    case automaticScreenshot
    case watchedExport
    case aiWork

    // Clipboard and screenshot events participate in automatic hourly batches.
    var isAutomatic: Bool { self == .automaticClipboard || self == .automaticScreenshot }

    /// Older builds strictly validate the base origin. Persist this extra
    /// distinction in an optional field they can skip when reading an archive.
    var compatibleBase: String { self == .watchedExport ? Self.manual.rawValue : rawValue }

    static func resolvedRaw(_ raw: String?, fromWatchedExportFolder watched: Bool?) -> String {
        let base = raw ?? Self.manual.rawValue
        return watched == true && base == Self.manual.rawValue ? Self.watchedExport.rawValue : base
    }

    var displayName: String {
        switch self {
        case .manual: return "Manual capture"
        case .watchedExport: return "Watched export folder"
        case .aiWork: return "AI work"
        case .automaticClipboard: return "Copied content"
        case .automaticScreenshot: return "Screenshot"
        }
    }
}

/// Metadata shared by every saved item produced by one user action. Keeping the
/// action ID separate from Capture.id lets an automatic multi-item copy count as
/// one action in the hourly feed.
struct CaptureReceiptContext: Sendable {
    let origin: CaptureOrigin
    let automaticActionID: UUID?
    let sourceApplicationName: String?
    let sourceApplicationBundleIdentifier: String?

    static let manual = CaptureReceiptContext(origin: .manual, automaticActionID: nil,
                                               sourceApplicationName: nil,
                                               sourceApplicationBundleIdentifier: nil)

    static let watchedExport = CaptureReceiptContext(origin: .watchedExport, automaticActionID: nil,
                                                      sourceApplicationName: nil, sourceApplicationBundleIdentifier: nil)

    static func automatic(_ origin: CaptureOrigin, actionID: UUID = UUID(),
                          sourceApplicationName: String? = nil,
                          sourceApplicationBundleIdentifier: String? = nil) -> CaptureReceiptContext {
        precondition(origin.isAutomatic)
        return CaptureReceiptContext(origin: origin, automaticActionID: actionID,
                                     sourceApplicationName: sourceApplicationName,
                                     sourceApplicationBundleIdentifier: sourceApplicationBundleIdentifier)
    }
}

/// Provenance explicitly supplied by a transfer, never inferred from surrounding apps.
struct CaptureSource: Sendable {
    let filePath: String?
    let url: String?
    static let unknown = CaptureSource()

    init(filePath: String? = nil, url: String? = nil) {
        self.filePath = filePath
        self.url = url
    }
}

enum CaptureFilter: String, CaseIterable, Identifiable {
    case all, text, links, files, media, tasks, pdfs, images, voice
    var id: String { rawValue }
    var title: String { self == .pdfs ? "PDFs" : rawValue.capitalized }
    func includes(_ kind: CaptureKind) -> Bool {
        switch self {
        case .all: return true
        case .text: return kind == .text
        case .links: return kind == .link
        case .media: return kind == .image || kind == .video
        case .files: return [.pdf, .document, .ai, .file].contains(kind)
        case .tasks: return kind == .task
        case .pdfs: return kind == .pdf
        case .images: return kind == .image
        case .voice: return false // Audio recordings use voice metadata on their file receipt.
        }
    }

    /// Task status is independent of content type: an image task remains an
    /// image in Media and is also available in Tasks.
    func includes(_ capture: Capture) -> Bool {
        if self == .tasks { return capture.isTask }
        if self == .voice { return capture.voiceMetadata != nil }
        if let path = capture.aiWork?.path, capture.kind == .text {
            if self == .pdfs { return AIWorkFileType.type(for: path) == .pdf }
            if self == .images {
                let ext = (path as NSString).pathExtension
                return UTType(filenameExtension: ext)?.conforms(to: .image) == true
            }
            if self == .files { return true }
            if self == .text { return false }
        }
        return includes(capture.kind)
    }
}

final class Capture: ObservableObject, Identifiable {
    private(set) var id: UUID
    private(set) var capturedAt: Date
    private(set) var captureDay: String
    private(set) var captureTimeZoneID: String
    private(set) var captureUTCOffsetSeconds: Int
    private(set) var kindRaw: String
    private(set) var originalURL: String?
    private(set) var originalText: String?
    private(set) var sourceFilePath: String?
    private(set) var sourceURL: String?
    private(set) var attachmentRelativePath: String?
    private(set) var originalFilename: String?
    private(set) var contentType: String?
    private(set) var byteCount: Int64?
    private(set) var captureOriginRaw: String
    private(set) var automaticActionID: UUID?
    private(set) var sourceApplicationName: String?
    private(set) var sourceApplicationBundleIdentifier: String?
    private(set) var aiWork: AIWorkMetadata?
    @Published private(set) var aiApproval: AIWorkApproval?
    /// A task attachment remains an independently archived receipt with immutable content.
    @Published private(set) var parentTaskID: UUID?
    @Published private(set) var voiceMetadata: VoiceCaptionMetadata?
    @Published var title: String
    @Published var hasCustomTitle = false
    @Published var previewDescription: String
    @Published var thumbnailRelativePath: String?
    @Published var previewState: String
    @Published var previewError: String?
    /// Searchable text derived locally from the saved original. It is metadata,
    /// never a replacement for the immutable image or document bytes.
    @Published var indexedText: String {
        didSet {
            // Canonically equivalent source spellings can display differently.
            if !oldValue.utf8.elementsEqual(indexedText.utf8) { indexedSearchIndex = nil }
        }
    }
    @Published var contentIndexState: String
    @Published var contentIndexError: String?
    @Published var contentIndexVersion: Int
    @Published var contentIndexCanRetry: Bool
    @Published var comment: String
    @Published private(set) var commentEntries: [CaptureCommentEntry] = []
    @Published private(set) var convertedToTask = false
    @Published var isCompleted: Bool
    @Published var isMinimized: Bool
    /// Optional organization never changes the original capture or its receipt date.
    @Published var isPinned = false
    @Published var projectName: String?
    /// Work scheduling is editable metadata, independent of the immutable receipt and notification time.
    @Published private(set) var taskPlanning: TaskPlanning?
    @Published private(set) var pasteHistory: [CapturePasteEvent] = []
    /// A soft-deleted record keeps its originals until explicitly removed forever.
    @Published var deletedAt: Date?
    @Published var reminderAt: Date?
    @Published var reminderTimeZoneID: String?
    @Published var reminderRevision: Int
    @Published private(set) var reminderAcknowledgment: CaptureReminderAcknowledgment?
    @Published var notificationState: String
    private(set) var createdAt: Date
    @Published var updatedAt: Date
    private var indexedSearchIndex: SearchTextIndex?
    private var originalSearchIndex: SearchTextIndex?
    private var aiWorkSearchIndex: SearchTextIndex?
    var kind: CaptureKind { CaptureKind(rawValue: kindRaw) ?? .file }

    func validatedTitle(_ proposed: String) throws -> String {
        let trimmed = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2_000 else {
            throw CaptureStoreError.invalidTitle(isTask: isTask)
        }
        return trimmed
    }
    var isTask: Bool { kind == .task || convertedToTask }
    var captureOrigin: CaptureOrigin { CaptureOrigin(rawValue: captureOriginRaw) ?? .manual }
    // Website access requires a positively known manual receipt. The display
    // fallback for legacy/future origins must never grant network consent.
    var permitsWebsitePreview: Bool { captureOriginRaw == CaptureOrigin.manual.rawValue }
    var commentThread: [CaptureCommentEntry] {
        CaptureCommentThread.resolved(commentEntries, legacyText: comment, captureID: id)
    }
    var commentCount: Int { commentThread.count }
    var reminderOccurrence: CaptureReminderOccurrence? {
        reminderAt.map { CaptureReminderOccurrence(captureID: id, revision: reminderRevision, dueAt: $0) }
    }
    var isReminderAcknowledged: Bool {
        guard let reminderAt, let reminderAcknowledgment else { return false }
        return reminderAcknowledgment.revision == reminderRevision && reminderAcknowledgment.dueAt == reminderAt
    }
    var focusOccurrence: CaptureFocusOccurrence? {
        taskPlanning?.focusSession?.completedAlertID.map { CaptureFocusOccurrence(captureID: id, completionID: $0) }
    }
    var normalizedIndexedTextForSearch: String { CaptureSearch.normalized(indexedText) }
    var normalizedOriginalTextForSearch: String { CaptureSearch.normalized(originalText ?? "") }

    func originalTextContains(_ word: String) -> Bool {
        guard let originalText, !originalText.isEmpty else { return "".contains(word) }
        if originalSearchIndex == nil { originalSearchIndex = SearchTextIndex(originalText) }
        return originalSearchIndex!.contains(word)
    }

    fileprivate var searchableIndexedText: SearchTextIndex {
        if let indexedSearchIndex { return indexedSearchIndex }
        // Some captures intentionally have identical original and indexed text.
        // Reuse its index only for identical bytes, preserving snippet spelling.
        if let originalText, originalText.utf8.elementsEqual(indexedText.utf8) {
            if originalSearchIndex == nil { originalSearchIndex = SearchTextIndex(originalText) }
            indexedSearchIndex = originalSearchIndex
        } else {
            indexedSearchIndex = SearchTextIndex(indexedText)
        }
        return indexedSearchIndex!
    }

    // Older Codex imports also stored conversational turns and working files.
    // Keep them available to the chat reader, and keep explicitly used cards visible.
    var showsWorkspaceCard: Bool {
        guard let work = aiWork, work.source == "Codex", !work.isCodexDeliverable else { return true }
        return hasUserCardActivity
    }

    var hasUserCardActivity: Bool {
        isTask || isPinned || hasCustomTitle || parentTaskID != nil || reminderAt != nil
            || !comment.isEmpty || !commentEntries.isEmpty || !pasteHistory.isEmpty
            || aiApproval != nil || aiWork?.confirmedInputIDs?.isEmpty == false
    }

    func bodyContains(_ word: String) -> Bool {
        if originalTextContains(word) { return true }
        if let aiWork {
            if aiWorkSearchIndex == nil {
                let messages: [String?] = [aiWork.threadTitle, aiWork.path, aiWork.precedingPrompts?.last,
                                aiWork.prompt, aiWork.assistantReply, aiWork.followingPrompt,
                                aiApproval.map { _ in "Approved" }, aiApproval?.reason]
                aiWorkSearchIndex = SearchTextIndex(messages.compactMap { $0 }.joined(separator: "\n"))
            }
            if aiWorkSearchIndex?.contains(word) == true { return true }
        }
        guard !indexedText.isEmpty else { return "".contains(word) }
        let index = searchableIndexedText
        // A miss in a shared original/indexed body is already conclusive.
        guard index !== originalSearchIndex else { return false }
        return index.contains(word)
    }

    func indexedTextContains(_ word: String) -> Bool {
        guard !indexedText.isEmpty else { return "".contains(word) }
        return searchableIndexedText.contains(word)
    }

    func indexedTextBestLine(matching words: [String]) -> String? {
        guard !indexedText.isEmpty else { return nil }
        return searchableIndexedText.bestLine(matching: words)
    }

    init(id: UUID = UUID(), capturedAt: Date = Date(), timeZone: TimeZone = .current,
         kind: CaptureKind, originalURL: String? = nil, originalText: String? = nil,
         attachmentRelativePath: String? = nil, originalFilename: String? = nil,
         contentType: String? = nil, byteCount: Int64? = nil, title: String,
         captureDay: String? = nil, captureTimeZoneID: String? = nil,
         captureUTCOffsetSeconds: Int? = nil, sourceFilePath: String? = nil, sourceURL: String? = nil,
         receipt: CaptureReceiptContext = .manual, parentTaskID: UUID? = nil, aiWork: AIWorkMetadata? = nil) {
        self.id = id
        self.aiWork = aiWork
        self.parentTaskID = parentTaskID
        self.capturedAt = capturedAt
        self.captureDay = captureDay ?? CaptureCalendar.dayString(capturedAt, timeZone: timeZone)
        self.captureTimeZoneID = captureTimeZoneID ?? timeZone.identifier
        self.captureUTCOffsetSeconds = captureUTCOffsetSeconds ?? timeZone.secondsFromGMT(for: capturedAt)
        // Legacy snapshots stored Figma editor links as text. Resolve both new
        // and restored cards here so filtering, opening and exporting agree.
        let figmaLink = aiWork?.figmaLinkCardURL
        let resolvedKind: CaptureKind = figmaLink == nil ? kind : .link
        let resolvedURL = figmaLink ?? originalURL
        self.kindRaw = resolvedKind.rawValue
        self.originalURL = resolvedURL
        self.originalText = figmaLink ?? originalText
        self.sourceFilePath = sourceFilePath
        self.sourceURL = figmaLink ?? sourceURL ?? (resolvedKind == .link ? resolvedURL : nil)
        self.attachmentRelativePath = attachmentRelativePath
        self.originalFilename = originalFilename
        self.contentType = contentType
        self.byteCount = byteCount
        self.captureOriginRaw = receipt.origin.rawValue
        self.automaticActionID = receipt.origin.isAutomatic ? receipt.automaticActionID : nil
        self.sourceApplicationName = receipt.sourceApplicationName
        self.sourceApplicationBundleIdentifier = receipt.sourceApplicationBundleIdentifier
        self.title = title
        self.previewDescription = ""
        self.previewState = "idle"
        self.indexedText = ""
        self.contentIndexState = "idle"
        self.contentIndexVersion = 0
        self.contentIndexCanRetry = false
        self.comment = ""
        self.isCompleted = false
        self.isMinimized = false
        self.reminderRevision = 0
        self.notificationState = "none"
        self.createdAt = Date()
        self.updatedAt = self.createdAt
    }

    /// Called after the store commits supplemental provenance for this same exchange.
    func setEnrichedAIWork(_ metadata: AIWorkMetadata) {
        objectWillChange.send()
        aiWork = metadata
        if let link = metadata.figmaLinkCardURL {
            if originalText != link { originalSearchIndex = nil }
            originalURL = link
            originalText = link
            sourceURL = link
        }
        aiWorkSearchIndex = nil
    }

    func setAIApproval(_ value: AIWorkApproval?) {
        aiApproval = value
        aiWorkSearchIndex = nil
    }

    // Repository-coordinated relocation changes only managed storage, never provenance.
    func relocateManagedAttachment(to relativePath: String) {
        guard attachmentRelativePath != relativePath else { return }
        objectWillChange.send()
        attachmentRelativePath = relativePath
    }

    /// Only a store-verified reMarkable mirror may advance its saved PDF. The
    /// receipt identity/date and all user-authored work remain unchanged.
    func setReMarkableOriginal(path: String, filename: String, byteCount: Int64?) {
        objectWillChange.send()
        attachmentRelativePath = path
        originalFilename = filename
        self.byteCount = byteCount
    }

    // Store-coordinated task conversion leaves immutable receipt/content fields intact.
    func setConvertedToTask(_ value: Bool) { convertedToTask = value }
    func setParentTaskID(_ value: UUID?) { parentTaskID = value }
    func setVoiceMetadata(_ value: VoiceCaptionMetadata?) { voiceMetadata = value }
    func setTaskPlanning(_ value: TaskPlanning?) { taskPlanning = value }
    func setPasteHistory(_ value: [CapturePasteEvent]) { pasteHistory = value }
    func setCommentEntries(_ value: [CaptureCommentEntry]) { commentEntries = value }
    func setReminderAcknowledgment(_ value: CaptureReminderAcknowledgment?) { reminderAcknowledgment = value }

    convenience init(snapshot: CaptureSnapshot) {
        let origin = CaptureOrigin.resolvedRaw(snapshot.captureOriginRaw, fromWatchedExportFolder: snapshot.fromWatchedExportFolder)
        self.init(id: snapshot.id, capturedAt: snapshot.capturedAt,
                  timeZone: TimeZone(identifier: snapshot.captureTimeZoneID) ?? TimeZone(secondsFromGMT: snapshot.captureUTCOffsetSeconds) ?? TimeZone(secondsFromGMT: 0)!,
                  kind: CaptureKind(rawValue: snapshot.kindRaw) ?? .file, originalURL: snapshot.originalURL,
                  originalText: snapshot.originalText, attachmentRelativePath: snapshot.attachmentRelativePath,
                  originalFilename: snapshot.originalFilename, contentType: snapshot.contentType,
                  byteCount: snapshot.byteCount, title: snapshot.title, captureDay: snapshot.captureDay,
                  captureTimeZoneID: snapshot.captureTimeZoneID, captureUTCOffsetSeconds: snapshot.captureUTCOffsetSeconds,
                  sourceFilePath: snapshot.sourceFilePath, sourceURL: snapshot.sourceURL,
                  receipt: CaptureReceiptContext(
                    origin: CaptureOrigin(rawValue: origin) ?? .manual,
                    automaticActionID: snapshot.automaticActionID,
                    sourceApplicationName: snapshot.sourceApplicationName,
                    sourceApplicationBundleIdentifier: snapshot.sourceApplicationBundleIdentifier),
                  parentTaskID: snapshot.parentTaskID, aiWork: snapshot.aiWork)
        // Preserve explicit future/damaged values so reopening cannot turn an
        // unknown receipt into a manual capture eligible for website requests.
        self.captureOriginRaw = origin
        self.hasCustomTitle = snapshot.hasCustomTitle ?? false
        self.previewDescription = snapshot.previewDescription
        self.thumbnailRelativePath = snapshot.thumbnailRelativePath
        self.previewState = snapshot.previewState
        self.previewError = snapshot.previewError
        self.indexedText = snapshot.indexedText ?? ""
        self.contentIndexState = snapshot.contentIndexState ?? "idle"
        self.contentIndexError = snapshot.contentIndexError
        self.contentIndexVersion = snapshot.contentIndexVersion ?? 0
        self.contentIndexCanRetry = snapshot.contentIndexCanRetry ?? false
        self.comment = snapshot.comment
        self.aiApproval = snapshot.aiApproval
        self.voiceMetadata = snapshot.voiceMetadata
        self.commentEntries = snapshot.commentEntries ?? []
        self.convertedToTask = snapshot.convertedToTask ?? false
        self.isCompleted = self.isTask && (snapshot.isCompleted ?? false)
        self.isMinimized = snapshot.isMinimized ?? false
        self.isPinned = snapshot.isPinned ?? false
        self.projectName = snapshot.projectName
        self.taskPlanning = snapshot.taskPlanning
        self.pasteHistory = snapshot.pasteHistory ?? []
        self.deletedAt = snapshot.deletedAt
        self.reminderAt = snapshot.reminderAt
        self.reminderTimeZoneID = snapshot.reminderTimeZoneID
        self.reminderRevision = snapshot.reminderRevision
        self.reminderAcknowledgment = snapshot.reminderAcknowledgment
        self.notificationState = snapshot.notificationState
        self.createdAt = snapshot.createdAt
        self.updatedAt = snapshot.updatedAt
    }
}

// Versioned payload in the local Core Data record. Receipt fields have no public setters.
struct CaptureSnapshot: Codable {
    let schemaVersion: Int
    let id: UUID
    let capturedAt: Date
    let captureDay: String
    let captureTimeZoneID: String
    let captureUTCOffsetSeconds: Int
    let kindRaw: String
    private(set) var originalURL: String?
    private(set) var originalText: String?
    // Optional fields decode as nil in v1 records, preserving existing databases.
    let sourceFilePath: String?
    private(set) var sourceURL: String?
    let attachmentRelativePath: String?
    let originalFilename: String?
    let contentType: String?
    let byteCount: Int64?
    // Optional in versions 1–3. Older records remain manual captures.
    let captureOriginRaw: String?
    let fromWatchedExportFolder: Bool?
    let automaticActionID: UUID?
    let sourceApplicationName: String?
    let sourceApplicationBundleIdentifier: String?
    /// Missing before schema 8: legacy captures have no parent task.
    let parentTaskID: UUID?
    /// Added in schema 12. Older captures keep their original representation.
    let voiceMetadata: VoiceCaptionMetadata?
    var aiWork: AIWorkMetadata?
    mutating func setEnrichedAIWork(_ metadata: AIWorkMetadata) {
        aiWork = metadata
        if let link = metadata.figmaLinkCardURL {
            originalURL = link
            originalText = link
            sourceURL = link
        }
    }
    let aiApproval: AIWorkApproval?
    let title: String
    /// Older records use the title supplied by capture or preview generation.
    let hasCustomTitle: Bool?
    let previewDescription: String
    let thumbnailRelativePath: String?
    let previewState: String
    let previewError: String?
    // Missing before schema 6. Eligible legacy captures are indexed locally on
    // their next launch without changing their originals or receipt dates.
    let indexedText: String?
    let contentIndexState: String?
    let contentIndexError: String?
    let contentIndexVersion: Int?
    let contentIndexCanRetry: Bool?
    let comment: String
    /// Additive in schema 11. The aggregate `comment` remains compatible with old consumers.
    let commentEntries: [CaptureCommentEntry]?
    // Missing in schema 1–4: only legacy kind=task records were tasks.
    let convertedToTask: Bool?
    // Older payloads omit task state; ordinary captures remain ordinary captures.
    let isCompleted: Bool?
    // Optional for existing version 3 records; the capture stays searchable.
    let isMinimized: Bool?
    // Missing before schema 7: existing archives stay active and unfiled.
    let isPinned: Bool?
    let projectName: String?
    /// Missing before schema 9. Existing tasks retain their original reminder and carryover behavior.
    let taskPlanning: TaskPlanning?
    /// Additive in schema 10; old records have no recorded destinations.
    let pasteHistory: [CapturePasteEvent]?
    let deletedAt: Date?
    let reminderAt: Date?
    let reminderTimeZoneID: String?
    let reminderRevision: Int
    let reminderAcknowledgment: CaptureReminderAcknowledgment?
    let notificationState: String
    let createdAt: Date
    let updatedAt: Date

    init(_ capture: Capture) {
        schemaVersion = capture.aiWork != nil ? 13 : (capture.voiceMetadata == nil ? 11 : 12)
        aiWork = capture.aiWork
        aiApproval = capture.aiApproval
        id = capture.id
        capturedAt = capture.capturedAt
        captureDay = capture.captureDay
        captureTimeZoneID = capture.captureTimeZoneID
        captureUTCOffsetSeconds = capture.captureUTCOffsetSeconds
        kindRaw = capture.kindRaw
        originalURL = capture.originalURL
        originalText = capture.originalText
        sourceFilePath = capture.sourceFilePath
        sourceURL = capture.sourceURL
        attachmentRelativePath = capture.attachmentRelativePath
        originalFilename = capture.originalFilename
        contentType = capture.contentType
        byteCount = capture.byteCount
        fromWatchedExportFolder = capture.captureOrigin == .watchedExport ? true : nil
        captureOriginRaw = fromWatchedExportFolder == true ? CaptureOrigin.manual.rawValue : capture.captureOriginRaw
        automaticActionID = capture.automaticActionID
        sourceApplicationName = capture.sourceApplicationName
        sourceApplicationBundleIdentifier = capture.sourceApplicationBundleIdentifier
        parentTaskID = capture.parentTaskID
        voiceMetadata = capture.voiceMetadata
        title = capture.title
        hasCustomTitle = capture.hasCustomTitle ? true : nil
        previewDescription = capture.previewDescription
        thumbnailRelativePath = capture.thumbnailRelativePath
        previewState = capture.previewState
        previewError = capture.previewError
        indexedText = capture.indexedText
        contentIndexState = capture.contentIndexState
        contentIndexError = capture.contentIndexError
        contentIndexVersion = capture.contentIndexVersion
        contentIndexCanRetry = capture.contentIndexCanRetry
        comment = capture.comment
        commentEntries = capture.commentThread
        convertedToTask = capture.convertedToTask
        isCompleted = capture.isCompleted
        isMinimized = capture.isMinimized
        isPinned = capture.isPinned
        projectName = capture.projectName
        taskPlanning = capture.taskPlanning
        pasteHistory = capture.pasteHistory
        deletedAt = capture.deletedAt
        reminderAt = capture.reminderAt
        reminderTimeZoneID = capture.reminderTimeZoneID
        reminderRevision = capture.reminderRevision
        reminderAcknowledgment = capture.reminderAcknowledgment
        notificationState = capture.notificationState
        createdAt = capture.createdAt
        updatedAt = capture.updatedAt
    }
}

enum CaptureCalendar {
    static func dayString(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", locale: Locale(identifier: "en_US_POSIX"),
                      parts.year!, parts.month!, parts.day!)
    }
}

enum CaptureClassifier {
    static let locallySearchableDocumentExtensions: Set<String> = [
        "txt", "md", "markdown", "csv", "tsv", "json", "log", "xml", "yaml", "yml", "rtf", "docx",
        "swift", "m", "mm", "h", "c", "cc", "cpp", "js", "jsx", "ts", "tsx", "py", "rb", "go", "rs",
        "java", "kt", "css", "scss", "sh", "zsh", "sql"
    ]

    static func textKind(_ text: String) -> CaptureKind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: { $0.isWhitespace }),
              let parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty,
              let url = parts.url, url.scheme != nil else { return .text }
        return .link
    }

    static func fileKind(filename: String, contentType: UTType? = nil) -> CaptureKind {
        let ext = (filename as NSString).pathExtension.lowercased()
        // Specialist formats precede broad conformance (Illustrator may conform to PDF).
        if ext == "ai" { return .ai }
        if ext == "pdf" || contentType?.conforms(to: .pdf) == true { return .pdf }
        if contentType?.conforms(to: .image) == true ||
            ["png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "avif", "tiff", "tif", "bmp"].contains(ext) { return .image }
        if contentType?.conforms(to: .movie) == true ||
            ["mov", "mp4", "webm", "m4v", "avi", "mkv"].contains(ext) { return .video }
        if locallySearchableDocumentExtensions.contains(ext)
            || ["doc", "docx", "ppt", "pptx", "xls", "xlsx", "pages", "numbers", "key"].contains(ext) {
            return .document
        }
        return .file
    }

    static func storageFilename(_ original: String) -> String {
        // Metadata retains the verbatim name. The on-disk leaf has no path semantics.
        let forbidden = CharacterSet(charactersIn: "/\\:\0").union(.controlCharacters)
        var name = original.unicodeScalars.map { forbidden.contains($0) ? "_" : String($0) }.joined()
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { return "Untitled" }
        // A conservative UTF-8 budget also leaves room for a filesystem suffix.
        while name.utf8.count > 200 { name.removeLast() }
        return name
    }
}

struct SearchGroup: Identifiable {
    let day: String
    let entries: [SearchEntry]
    var id: String { day }
}

struct SearchEntry: Identifiable {
    let isVisualMatch: Bool
    let capture: Capture
    let isMatch: Bool
    var id: UUID { capture.id }

    private enum Excerpt {
        case supplied(String?)
        case indexed(IndexedSearchExcerpt)
    }
    private let excerpt: Excerpt

    var indexedTextMatch: String? {
        switch excerpt {
        case .supplied(let text): return text
        case .indexed(let excerpt): return excerpt.text
        }
    }

    init(capture: Capture, isMatch: Bool, indexedTextMatch: String?, isVisualMatch: Bool = false) {
        self.isVisualMatch = isVisualMatch
        self.capture = capture
        self.isMatch = isMatch
        self.excerpt = .supplied(indexedTextMatch)
    }

    init(capture: Capture, isMatch: Bool, words: [String]) {
        self.isVisualMatch = false
        self.capture = capture
        self.isMatch = isMatch
        if isMatch, !words.isEmpty, !capture.indexedText.isEmpty {
            excerpt = .indexed(IndexedSearchExcerpt(index: capture.searchableIndexedText, words: words))
        } else {
            excerpt = .supplied(nil)
        }
    }
}

/// The board needs every matching ID, but only visible cards need highlighted text.
/// Copies of the same result share the excerpt and retain the OCR revision that matched.
private final class IndexedSearchExcerpt {
    private let index: SearchTextIndex
    private let words: [String]
    private(set) lazy var text = CaptureSearch.indexedTextSnippet(index, words: words)

    init(index: SearchTextIndex, words: [String]) {
        self.index = index
        self.words = words
    }
}

/// Limits a search to immutable receipt dates. A week is represented by its
/// exact local calendar-day keys so month, year and daylight-saving boundaries
/// cannot turn it into a rolling duration.
enum CaptureSearchScope: Hashable {
    case all
    case day(String)
    case week(Set<String>)
    /// Inclusive ISO calendar-day bounds, not elapsed 24-hour intervals.
    case range(startDay: String, endDay: String)

    func includes(captureDay: String) -> Bool {
        switch self {
        case .all:
            return true
        case .day(let day):
            return captureDay == day
        case .week(let days):
            return days.contains(captureDay)
        case .range(let start, let end):
            return captureDay >= min(start, end) && captureDay <= max(start, end)
        }
    }
}

enum CaptureSearch {
    static func ordered(_ captures: [Capture]) -> [Capture] {
        captures.sorted {
            $0.capturedAt == $1.capturedAt ? $0.id.uuidString < $1.id.uuidString : $0.capturedAt < $1.capturedAt
        }
    }

    static func normalized(_ text: String) -> String {
        // ASCII has no diacritics or context-dependent case folding. Swift's
        // native ASCII lowercasing avoids Foundation's Unicode setup for the
        // short metadata strings inspected for every capture on each query.
        if text.utf8.allSatisfy({ $0 < 0x80 }) { return text.lowercased() }
        return text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Search bodies are already folded by the existing model accessors.
    /// Printable ASCII has no canonical-equivalence or grapheme ambiguity, so
    /// literal Foundation matching avoids repeating Unicode comparison work.
    /// Every other input keeps the original contains behavior. No text is cached.
    static func containsNormalizedBodyText(_ text: String, word: String) -> Bool {
        guard !text.isEmpty, !word.isEmpty,
              word.utf8.allSatisfy({ $0 >= 0x20 && $0 <= 0x7e }),
              text.utf8.allSatisfy({ $0 >= 0x20 && $0 <= 0x7e }) else {
            return text.contains(word)
        }
        return text.range(of: word, options: .literal) != nil
    }

    static func groups(captures: [Capture], query: String, filter: CaptureFilter,
                       scope: CaptureSearchScope = .all,
                       includeContext: Bool = true, includeEmptyQuery: Bool = false,
                       additionalText: [UUID: String] = [:],
                       effectiveProjectNames: [UUID: String] = [:], terms: [String]? = nil) -> [SearchGroup] {
        let words = terms ?? normalized(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        // Most callers use an empty query to mean "no search". The global
        // Search board opts in so its empty state can browse recent captures
        // through the exact same filtering, grouping and cache path.
        guard includeEmptyQuery || !words.isEmpty else { return [] }
        let days = Dictionary(grouping: captures.filter { $0.deletedAt == nil && scope.includes(captureDay: $0.captureDay) },
                              by: \.captureDay)
        return days.keys.sorted(by: >).compactMap { day in
            let items = ordered(days[day]!)
            let hits = Set(items.indices.filter { index in
                let item = items[index]
                guard filter.includes(item) else { return false }
                if words.isEmpty { return true }
                let metadata = normalized([item.title, item.previewDescription, item.originalURL ?? "",
                                           item.originalFilename ?? "", item.comment,
                                           item.kind.rawValue, item.isTask ? "task" : "", item.captureDay,
                                           item.sourceApplicationName ?? "",
                                           item.sourceApplicationBundleIdentifier ?? "",
                                           item.captureOrigin.displayName, effectiveProjectNames[item.id] ?? item.projectName ?? "",
                                           item.captureOrigin == .automaticClipboard ? "copied clipboard" : "",
                                           item.captureOrigin == .automaticScreenshot ? "screenshot screen capture" : "",
                                           additionalText[item.id] ?? "",
                                           item.taskPlanning?.checklist.map(\.text).joined(separator: " ") ?? ""].joined(separator: " "))
                return words.allSatisfy { metadata.contains($0) || item.bodyContains($0) }
            })
            guard !hits.isEmpty else { return nil }
            var included = hits
            if includeContext {
                for index in hits {
                    if index > 0 { included.insert(index - 1) }
                    if index + 1 < items.count { included.insert(index + 1) }
                }
            }
            return SearchGroup(day: day, entries: included.sorted().map {
                SearchEntry(capture: items[$0], isMatch: hits.contains($0), words: words)
            })
        }
    }

    /// Prefer the recognized line containing the most query terms. This avoids
    /// manufacturing a summary and gives the user direct evidence for a hit.
    fileprivate static func indexedTextSnippet(_ index: SearchTextIndex, words: [String]) -> String? {
        guard let best = index.bestLine(matching: words) else { return nil }
        let compact = best.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard compact.count > 180 else { return compact }
        // A long PDF paragraph or TXT line can match far beyond its opening.
        // Keep the actual hit visible instead of always showing the first words.
        let match = words.compactMap {
            compact.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive],
                          locale: Locale(identifier: "en_US_POSIX"))
        }.min { $0.lowerBound < $1.lowerBound }
        let offset = match.map { compact.distance(from: compact.startIndex, to: $0.lowerBound) } ?? 0
        let startOffset = max(0, min(offset - 45, compact.count - 178))
        let start = compact.index(compact.startIndex, offsetBy: startOffset)
        let end = compact.index(start, offsetBy: 178)
        return (start > compact.startIndex ? "…" : "") + String(compact[start..<end])
            + (end < compact.endIndex ? "…" : "")
    }
}
