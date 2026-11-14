import Foundation

/// Receipt labels depend on user formatting preferences even though their
/// saved civil date and UTC offset never change. Compare snapshots as well as
/// observing preference notifications, including calendar/time-zone changes.
struct CaptureReceiptFormattingContext: Equatable {
    let locale: Locale
    let calendar: Calendar
    let timeZone: TimeZone

    static var current: Self {
        Self(locale: .current, calendar: .current, timeZone: NSTimeZone.default)
    }
}

/// Reuse immutable labels, never mutable DateFormatter instances or captures.
/// Shared state is locked; miss construction runs outside it. A generation
/// check prevents an overlapping preference change from publishing stale work.
/// Bounded keys/labels and aggregate UTF-8 payload complement the entry bound;
/// oversized imported values are formatted normally without being retained.
final class CaptureReceiptLabelCache: @unchecked Sendable {
    enum Key: Hashable {
        case day(String, Bool)
        case clock(Date, Int)

        var retainedKeyBytes: Int? {
            switch self {
            case .day(let value, _):
                let count = value.utf8.prefix(65).count
                return count <= 64 ? count : nil
            case .clock(let date, _):
                return date.timeIntervalSinceReferenceDate.isFinite ? 0 : nil
            }
        }
    }

    struct Snapshot {
        let entryCount: Int
        /// Strings only; dictionary/array overhead is separately entry-bounded.
        let retainedPayloadBytes: Int
    }

    private struct Entry {
        let value: String
        let payloadBytes: Int
    }

    static let shared = CaptureReceiptLabelCache()
    private let lock = NSLock()
    private let maximumEntries: Int
    private let maximumPayloadBytes: Int
    private let notifications: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private var context: CaptureReceiptFormattingContext?
    private var values: [Key: Entry] = [:]
    private var insertionOrder: [Key] = []
    private var payloadBytes = 0
    private var generation: UInt64 = 0

    init(maximumEntries: Int = 128, maximumPayloadBytes: Int = 32_768,
         notifications: NotificationCenter = .default) {
        self.maximumEntries = max(0, maximumEntries)
        self.maximumPayloadBytes = max(0, maximumPayloadBytes)
        self.notifications = notifications
        for name in [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange] {
            observers.append(notifications.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.invalidate()
            })
        }
    }

    deinit { observers.forEach(notifications.removeObserver) }

    func label(for key: Key, context proposedContext: CaptureReceiptFormattingContext = .current,
               make: () -> String) -> String {
        guard let keyBytes = key.retainedKeyBytes else { return make() }
        lock.lock()
        if context != proposedContext { clear(); context = proposedContext }
        if let entry = values[key] { lock.unlock(); return entry.value }
        let beganInGeneration = generation
        lock.unlock()
        // Formatting may synchronously trigger a preference notification.
        // Never hold our lock while calling Foundation or a miss builder.
        let label = make()
        let valueBytes = label.utf8.prefix(257).count
        let cost = keyBytes + valueBytes
        guard maximumEntries > 0, valueBytes <= 256, cost <= maximumPayloadBytes else { return label }
        lock.lock(); defer { lock.unlock() }
        guard generation == beganInGeneration, context == proposedContext else { return label }
        if let entry = values[key] { return entry.value }
        while !insertionOrder.isEmpty && (values.count >= maximumEntries || payloadBytes + cost > maximumPayloadBytes) {
            let oldest = insertionOrder.removeFirst()
            if let removed = values.removeValue(forKey: oldest) { payloadBytes -= removed.payloadBytes }
        }
        values[key] = Entry(value: label, payloadBytes: cost)
        insertionOrder.append(key); payloadBytes += cost
        return label
    }

    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        clear(); context = nil
    }

    var snapshot: Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(entryCount: values.count, retainedPayloadBytes: payloadBytes)
    }

    private func clear() {
        generation &+= 1
        values.removeAll(keepingCapacity: true)
        insertionOrder.removeAll(keepingCapacity: true)
        payloadBytes = 0
    }
}
