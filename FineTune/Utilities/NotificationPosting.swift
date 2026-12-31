// FineTune/Utilities/NotificationPosting.swift
import UserNotifications

extension UNUserNotificationCenter {
    /// Shows a notification. macOS asks for permission the first time there is something to tell, not at the first
    /// launch, where the question about system audio is the one that matters. Without permission nothing is shown.
    nonisolated func post(_ request: UNNotificationRequest, completion: (@Sendable (Error?) -> Void)? = nil) {
        requestAuthorization(options: [.alert]) { granted, error in
            guard granted else { completion?(error); return }
            UNUserNotificationCenter.current().add(request, withCompletionHandler: completion)
        }
    }
}
