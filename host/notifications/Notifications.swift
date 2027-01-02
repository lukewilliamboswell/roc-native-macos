import Foundation
import HostCore
import RocHost
import class RocHost.Host

@_cdecl("roc_grant_register_notifications")
nonisolated func rocGrantRegisterNotifications() -> UInt8 {
    Grants.register(.notifications, teardownOrder: 8, NotificationService.init)
}

enum NotificationPermission: UInt8, Sendable { case notAsked, allowed, denied }

/// One that the app posts. `when` is nil for now.
struct AppNotification: Equatable, Sendable {
    var tag: String, title: String, body = "", sounds = true
    var when: NotificationMoment?
    var buttons: [NotificationButton] = []

    /// Whether macOS can take it, and an app can tell its buttons apart.
    var isValid: Bool {
        var ids = Set<String>()
        return !tag.isEmpty && !title.isEmpty && buttons.allSatisfy { !$0.id.isEmpty && !$0.label.isEmpty && ids.insert($0.id).inserted }
    }

    /// When it comes, in seconds since 1970.
    func due(in zone: TimeZone) -> Double { when.map { Double($0.next(in: zone).instant) } ?? 0 }
}

enum NotificationChange: Equatable, Sendable { case put(AppNotification), remove(String) }

/// A change that macOS did not make.
struct MissingNotification: Equatable, Sendable {
    enum Reason: UInt8, Sendable { case inPast = 1, tooManyWaiting, unavailable, invalid, notRemoved }
    var tag: String, why: Reason
}

/// `marks` are those of the posts, which tell two with the same tag and text apart.
struct HeldNotifications: Sendable { var waiting: [AppNotification], shown: [AppNotification], marks: Set<String> = [] }

typealias Answer<Value> = @MainActor @Sendable (Value) -> Void

/// What holds the app's notifications: macOS, or in a spec and a host test an object
/// of their own. The two act alike for the service, which can't tell.
@MainActor
protocol NotificationCentre: AnyObject {
    /// False in a program without a bundle, which macOS has no notifications for.
    /// Nothing else is asked then.
    var isAvailable: Bool { get }
    /// Seconds since 1970.
    var now: Double { get }
    /// Begin to hear of clicks, for a page. One that starts the app comes soon after
    /// launch. `clock` gives the page's time in seconds since 1970.
    func listen(_ clock: @escaping @MainActor () -> Double)
    func permission(_ answer: @escaping Answer<NotificationPermission>)
    /// Ask the person. This can take as long as they like.
    func ask(_ answer: @escaping Answer<NotificationPermission>)
    func held(_ answer: @escaping Answer<HeldNotifications>)
    /// Post it, at a moment that has a next one. False when it was not taken. `mark` is
    /// of this post alone, and `held` gives it back.
    func add(_ notification: AppNotification, mark: String, at moment: NotificationMoment?, _ answer: @escaping Answer<Bool>)
    /// Have these groups of buttons and no others, each under its name, and answer when
    /// that is done. A notification shows its buttons only while their group is there.
    func offer(_ groups: [String: [NotificationButton]], _ done: @escaping @MainActor @Sendable () -> Void)
    /// Take back those that wait, or those that are shown. macOS does this later without
    /// a word, and can do before it what it is asked for behind it.
    func remove(_ tags: Set<String>, areShown: Bool)
}

/// The notifications of the process. They outlive a page, because a change that a
/// page asked for still happens after the page has gone.
@MainActor
final class Notifications {
    static let current = Notifications()
    /// As `most_waiting` in platform/Notifications.roc.
    static let mostWaiting = 64

    enum Outcome: Equatable {
        case done([MissingNotification]), notAllowed(NotificationPermission)
    }

    lazy var centre: any NotificationCentre =
        Settings.current.notifications == .system ? SystemNotifications() : OwnNotifications()
    /// Read for each use, because a person can travel while the app is open.
    var timeZone: () -> TimeZone = { Settings.current.timeZone }
    /// Seconds between two looks for what macOS is to list or to take back, 2 in all.
    static let pauses = [0.01, 0.03, 0.06, 0.1, 0.2, 0.3, 0.5, 0.8]
    var pause: (Double, @escaping @MainActor @Sendable () -> Void) -> Void = { MainActorHop.post(after: $0, $1) }
    /// Those that macOS took and has not listed yet. It can do so a moment later.
    private var unlisted: [String: String] = [:]
    /// The posts of this run so far, which with its start make a mark.
    private var made = 0
    private lazy var start = Int(NotificationMoment.wallClock() * 1000)
    /// Of those whose answer the page has not had. A claim ends with its page, so not held.
    private var quitClaims: [QuitClaim] = []
    private struct QuitClaim { weak var claim: InFlightClaim? }
    /// How long a quit waits, for all of them together: as for a call to the system.
    var quitLimit: (@escaping @MainActor @Sendable () -> Void) -> Void = { MainActorHop.post(after: 2, $0) }
    private var quit = Quit.none
    private enum Quit { case none, waits(UInt64), isLate }
    private var quits: UInt64 = 0
    private var queue: [@MainActor (@escaping @MainActor () -> Void) -> Void] = []
    private var isBusy = false
    private var asking: [Answer<NotificationPermission>] = []
    /// The groups of buttons that macOS has from this run.
    private var offered: [String: [NotificationButton]] = [:]
    private var hasBegun = false
    private var saidNoBundle = false

