// The notifications of a spec or a host test, and a spec's steps for them (cli/Spec.roc,
// docs/specs.adoc, "Steps").

import Foundation
import HostCore
import RocHost
import class RocHost.Host

/// Holds notifications as macOS does, and shows them to nobody.
@MainActor
final class OwnNotifications: NotificationCentre {
    var decided = NotificationPermission.notAsked
    /// How many wait at most. As macOS, it drops others without a word.
    var room = Int.max
    var timeZone: () -> TimeZone = { Settings.current.timeZone }
    private var clock: @MainActor () -> Double = NotificationMoment.wallClock
    private var asked: Answer<NotificationPermission>?
    private var held: [(one: AppNotification, instant: Int)] = []
    private var seen: [AppNotification] = []
    private var marks: [String: String] = [:]
    private var offered: [String: [NotificationButton]] = [:]

    let isAvailable = true
    var now: Double { clock() }
    func listen(_ clock: @escaping @MainActor () -> Double) { self.clock = clock }
    func permission(_ answer: @escaping Answer<NotificationPermission>) { answer(decided) }

    func ask(_ answer: @escaping Answer<NotificationPermission>) {
        if decided == .notAsked { asked = answer } else { answer(decided) }
    }

    /// The person answers the dialog. False when none is open.
    func answer(_ permission: NotificationPermission) -> Bool {
        guard let asked else { return false }
        decided = permission
        self.asked = nil
        asked(permission)
        return true
    }

    /// Show those whose moment has come.
    private func look() {
        let now = now
        for one in held where Double(one.instant) <= now { show(one.one) }
        held.removeAll { Double($0.instant) <= now }
    }

    private func show(_ one: AppNotification) {
        seen.removeAll { $0.tag == one.tag }
        var shown = one
        shown.when = nil
        seen.append(shown)
    }

    var waits: [AppNotification] {
        look()
        return held.map(\.one)
    }

    var shows: [AppNotification] {
        look()
        return seen
    }

    func held(_ answer: @escaping Answer<HeldNotifications>) { answer(HeldNotifications(waiting: waits, shown: shows, marks: Set(marks.values))) }

    func put(_ notification: AppNotification, at moment: NotificationMoment?) {
        look()
        held.removeAll { $0.one.tag == notification.tag }
        guard let moment else { return show(notification) }
        held.append((notification, moment.next(in: timeZone()).instant))
        if held.count > room { held.removeFirst() }
    }

    func add(_ notification: AppNotification, mark: String, at moment: NotificationMoment?, _ answer: @escaping Answer<Bool>) {
        if decided == .allowed {
            put(notification, at: moment)
            marks[notification.tag] = mark
        }
        answer(decided == .allowed)
    }

    func offer(_ groups: [String: [NotificationButton]], _ done: @escaping @MainActor @Sendable () -> Void) {
        offered = groups
        done()
    }

    /// The buttons that the person sees with it: those of a group that macOS has.
    func buttons(of one: AppNotification) -> [NotificationButton] { offered[NotificationButtons.name(one.buttons)] ?? [] }

    /// macOS takes away one that the person clicks. Apple doesn't say so of a button.
    func clicked(_ tag: String) { seen.removeAll { $0.tag == tag } }

    func remove(_ tags: Set<String>, areShown: Bool) {
        look()
        if areShown { seen.removeAll { tags.contains($0.tag) } } else { held.removeAll { tags.contains($0.one.tag) } }
    }
}

extension NotificationService {
    func specStep(_ line: SpecSteps.Line, host: Host) -> Host.Performed? {
        let verbs = ["notifications", "answer-notifications", "posted-notification", "click-notification", "observe-notifications"]
        guard verbs.contains(line.verb) else { return nil }
        guard let own = Notifications.current.centre as? OwnNotifications else { return .failed("the spec has no notifications", nil) }
        let f = line.fields
        switch line.verb {
        case "notifications", "answer-notifications":
            let words: [String: NotificationPermission] = ["allowed": .allowed, "denied": .denied, "later": .notAsked]
            guard f.count == 1, let permission = words[f[0]] else { return .failed("\(line.verb) needs an answer", nil) }
            if line.verb == "notifications" {
                own.decided = permission
                if line.k > 0 { host.personLeavesApp() }
                break
            }
            guard own.answer(permission) else { return .failed("the app has not asked for notifications, so no dialog is open", nil) }
        case "posted-notification":
            let numbers = f.dropFirst(3).compactMap { Int($0) }
            guard f.count == 3 || numbers.count == 4 else { return .failed("posted-notification needs a tag, a title and a body", nil) }
            let when = numbers.count == 4 ? NotificationMoment(year: numbers[0], month: numbers[1], day: numbers[2], second: numbers[3]) : nil
            own.put(AppNotification(tag: f[0], title: f[1], body: f[2], when: when), at: when)
        case "click-notification":
            guard (1...2).contains(f.count) else { return .failed("click-notification needs a tag, and the id of a button if it presses one", nil) }
            let button = f.count == 2 ? f[1] : nil
            // One in the setup starts the app.
            if line.k > 0 {
                guard let one = own.shows.first(where: { $0.tag == f[0] }) else {
                    return .failed("no notification \(SpecSteps.quote(f[0])) is shown", nil)
                }
                let ids = own.buttons(of: one).map { $0.id }
                if let button, !ids.contains(button) {
                    let others = ids.isEmpty ? "it has none" : "it has \(ids.map { SpecSteps.quote($0) }.joined(separator: ", "))"
                    return .failed("the notification \(SpecSteps.quote(f[0])) has no button \(SpecSteps.quote(button)), \(others)", nil)
                }
            }
            if button == nil { own.clicked(f[0]) }
            Notifications.current.clicked(f[0], button: button)
        default:
            host.emit("@\(line.k) obs")
            for one in own.shows { host.emit("|shown \(Self.fields(one))") }
            for one in own.waits { host.emit("|waiting \(Self.fields(one))") }
        }
        return .next
    }

    private static func fields(_ one: AppNotification) -> String {
        var fields = [one.tag, one.title, one.body].map { SpecSteps.escape($0) }
        if let when = one.when { fields += [when.year, when.month, when.day, when.second].map(String.init) }
        return fields.joined(separator: "\t")
    }
}
