import Foundation
import UserNotifications

/// Holds notification taps from launch until `BaseUserNotificationsManager` (created after Core Data
/// loads) takes over; iOS drops a launching tap if no delegate is set by the end of `didFinishLaunching`.
final class EarlyNotificationResponses: NSObject, UNUserNotificationCenterDelegate {
    static let shared = EarlyNotificationResponses()

    private let lock = NSLock()
    private var pending: [UNNotificationResponse] = []

    func takePending() -> [UNNotificationResponse] {
        lock.lock()
        defer { lock.unlock() }
        let responses = pending
        pending = []
        return responses
    }

    func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        lock.lock()
        pending.append(response)
        lock.unlock()
        completionHandler()
    }

    func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .badge, .sound, .list])
    }
}
