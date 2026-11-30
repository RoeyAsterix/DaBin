import AppKit
import Combine

/// Session-owned external events and startup maintenance. Construction is inert;
/// composition starts this owner only after all callbacks and services exist.
@MainActor
final class ApplicationSessionEvents {
    private let applicationEvents: NotificationCenter
    private let workspaceEvents: NotificationCenter
    private let refreshCalendar: () -> Void
    private let maintainArchive: () async -> Void
    private var subscriptions = Set<AnyCancellable>()
    private var maintenance: Task<Void, Never>?
    private(set) var isStarted = false
    private(set) var isStopped = false

    init(applicationEvents: NotificationCenter, workspaceEvents: NotificationCenter,
         refreshCalendar: @escaping () -> Void, maintainArchive: @escaping () async -> Void) {
        self.applicationEvents = applicationEvents
        self.workspaceEvents = workspaceEvents
        self.refreshCalendar = refreshCalendar
        self.maintainArchive = maintainArchive
    }

    func start() {
        guard !isStarted, !isStopped else { return }
        isStarted = true
        for name in [Notification.Name.NSCalendarDayChanged, NSApplication.didBecomeActiveNotification,
                     Notification.Name.NSSystemTimeZoneDidChange] {
            applicationEvents.publisher(for: name).receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refreshIfRunning() }.store(in: &subscriptions)
        }
        workspaceEvents.publisher(for: NSWorkspace.didWakeNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshIfRunning() }.store(in: &subscriptions)
        refreshIfRunning()
        maintenance = Task { @MainActor [weak self] in
            guard let self, self.isStarted, !self.isStopped, !Task.isCancelled else { return }
            await self.maintainArchive()
            self.maintenance = nil
        }
    }

    private func refreshIfRunning() {
        guard isStarted, !isStopped else { return }
        refreshCalendar()
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        isStarted = false
        subscriptions.removeAll()
        maintenance?.cancel()
        maintenance = nil
    }
}