    init() {}

    /// Do this after all that was asked for earlier, so that a removal can't pass its
    /// post. The work calls what it is given at its end.
    func inOrder(_ work: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void) {
        queue.append(work)
        next()
    }

    /// Before the first change of this run, give macOS the buttons of what it still holds.
    /// Apple doesn't say that it keeps them when the app has ended.
    func begin() {
        guard !hasBegun else { return }
        hasBegun = true
        inOrder { done in self.offer(adding: [:], done) }
    }

    /// Have the buttons of these posts before macOS gets the posts.
    private func offer(for changes: [NotificationChange], _ done: @escaping @MainActor () -> Void) {
        var needed: [String: [NotificationButton]] = [:], isThere = true
        for case .put(let one) in changes where !one.buttons.isEmpty && one.isValid {
            let name = NotificationButtons.name(one.buttons)
            needed[name] = one.buttons
            isThere = isThere && offered[name] != nil
        }
        if isThere { done() } else { offer(adding: needed, done) }
    }

    /// macOS replaces all groups at once, so it gets all that the posts need with those that a
    /// notification still needs. The others go, so labels that change don't pile up.
    private func offer(adding needed: [String: [NotificationButton]], _ done: @escaping @MainActor () -> Void) {
        list { held, _ in
            var groups = needed
            for one in held.waiting + held.shown where !one.buttons.isEmpty { groups[NotificationButtons.name(one.buttons)] = one.buttons }
            self.offered = groups
            if groups.isEmpty { done() } else { self.centre.offer(groups) { done() } }
        }
    }

    private func next() {
        guard !isBusy, !queue.isEmpty else { return }
        isBusy = true
        let work = queue.removeFirst()
        work {
            self.isBusy = false
            self.next()
        }
    }

    /// End this claim, and those that follow, once a quit has waited for `quitLimit` since
    /// the first of them. A page can compare what macOS holds at its next start.
    func holdQuit(_ claim: InFlightClaim) {
        quitClaims.removeAll { $0.claim == nil }
        quitClaims.append(QuitClaim(claim: claim))
        var isAwaited = false
        claim.whenQuitWaits {
            isAwaited = true
            self.quitWaits()
        }
        // No quit waits, so the next one has its own time.
        if !isAwaited { quit = .none }
    }

    private func quitWaits() {
        switch quit {
        case .waits: return
        case .isLate: return endClaims()
        case .none: break
        }
        quits += 1
        quit = .waits(quits)
        quitLimit { [self, quits] in
            guard case .waits(quits) = quit else { return }
            quit = .isLate
            endClaims()
        }
    }

    private func endClaims() {
        for held in quitClaims { held.claim?.end() }
        quitClaims = []
    }

    /// Ask the person. One dialog answers all that ask while it is open. They can also
    /// decide in System Settings meanwhile, and macOS may not end its dialog then.
    func ask(_ answer: @escaping Answer<NotificationPermission>) {
        asking.append(answer)
        guard asking.count > 1 else { return centre.ask { self.decided($0) } }
        centre.permission { if $0 != .notAsked { self.decided($0) } }
    }

    private func decided(_ permission: NotificationPermission) {
        let waiting = asking
        asking = []
        for answer in waiting { answer(permission) }
    }

    /// Whether macOS has notifications for this program. Tell the author once if not.
    func isAvailable(_ say: (String) -> Void) -> Bool {
        if centre.isAvailable { return true }
        if !saidNoBundle { say("Notifications need an app bundle. Start the app with `roc run macos dev --bundle` or `roc run macos run`.") }
        saidNoBundle = true
        return false
    }

