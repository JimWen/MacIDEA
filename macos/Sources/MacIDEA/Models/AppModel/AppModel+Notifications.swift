import Foundation

private enum WorkbenchNotificationTiming {
    static let maximumVisibleCount = 3

    static func displayDuration(
        for notification: WorkbenchNotification,
        scale: NotificationDurationScale = .standard
    ) -> Duration {
        let baseSeconds: Double
        switch notification.severity {
        case .error: baseSeconds = 12
        case .warning: baseSeconds = 8
        case .information, .success: baseSeconds = 4
        }
        let scaledMillis = max(1000, Int((baseSeconds * scale.multiplier * 1000).rounded()))
        return .milliseconds(scaledMillis)
    }
}

extension AppModel {
    func showNotification(
        _ message: String,
        severity: WorkbenchNotificationSeverity = .information,
        title: String? = nil,
        action: WorkbenchNotificationAction? = nil
    ) {
        let notification = WorkbenchNotification(
            message: message, title: title, severity: severity, action: action
        )
        notifications.insert(notification, at: 0)
        if notifications.count > 100 {
            notifications.removeLast(notifications.count - 100)
        }

        // Always record notifications in the history center, but suppress floating
        // balloon popups when disabled (Do Not Disturb) or below the configured severity.
        guard settings.notificationsShowPopups,
              settings.notificationsMinimumPopupSeverity.allowsPopup(for: severity) else {
            return
        }

        let duration = WorkbenchNotificationTiming.displayDuration(
            for: notification,
            scale: settings.notificationsDurationScale
        )
        activeNotifications.append(notification)
        if activeNotifications.count > WorkbenchNotificationTiming.maximumVisibleCount {
            let removed = activeNotifications.removeFirst()
            cancelNotificationDismissal(for: removed.id)
        }
        if areNotificationsHovered {
            notificationRemainingDurations[notification.id] = duration
        } else {
            scheduleNotificationDismissal(
                for: notification,
                after: duration
            )
        }
    }

    func performNotificationAction(_ action: WorkbenchNotificationAction) {
        switch action {
        case .installLanguageServer(let providerID):
            Task { await installLanguageServer(providerID: providerID) }
        case .enablePrecisionLSP:
            setSessionLanguageIntelligenceMode(.lsp)
        case .identifyRunConfiguration:
            Task { await generateRunConfigurations() }
        case .configureGoRuntime:
            showSettings(category: .go)
        case .configureRustRuntime:
            showSettings(category: .rust)
        case .configurePythonRuntime:
            showSettings(category: .python)
        }
    }

    func setNotificationStackHovered(_ isHovered: Bool) {
        guard areNotificationsHovered != isHovered else { return }
        areNotificationsHovered = isHovered

        if isHovered {
            let now = ContinuousClock().now
            for notification in activeNotifications {
                if let deadline = notificationDismissalDeadlines.removeValue(forKey: notification.id) {
                    notificationRemainingDurations[notification.id] = now < deadline
                        ? now.duration(to: deadline)
                        : .zero
                }
                notificationDismissalTasks.removeValue(forKey: notification.id)?.cancel()
            }
        } else {
            for notification in activeNotifications {
                let remaining = notificationRemainingDurations.removeValue(forKey: notification.id)
                    ?? WorkbenchNotificationTiming.displayDuration(
                        for: notification,
                        scale: settings.notificationsDurationScale
                    )
                scheduleNotificationDismissal(for: notification, after: remaining)
            }
        }
    }

    func dismissNotification(_ id: UUID) {
        guard activeNotifications.contains(where: { $0.id == id }) else { return }
        activeNotifications.removeAll { $0.id == id }
        cancelNotificationDismissal(for: id)
    }

    func markAllNotificationsRead() {
        for index in notifications.indices {
            notifications[index].isRead = true
        }
    }

    func clearNotifications() {
        notifications.removeAll()
        activeNotifications.removeAll()
        for task in notificationDismissalTasks.values {
            task.cancel()
        }
        notificationDismissalTasks.removeAll()
        notificationDismissalDeadlines.removeAll()
        notificationRemainingDurations.removeAll()
        areNotificationsHovered = false
    }

    private func scheduleNotificationDismissal(
        for notification: WorkbenchNotification,
        after duration: Duration
    ) {
        notificationDismissalTasks[notification.id]?.cancel()
        let deadline = ContinuousClock().now.advanced(by: duration)
        notificationDismissalDeadlines[notification.id] = deadline
        notificationDismissalTasks[notification.id] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: duration)
            } catch {
                return
            }
            guard let self,
                  !self.areNotificationsHovered,
                  self.notificationDismissalDeadlines[notification.id] == deadline else { return }
            self.dismissNotification(notification.id)
        }
    }

    private func cancelNotificationDismissal(for id: UUID) {
        notificationDismissalTasks.removeValue(forKey: id)?.cancel()
        notificationDismissalDeadlines.removeValue(forKey: id)
        notificationRemainingDurations.removeValue(forKey: id)
    }
}
