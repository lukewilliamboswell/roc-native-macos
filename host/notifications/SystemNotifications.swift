import Foundation
import HostCore
import RocHost
import UserNotifications

/// macOS' own centre. Only a run that a person uses gets it (`Settings.notifications`).
@MainActor
final class SystemNotifications: NotificationCentre {
    private let listener = NotificationListener()
    private var centre: UNUserNotificationCenter { .current() }
    private nonisolated static let when = "when", markKey = "mark"

    let isAvailable = Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app")
    var now: Double { NotificationMoment.wallClock() }

    func listen(_ clock: @escaping @MainActor () -> Double) { centre.delegate = listener }

    func permission(_ answer: @escaping Answer<NotificationPermission>) {
        centre.getNotificationSettings {
            let permission = Self.permission($0.authorizationStatus)
            MainActorHop.post { answer(permission) }
        }
    }

    private nonisolated static func permission(_ status: UNAuthorizationStatus) -> NotificationPermission {
        switch status {
        case .notDetermined: .notAsked
        case .denied: .denied
        default: .allowed
        }
    }

    /// The answer of the dialog doesn't tell a No from a dialog that was closed, so read
    /// the setting then.
    func ask(_ answer: @escaping Answer<NotificationPermission>) {
        centre.requestAuthorization(options: [.alert, .sound]) { _, _ in
            MainActorHop.post { self.permission(answer) }
        }
    }

    func held(_ answer: @escaping Answer<HeldNotifications>) {
        centre.getPendingNotificationRequests { found in
            let waiting = found.map(Self.read), marks = found.compactMap(Self.mark)
            UNUserNotificationCenter.current().getDeliveredNotifications { found in
                let held = HeldNotifications(waiting: waiting, shown: found.map { Self.read($0.request) },
                                             marks: Set(marks + found.compactMap { Self.mark($0.request) }))
                MainActorHop.post { answer(held) }
            }
        }
    }

    private nonisolated static func mark(_ request: UNNotificationRequest) -> String? { request.content.userInfo[markKey] as? String }

    /// The moment as the app gave it, which macOS gives back only as it was posted. One
    /// without it is from another version, and gets a moment that no app asks for.
    private nonisolated static func read(_ request: UNNotificationRequest) -> AppNotification {
        let content = request.content
        let numbers = (content.userInfo[when] as? String)?.split(separator: " ").compactMap { Int($0) } ?? []
        let moment = numbers.count == 4
            ? NotificationMoment(year: numbers[0], month: numbers[1], day: numbers[2], second: numbers[3])
            : NotificationMoment(local: 0)
        return AppNotification(tag: request.identifier, title: content.title, body: NotificationBody.read(content.body), when: moment,
                               buttons: NotificationButtons.read(content.categoryIdentifier) ?? [])
    }

    func add(_ notification: AppNotification, mark: String, at moment: NotificationMoment?, _ answer: @escaping Answer<Bool>) {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = NotificationBody.written(notification.body)
        if notification.sounds { content.sound = .default }
        if !notification.buttons.isEmpty { content.categoryIdentifier = NotificationButtons.name(notification.buttons) }
        content.userInfo = [Self.markKey: mark]
        if let when = notification.when {
            content.userInfo[Self.when] = "\(when.year) \(when.month) \(when.day) \(when.second)"
        }
        let trigger = moment.map { moment in
            let parts = DateComponents(year: moment.year, month: moment.month, day: moment.day,
                                       hour: moment.second / 3600, minute: moment.second / 60 % 60, second: moment.second % 60)
            return UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        }
        let request = UNNotificationRequest(identifier: notification.tag, content: content, trigger: trigger)
        centre.add(request) { error in
            let isTaken = error == nil
            MainActorHop.post { answer(isTaken) }
        }
    }

    /// The registration has no answer. The read behind it gives macOS time for it, though Apple
    /// doesn't promise the order.
    func offer(_ groups: [String: [NotificationButton]], _ done: @escaping @MainActor @Sendable () -> Void) {
        var categories = Set<UNNotificationCategory>()
        for (name, buttons) in groups {
            let actions = buttons.map { UNNotificationAction(identifier: NotificationButtons.name([$0]), title: $0.label) }
            categories.insert(UNNotificationCategory(identifier: name, actions: actions, intentIdentifiers: []))
        }
        centre.setNotificationCategories(categories)
        centre.getNotificationCategories { _ in MainActorHop.post(done) }
    }

    func remove(_ tags: Set<String>, areShown: Bool) {
        if areShown {
            centre.removeDeliveredNotifications(withIdentifiers: Array(tags))
        } else {
            centre.removePendingNotificationRequests(withIdentifiers: Array(tags))
        }
    }
}

/// macOS shows a percent sign of a body only when it is doubled, and takes away what it
/// reads as another printf escape. Apple says so of the body alone:
/// https://developer.apple.com/documentation/usernotifications/unmutablenotificationcontent/body
enum NotificationBody {
    static func written(_ body: String) -> String { body.replacingOccurrences(of: "%", with: "%%") }
    static func read(_ body: String) -> String { body.replacingOccurrences(of: "%%", with: "%") }
}

/// macOS calls this on a thread of its own choice.
final class NotificationListener: NSObject, UNUserNotificationCenterDelegate, Sendable {
    /// Without this macOS shows nothing while the app is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler present: @escaping (UNNotificationPresentationOptions) -> Void) {
        present([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let action = response.actionIdentifier, button = NotificationButtons.read(action)?.first?.id
        if button != nil || action == UNNotificationDefaultActionIdentifier {
            let tag = response.notification.request.identifier
            MainActorFIFO.shared.post { Notifications.current.clicked(tag, button: button) }
        }
        done()
    }
}