    /// Make the changes in order, and see what macOS holds afterwards.
    func change(_ changes: [NotificationChange], _ answer: @escaping @MainActor (Outcome) -> Void) {
        let removals = changes.filter { if case .remove = $0 { true } else { false } }
        guard removals.count < changes.count else { return make(removals[...], waiting: [:], answer) }
        let times = changes.contains { if case .put(let one) = $0 { one.when != nil } else { false } }
        centre.permission { permission in
            guard permission == .allowed else {
                return self.make(removals[...], waiting: [:]) { _ in answer(.notAllowed(permission)) }
            }
            self.offer(for: changes) {
                guard times else { return self.make(changes[...], waiting: [:], answer) }
                self.list { held, _ in
                    let zone = self.timeZone(), waiting = held.waiting.map { ($0.tag, $0.due(in: zone)) }
                    self.make(changes[...], waiting: Dictionary(waiting) { $1 }) { outcome in
                        self.list { held, _ in answer(self.compare(outcome, held)) }
                    }
                }
            }
        }
    }

    /// What should wait after the last change with a time, and when it comes.
    private var expected: [String: Double] = [:]

    private func make(_ changes: ArraySlice<NotificationChange>, waiting: [String: Double], _ answer: @escaping @MainActor (Outcome) -> Void) {
        expected = waiting
        go(on: changes, missing: [], answer)
    }

    /// Make the removals that come next, or the posts, each of which has a tag of its own.
    /// macOS keeps no order, so what follows waits until these are done.
    private func go(on changes: ArraySlice<NotificationChange>, missing: [MissingNotification], _ answer: @escaping @MainActor (Outcome) -> Void) {
        var tags = Set<String>()
        let removals = changes.prefix {
            guard case .remove(let tag) = $0 else { return false }
            tags.insert(tag)
            return true
        }
        guard removals.isEmpty else {
            return remove(tags) { left in
                for tag in tags { self.expected[tag] = nil }
                self.go(on: changes.dropFirst(removals.count), missing: missing + left.sorted().map { .init(tag: $0, why: .notRemoved) }, answer)
            }
        }
        let posts = changes.prefix { if case .put(let one) = $0 { tags.insert(one.tag).inserted } else { false } }
        guard posts.isEmpty else {
            return post(posts, stuck: Set(missing.filter { $0.why == .notRemoved }.map { $0.tag })) {
                self.go(on: changes.dropFirst(posts.count), missing: missing + $0, answer)
            }
        }
        // The person can take the permission away at any moment.
        guard missing.contains(where: { $0.why == .unavailable }) else { return answer(.done(missing)) }
        centre.permission { answer($0 == .allowed ? .done(missing) : .notAllowed($0)) }
    }

    /// `stuck`: macOS can still be about to remove these, so a new one would go with them.
    private func post(_ posts: ArraySlice<NotificationChange>, stuck: Set<String>, _ answer: @escaping @MainActor ([MissingNotification]) -> Void) {
        var missing: [MissingNotification] = [], left = 1
        let end = {
            left -= 1
            if left == 0 { answer(missing) }
        }
        let zone = timeZone()
        for case .put(let one) in posts {
            let (instant, moment) = one.when.map { $0.next(in: zone) } ?? (0, nil)
            if let why = stuck.contains(one.tag) ? .unavailable : refusal(one, instant) {
                missing.append(.init(tag: one.tag, why: why))
                continue
            }
            expected[one.tag] = moment.map { _ in Double(instant) }
            left += 1
            made += 1
            let mark = "\(start) \(made)"
            unlisted[one.tag] = mark
            centre.add(one, mark: mark, at: moment) { [tag = one.tag] isTaken in
                if !isTaken {
                    missing.append(.init(tag: tag, why: .unavailable))
                    self.expected[tag] = nil
                    self.unlisted[tag] = nil
                }
                end()
            }
        }
        end()
    }

    /// What macOS holds, once all that it took before are listed. The second value has the
    /// tags of those that never were, perhaps because the person removed them.
    private func list(_ pauses: ArraySlice<Double> = pauses[...], _ answer: @escaping @MainActor (HeldNotifications, Set<String>) -> Void) {
        centre.held { held in
            self.unlisted = self.unlisted.filter { !held.marks.contains($0.value) }
            if !self.unlisted.isEmpty, let pause = pauses.first {
                return self.pause(pause) { self.list(pauses.dropFirst(), answer) }
            }
            let lost = Set(self.unlisted.keys)
            self.unlisted = [:]
            answer(held, lost)
        }
    }

    /// Take these back, and answer with those that macOS still holds after `pauses`. One
    /// that was never listed is taken back too.
    private func remove(_ tags: Set<String>, _ answer: @escaping @MainActor (Set<String>) -> Void) {
        list { held, lost in
            let lost = lost.intersection(tags)
            if !lost.isEmpty { for areShown in [false, true] { self.centre.remove(lost, areShown: areShown) } }
            self.look(for: tags, in: held, removed: (lost, lost), Self.pauses[...], answer)
        }
    }

