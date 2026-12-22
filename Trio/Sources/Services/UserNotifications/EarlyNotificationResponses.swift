import Foundation
import UserNotifications

/// Notification delegate from launch until `BaseUserNotificationsManager` exists.
///
/// The manager is created only after Core Data loads, but iOS hands over the tap that launched
/// the app right after `didFinishLaunching`. Without a delegate by then, that tap is dropped.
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
