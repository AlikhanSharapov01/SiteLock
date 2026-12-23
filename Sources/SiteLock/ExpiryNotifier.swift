import Foundation
import SiteLockCore
import UserNotifications

/// Keeps one local notification scheduled per `ExpiryNotice`, so the user hears a minute ahead
/// that a site is about to be blocked again and the browsers will restart.
final class ExpiryNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// What is scheduled now; nil until the first sync, which also clears requests left by an earlier run.
    @MainActor private var scheduled: [ExpiryNotice]?

    /// Makes the pending notifications match `notices`. Asks for permission the first time there
    /// is something to announce.
    @MainActor
    func sync(_ notices: [ExpiryNotice]) async {
        // Outside an app bundle (`swift run`) there is no notification center to talk to.
        guard Bundle.main.bundleIdentifier != nil else { return }
        // A notice whose time has come leaves the list by itself. That is not a change: clearing the
        // requests at that moment could remove it just before it is shown.
        scheduled = scheduled?.filter { $0.fireAt > Date() }
        guard notices != scheduled else { return }
        scheduled = notices
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.removeAllPendingNotificationRequests()
        guard !notices.isEmpty, (try? await center.requestAuthorization(options: [.alert])) == true else { return }
        // The list as it is by now: it may have changed while the user was asked.
        schedule(scheduled ?? [], on: center)
    }

    /// Synchronous, with the completion-handler form of `add`, so that no other sync can run between two requests.
    @MainActor
    private func schedule(_ notices: [ExpiryNotice], on center: UNUserNotificationCenter) {
        // A notice whose time passed while the user was asked would come too late to be true.
        for notice in notices where notice.fireAt > Date() {
            let content = UNMutableNotificationContent()
            content.title = notice.title
            content.body = notice.body
            let trigger = UNTimeIntervalNotificationTrigger(
                timeInterval: max(1, notice.fireAt.timeIntervalSinceNow), repeats: false)
            center.add(UNNotificationRequest(identifier: notice.domain, content: content, trigger: trigger),
                       withCompletionHandler: nil)
        }
    }

    /// Shows the banner even while SiteLock's window is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}