    /// Ask only once for each that is there. A removal of nothing, or a second one, could
    /// come late and take the next post with the tag.
    private func look(for tags: Set<String>, in held: HeldNotifications, removed: (waiting: Set<String>, shown: Set<String>),
                      _ pauses: ArraySlice<Double>, _ answer: @escaping @MainActor (Set<String>) -> Void) {
        let waiting = tags.intersection(held.waiting.map { $0.tag }), shown = tags.intersection(held.shown.map { $0.tag })
        guard !waiting.isEmpty || !shown.isEmpty else { return answer([]) }
        let new = (waiting: waiting.subtracting(removed.waiting), shown: shown.subtracting(removed.shown))
        if !new.waiting.isEmpty { centre.remove(new.waiting, areShown: false) }
        if !new.shown.isEmpty { centre.remove(new.shown, areShown: true) }
        let removed = (waiting: removed.waiting.union(waiting), shown: removed.shown.union(shown))
        guard new.waiting.isEmpty, new.shown.isEmpty else {
            return centre.held { self.look(for: tags, in: $0, removed: removed, pauses, answer) }
        }
        guard let pause = pauses.first else { return answer(waiting.union(shown)) }
        self.pause(pause) {
            self.centre.held { self.look(for: tags, in: $0, removed: removed, pauses.dropFirst(), answer) }
        }
    }

    private func refusal(_ one: AppNotification, _ instant: Int) -> MissingNotification.Reason? {
        if !one.isValid { return .invalid }
        guard one.when != nil else { return nil }
        // Within the last second its moment could pass on the way to macOS.
        if Double(instant) < centre.now + 1 { return .inPast }
        return expected[one.tag] == nil && expected.count >= Self.mostWaiting ? .tooManyWaiting : nil
    }

    /// macOS says nothing when it drops one that waits, so look.
    private func compare(_ outcome: Outcome, _ held: HeldNotifications) -> Outcome {
        guard case .done(let missing) = outcome else { return outcome }
        for one in held.waiting { expected[one.tag] = nil }
        let now = centre.now, dropped = expected.filter { $0.value > now }.map { $0.key }.sorted()
        return .done(missing + dropped.map { .init(tag: $0, why: .tooManyWaiting) })
    }

    /// What macOS holds, and what the person's clock showed before that was read. One
    /// whose time has come counts as shown, though macOS can still be about to show it.
    func posted(_ answer: @escaping @MainActor (NotificationMoment, HeldNotifications) -> Void) {
        let now = centre.now, instant = Int(now.rounded(.down)), zone = timeZone()
        let clock = NotificationMoment(local: instant + NotificationMoment.offset(of: zone, at: instant))
        list { held, _ in
            let come = held.waiting.filter { $0.due(in: zone) <= now }
            answer(clock, HeldNotifications(waiting: held.waiting.filter { $0.due(in: zone) > now }, shown: held.shown + come))
        }
    }

    /// The person clicked it, or pressed this button of it.
    func clicked(_ tag: String, button: String? = nil) {
        unlisted[tag] = nil
        OpenRequests.clicked(tag, button: button)
    }
}

/// `Notifications` in Roc: kinds 208 to 211.
@MainActor
final class NotificationService: ServiceHandler {
    let kinds: [ServiceKind] = [.byItself(208), .byPerson(209), .byItself(210), .byItself(211)]
    private let context: ServiceContext
    private let notifications: Notifications
    private let inFlight: InFlight
    /// What holds a quit until the page has had its turn for the answer. That turn can
    /// ask for the next change.
    private var answered: [UInt64: InFlightClaim] = [:]
    private var pageIsDone = false

    convenience init(_ context: ServiceContext) { self.init(context, .current, .current) }

    init(_ context: ServiceContext, _ notifications: Notifications, _ inFlight: InFlight) {
        (self.context, self.notifications, self.inFlight) = (context, notifications, inFlight)
        let time = context.specTime
        if notifications.centre.isAvailable {
            notifications.centre.listen { time().map { Double($0) / 1000 } ?? NotificationMoment.wallClock() }
            notifications.begin()
        }
    }

    func quitClaim(_ kind: UInt16, handles: [UInt64], _ r: Reader) -> InFlightClaim? {
        kind == 209 ? nil : InFlightClaim(.saving, in: inFlight)
    }

    func start(id: UInt64, kind: UInt16, progressMS: UInt32, handles: [UInt64], _ r: inout Reader) {
        guard handles.isEmpty, progressMS == 0 else { fatal("a request about notifications takes no handles or progress") }
        guard let request = context.requests[id]?.request else { return }
        let changes = kind == 210 ? Self.changes(&r) : []
        // A dialog can stay open for long, and nothing is lost with it.
        let claim = kind == 209 ? nil : context.takeQuitClaim() ?? InFlightClaim(.saving, in: inFlight)
        if let claim { notifications.holdQuit(claim) }
        guard notifications.isAvailable(context.say) else {
            context.requests.holdPending(request)
            return context.postAnswer { [weak self] in self?.answer(request, 243, [1], .failed, claim) }
        }
        if kind == 209 {
            return notifications.ask { [weak self] permission in
                self?.context.postAnswer { [weak self] in self?.answer(request, 240, [permission.rawValue], .ok, nil) }
            }
        }
        context.requests.holdPending(request)
        let notifications = notifications, work = context.requests.claimWork(), postAnswer = context.postAnswer
        notifications.inOrder { [self] done in
            Self.perform(kind, changes, notifications) { tag, body, outcome in
                // Without its page this doesn't run, and the claim ends with it.
                postAnswer { [weak self] in self?.answer(request, tag, body, outcome, claim) }
                work.finish()
                done()
            }
        }
    }

    private static func perform(_ kind: UInt16, _ changes: [NotificationChange], _ notifications: Notifications,
                                _ answer: @escaping @MainActor (UInt16, [UInt8], ObserveOutcome) -> Void) {
        switch kind {
        case 208: notifications.centre.permission { answer(240, [$0.rawValue], .ok) }
        case 210:
            notifications.change(changes) {
                switch $0 {
                case .notAllowed(let permission): answer(243, [permission == .denied ? 3 : 2], .failed)
                case .done(let missing):
                    answer(241, bytes(missing) { Wire.putStr(&$0, $1.tag); $0.append($1.why.rawValue) }, missing.isEmpty ? .ok : .failed)
                }
            }
        default:
            notifications.posted { now, held in
                var out: [UInt8] = []
                put(&out, now)
                let shown = held.shown.map { var one = $0; one.when = nil; return one }
                answer(242, out + bytes(shown + held.waiting, put), .ok)
            }
        }
    }

    private static func bytes<Item>(_ items: [Item], _ put: (inout [UInt8], Item) -> Void) -> [UInt8] {
        var out: [UInt8] = []
        Wire.putU32(&out, UInt32(items.count))
        for item in items { put(&out, item) }
        return out
    }

    private static func put(_ out: inout [UInt8], _ one: AppNotification) {
        for text in [one.tag, one.title, one.body] { Wire.putStr(&out, text) }
        guard let when = one.when else { return out.append(0) }
        out.append(1)
        put(&out, when)
    }

    private static func put(_ out: inout [UInt8], _ when: NotificationMoment) {
        Wire.putI64(&out, Int64(when.year))
        out += [UInt8(when.month), UInt8(when.day)]
        Wire.putU32(&out, UInt32(when.second))
    }

    static func changes(_ r: inout Reader) -> [NotificationChange] {
        (0..<Int(r.u32())).map { _ in
            guard r.u8() == 1 else { return .remove(r.str()) }
            var one = AppNotification(tag: r.str(), title: r.str(), body: r.str(), sounds: r.u8() == 1)
            if r.u8() == 1 {
                one.when = NotificationMoment(year: Int(Int64(bitPattern: r.u64())), month: Int(r.u8()), day: Int(r.u8()), second: Int(r.u32()))
            }
            one.buttons = (0..<Int(r.u32())).map { _ in NotificationButton(id: r.str(), label: r.str()) }
            return .put(one)
        }
    }

    private func answer(_ request: ServiceRequest, _ tag: UInt16, _ body: [UInt8], _ outcome: ObserveOutcome, _ claim: InFlightClaim?) {
        guard context.requests.contains(request) else { claim?.end(); return }
        if let claim {
            if pageIsDone { claim.end() } else {
                answered[request.id] = claim
                context.requests.whenOver(request) { [weak self] in self?.answered.removeValue(forKey: request.id)?.end() }
            }
        }
        context.answer(request, tag: tag, body, .last(outcome))
    }

    /// The app is certain to end, so no turn comes for an answer. A change that macOS
    /// is taking still holds the end.
    func stopStarting() {
        pageIsDone = true
        for claim in answered.values { claim.end() }
        answered.removeAll()
    }

    func teardown() { stopStarting() }
}
