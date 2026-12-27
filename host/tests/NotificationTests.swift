import Foundation
@testable import HostCore
@testable import HostCoreTests
@testable import HostNotifications
@testable import HostTestSupport
@testable import RocHost

/// Notifications, from the engine's commands to a centre of the test's own.
@MainActor
enum NotificationTests {
    /// As unreliable as macOS may be. It answers later, and it makes a removal without a
    /// word after as many of the posts and reads behind it as `lags` says. A post is in
    /// the list only after `unlisted` reads.
    private final class Slow: NotificationCentre {
        let own = OwnNotifications()
        let isAvailable: Bool
        var asks = 0, lags: [Int] = [], removals = 0, unlisted = 0, offers = 0
        /// Whether a removal takes only what is in the list.
        var sparesUnlisted = false
        /// With those that the list has instead, still from an earlier post.
        private var hidden: [String: (left: Int, mark: String, earlier: [AppNotification])] = [:]
        private var late: [(left: Int, tags: Set<String>, areShown: Bool)] = []
        init(isAvailable: Bool = true) { self.isAvailable = isAvailable }
        var now: Double { own.now }
        func listen(_ clock: @escaping @MainActor () -> Double) {}
        func permission(_ answer: @escaping Answer<NotificationPermission>) { MainActorHop.post { self.own.permission(answer) } }
        func ask(_ answer: @escaping Answer<NotificationPermission>) { asks += 1; own.ask(answer) }
        func held(_ answer: @escaping Answer<HeldNotifications>) {
            later {
                self.own.held { held in
                    var seen = held
                    seen.shown.removeAll { self.hidden[$0.tag] != nil }
                    seen.waiting.removeAll { self.hidden[$0.tag] != nil }
                    for one in self.hidden.values {
                        seen.shown += one.earlier
                        seen.marks.remove(one.mark)
                    }
                    self.hidden = self.hidden.compactMapValues { $0.left > 1 ? ($0.left - 1, $0.mark, $0.earlier) : nil }
                    answer(seen)
                }
            }
        }
        func add(_ notification: AppNotification, mark: String, at moment: NotificationMoment?, _ answer: @escaping Answer<Bool>) {
            later {
                if self.unlisted > 0 { self.hidden[notification.tag] = (self.unlisted, mark, self.own.shows.filter { $0.tag == notification.tag }) }
                self.own.add(notification, mark: mark, at: moment, answer)
            }
        }
        func offer(_ groups: [String: [NotificationButton]], _ done: @escaping @MainActor @Sendable () -> Void) {
            offers += 1
            later { self.own.offer(groups, done) }
        }
        func remove(_ tags: Set<String>, areShown: Bool) {
            removals += 1
            late.append((lags.isEmpty ? 1 : lags.removeFirst(), tags, areShown))
        }

        private func later(_ work: @escaping @MainActor @Sendable () -> Void) {
            MainActorHop.post {
                work()
                for at in self.late.indices { self.late[at].left -= 1 }
                for one in self.late where one.left <= 0 {
                    let spared = self.sparesUnlisted ? one.tags.filter { self.hidden[$0] != nil } : []
                    self.own.remove(one.tags.subtracting(spared), areShown: one.areShown)
                }
                self.late.removeAll { $0.left <= 0 }
            }
        }
    }

    /// Noon of 28 February 2028, UTC.
    private static let noon = NotificationMoment(year: 2028, month: 2, day: 28, second: 43_200)
    private static let utc = TimeZone(secondsFromGMT: 0)!

    private static func one(_ tag: String, _ title: String = "Tea", in seconds: Int? = nil, buttons: [String] = []) -> AppNotification {
        AppNotification(tag: tag, title: title, when: seconds.map { NotificationMoment(local: noon.local + $0) },
                        buttons: buttons.map { NotificationButton(id: $0, label: "Do \($0)") })
    }

    private static func notifications(_ centre: any NotificationCentre, own: OwnNotifications) -> Notifications {
        let made = Notifications()
        (own.decided, own.timeZone) = (.allowed, { utc })
        own.listen { Double(noon.local) }
        (made.centre, made.timeZone) = (centre, { utc })
        made.pause = { _, body in MainActorHop.post(body) }
        return made
    }

    private static func quick() -> (Notifications, OwnNotifications) {
        let own = OwnNotifications()
        return (notifications(own, own: own), own)
    }

    private static func change(_ made: Notifications, _ changes: [NotificationChange]) throws -> Notifications.Outcome {
        var found: Notifications.Outcome?
        made.change(changes) { found = $0 }
        if made.centre is Slow { try MainLoop.wait { found != nil } }
        return try require(found, "The change did not end.")
    }

    private static func hear<Value>(_ ask: (@escaping @MainActor @Sendable (Value) -> Void) -> Void) throws -> Value {
        var found: Value?
        ask { found = $0 }
        try MainLoop.wait { found != nil }
        return found!
    }

    static let cases: [Case] = [
        Case("NotificationTests.aMomentIsOnThePersonsClock") {
            for local in [0, -1, 86_399, 951_782_400, 4_107_542_399, -62_135_596_800] {
                try check(NotificationMoment(local: local).local == local, "\(local) changed.")
            }
            try check(noon.local == 1_835_352_000, "The date is another day.")
            let zone = try require(TimeZone(identifier: "America/New_York"), "Missing time zone.")
            let at = { (month: Int, day: Int, second: Int) in NotificationMoment(year: 2026, month: month, day: day, second: second).next(in: zone) }
            // Eastern time is 5 hours behind UTC, and 4 in summer. It changes at 2:00.
            let plain = at(1, 5, 32_400)
            try check(plain.instant == NotificationMoment(year: 2026, month: 1, day: 5, second: 50_400).local && plain.moment.second == 32_400, "A plain time moved.")
            let skipped = at(3, 8, 9_000), first = NotificationMoment(year: 2026, month: 3, day: 8, second: 10_800)
            try check(skipped.moment == first && skipped.instant == first.local + 4 * 3600, "A skipped time became \(skipped).")
            try check(at(3, 8, 7_199).moment.second == 7_199 && at(3, 8, 10_800).moment == first, "A time beside the gap moved.")
            let twice = at(11, 1, 5_400)
            try check(twice.moment.second == 5_400 && twice.instant == twice.moment.local + 4 * 3600, "The second of two times was taken.")
            try check(at(11, 1, 7_200).instant == at(11, 1, 7_200).moment.local + 5 * 3600, "A time after both is wrong.")
        },
        Case("NotificationTests.aChangeSaysWhatIsMissing") {
            let (made, own) = quick()
            let outcome = try change(made, [.put(one("a")), .put(one("b", in: 60)), .put(one("late", in: 0)), .put(one("", in: 60)), .put(one("c", "")),
                                            .put(one("b", "Jam", in: 90)), .put(one("d", in: 60)), .remove("d")])
            try check(outcome == .done([.init(tag: "late", why: .inPast), .init(tag: "", why: .invalid), .init(tag: "c", why: .invalid)]), "It said \(outcome).")
            try check(own.shows == [one("a")] && own.waits == [one("b", "Jam", in: 90)], "It holds \(own.shows) and \(own.waits).")
            own.decided = .denied
            try check(try change(made, [.remove("a"), .put(one("e"))]) == .notAllowed(.denied) && own.shows.isEmpty, "Without permission a removal was not done.")
            try check(try change(made, [.remove("b")]) == .done([]) && own.waits.isEmpty, "A removal needed permission.")
        },
        // The new one with the tag stays, and the app then reads what is true.
        Case("NotificationTests.aLateRemovalTakesNothingElse") {
            for lags in [[1, 1], [2, 5], [6, 1], [4, 4], [9, 3]] {
                let slow = Slow(), own = slow.own, made = notifications(slow, own: own)
                for one in [one("a"), one("a", in: 60), one("b", in: 60)] { own.put(one, at: one.when) }
                slow.lags = lags
                let outcome = try change(made, [.remove("a"), .put(one("a", "Jam")), .remove("b"), .remove("c"), .put(one("b", "Jam", in: 90)), .put(one("c"))])
                try check(outcome == .done([]), "It said \(outcome) with \(lags).")
                try check(own.shows == [one("a", "Jam"), one("c")] && own.waits == [one("b", "Jam", in: 90)], "It holds \(own.shows) and \(own.waits) with \(lags).")
                // Nothing of the changes is still to come.
                for _ in 0..<10 { _ = try hear { slow.held($0) } }
                try check(own.shows.count == 2 && own.waits.count == 1 && slow.removals == 3, "A removal came later with \(lags).")
                slow.lags = [3]
                try check(try change(made, [.remove("b")]) == .done([]) && own.waits.isEmpty, "The change ended before its removal.")
            }
        },
        // macOS takes a notification and lists it a moment later.
        Case("NotificationTests.aPostThatIsListedLateIsNotLost") {
            for reads in [1, 3, 8, 20] {
                let slow = Slow(), own = slow.own, made = notifications(slow, own: own)
                slow.unlisted = reads
                try check(try change(made, [.put(one("a")), .put(one("b", in: 60))]) == .done(reads < 9 ? [] : [.init(tag: "b", why: .tooManyWaiting)]), "The one that waits was not found after \(reads) reads.")
                try check(try change(made, [.put(one("c")), .remove("c"), .put(one("d"))]) == .done([]), "The changes failed with \(reads).")
                try check(!own.shows.contains(one("c")), "The removal did not find it after \(reads) reads.")
                if reads < 9 {
                    let seen: Set<String> = try hear { answer in made.posted { _, held in answer(Set((held.shown + held.waiting).map { $0.tag })) } }
                    try check(seen == ["a", "b", "d"], "The app read \(seen) with \(reads).")
                }
            }
        },
        // The tag and the text are the same, and the earlier one is still shown.
        Case("NotificationTests.aPostIsNotTakenForAnEarlierOne") {
            let slow = Slow(), own = slow.own, made = notifications(slow, own: own)
            own.put(one("a"), at: nil)
            own.put(one("b"), at: nil)
            (slow.unlisted, slow.sparesUnlisted) = (3, true)
            try check(try change(made, [.put(one("a", in: 60))]) == .done([]) && own.waits == [one("a", in: 60)], "The one with a new time was called missing.")
            for step in [NotificationChange.put(one("b")), .remove("b")] { try check(try change(made, [step]) == .done([]), "The change failed.") }
            for _ in 0..<5 { _ = try hear { slow.held($0) } }
            try check(own.shows == [one("a")], "The removal took the earlier one only, and left \(own.shows).")
        },
        Case("NotificationTests.aPercentSignIsDoubledInTheBody") {
            for (body, written) in [("50% off", "50%% off"), ("%d%%", "%%d%%%%"), ("%", "%%"), ("", "")] {
                try check(NotificationBody.written(body) == written && NotificationBody.read(written) == body, "\(body) became \(NotificationBody.written(body)).")
            }
        },
        Case("NotificationTests.aRemovalThatNeverComesIsNamed") {
            let slow = Slow(), made = notifications(slow, own: slow.own)
            slow.own.put(one("a", in: 60), at: one("a", in: 60).when)
            slow.lags = [.max]
            var waited = 0.0
            made.pause = { waited += $0; MainActorHop.post($1) }
            let outcome = try change(made, [.remove("a"), .put(one("a", "Jam")), .put(one("b"))])
            try check(outcome == .done([.init(tag: "a", why: .notRemoved), .init(tag: "a", why: .unavailable)]) && slow.own.shows == [one("b")], "It said \(outcome).")
            try check(abs(waited - 2) < 0.001 && slow.removals == 1, "It waited \(waited) seconds and asked \(slow.removals) times.")
        },
        Case("NotificationTests.thePersonTravels") {
            let (made, own) = quick()
            // It is noon in UTC, so nine o'clock comes only further west.
            let nine = NotificationChange.put(one("a", in: -3 * 3600))
            try check(try change(made, [nine]) == .done([.init(tag: "a", why: .inPast)]), "Nine o'clock has not passed.")
            let west = TimeZone(secondsFromGMT: -5 * 3600)!
            (made.timeZone, own.timeZone) = ({ west }, { west })
            try check(try change(made, [nine]) == .done([]) && own.waits.count == 1, "The zone of the start stayed.")
            let now = try hear { answer in made.posted { now, _ in answer(now) } }
            try check(now.second == 7 * 3600, "The person's clock shows \(now).")
        },
        Case("NotificationTests.nothingIsLostInSilence") {
            let (made, own) = quick()
            own.room = 2
            _ = try change(made, [.put(one("a", in: 60)), .put(one("b", in: 70))])
            let outcome = try change(made, [.put(one("c", in: 80))])
            try check(outcome == .done([.init(tag: "a", why: .tooManyWaiting)]), "It said \(outcome) about the one that was dropped.")

            let (full, all) = quick()
            let many = (0..<70).map { NotificationChange.put(one("\($0)", in: 60 + $0)) }
            guard case .done(let missing) = try change(full, many) else { return try check(false, "The change was not made.") }
            try check(missing.map { $0.tag } == (64..<70).map(String.init) && missing.allSatisfy { $0.why == .tooManyWaiting } && all.waits.count == 64, "It dropped \(missing).")
            try check(try change(full, [.put(one("3", "Jam", in: 61)), .remove("4"), .put(one("64", in: 99))]) == .done([]), "One in the place of another did not fit.")
        },
        Case("NotificationTests.aNameHoldsItsButtons") {
            for buttons in [[], [("done", "Done")], [("a:1", "é"), ("2:b", "3:"), ("com.apple.UNNotificationDefaultActionIdentifier", " ")]] {
                let buttons = buttons.map { NotificationButton(id: $0.0, label: $0.1) }, name = NotificationButtons.name(buttons)
                try check(NotificationButtons.read(name) == buttons, "\(name) lost its buttons.")
            }
            for name in ["", "com.apple.UNNotificationDefaultActionIdentifier", "buttons 1", "buttons 1:a", "buttons 2:a", "buttons -1:a1:b", "buttons x:a1:b", "buttons 1:a1:bc"] {
                try check(NotificationButtons.read(name) == nil, "\(name) has buttons.")
            }
        },
        // `buttons(of:)` has only those of a group that macOS got.
        Case("NotificationTests.eachPostKeepsItsButtons") {
            let slow = Slow(), own = slow.own, made = notifications(slow, own: own)
            let all = [one("a", buttons: ["x"]), one("b", in: 60, buttons: ["x", "y"]), one("c")]
            try check(try change(made, [.put(all[0]), .put(one("d", buttons: ["x"]))]) == .done([]) && slow.offers == 1, "macOS got the buttons \(slow.offers) times.")
            slow.unlisted = 2
            try check(try change(made, [.put(all[1]), .put(all[2])]) == .done([]) && slow.offers == 2, "The second group was not offered.")
            for one in all { try check(own.buttons(of: one) == one.buttons, "\(one.tag) has \(own.buttons(of: one)).") }
            try check(try change(made, [.put(all[0]), .put(one("e", in: 70, buttons: ["x", "y"]))]) == .done([]) && slow.offers == 2, "Known buttons were offered again.")
            // Buttons that nothing shows any more go with the next new group.
            try check(try change(made, [.remove("b"), .remove("e"), .put(one("f", buttons: ["z"])), .put(one("g", in: 80, buttons: ["y"]))]) == .done([]), "The change failed.")
            try check(try change(made, [.put(one("f", buttons: ["w"]))]) == .done([]) && own.buttons(of: all[1]).isEmpty && own.buttons(of: all[0]) == all[0].buttons, "The groups pile up.")
            // macOS has the group `t`, and nothing shows it. The new `v` must not take it from `i`.
            for step in [NotificationChange.put(one("j", buttons: ["t"])), .remove("j")] { try check(try change(made, [step]) == .done([]), "The change failed.") }
            let both = [one("i", buttons: ["t"]), one("k", buttons: ["v"])]
            try check(try change(made, both.map { .put($0) }) == .done([]), "The change failed.")
            for one in both { try check(own.buttons(of: one) == one.buttons, "\(one.tag) has \(own.buttons(of: one)).") }
            let offers = slow.offers, wrong = [one("h", buttons: [""]), one("i", buttons: ["x", "x"])]
            try check(try change(made, wrong.map { .put($0) }) == .done(wrong.map { .init(tag: $0.tag, why: .invalid) }) && slow.offers == offers, "It took a wrong button.")
        },
        // The app was started again, and macOS has forgotten the groups.
        Case("NotificationTests.buttonsOfAnEarlierRunWork") {
            let slow = Slow(), own = slow.own, held = [one("a", buttons: ["x"]), one("b", in: 60, buttons: ["y"])]
            for one in held { own.put(one, at: one.when) }
            let made = notifications(slow, own: own)
            for id in [UInt64(1), 2] {
                try withService(made) { host in _ = try answer(host, changes(id, [one("c", buttons: ["x"])])) }
            }
            for one in held { try check(own.buttons(of: one) == one.buttons, "\(one.tag) has \(own.buttons(of: one)).") }
            try check(slow.offers == 1, "It offered them \(slow.offers) times.")
        },
        // A page can go between a post and its removal, and both still happen in order.
        Case("NotificationTests.changesHappenInOrderAndOutliveThePage") {
            let slow = Slow(), made = notifications(slow, own: slow.own)
            try withService(made) { host in
                host.apply([0] + changes(1, [one("a", in: 60), one("b", in: 60)]) + remove(2, "a") + changes(3, [one("a", "Jam")]) + remove(4, "b"), layout: false)
                try MainLoop.wait { host.pending.requests == 0 && host.pending.posted == 0 }
                try check(ServiceTableTests.received.suffix(4).map(\.id) == [1, 2, 3, 4], "The answers came in another order.")
                try check(slow.own.shows == [one("a", "Jam")] && slow.own.waits.isEmpty, "It holds \(slow.own.shows) and \(slow.own.waits).")
                host.apply([0] + changes(5, [one("c", in: 60)]), layout: false)
            }
            try MainLoop.wait { slow.own.waits == [one("c", in: 60)] }
        },
        Case("NotificationTests.theAppReadsWhatIsHeld") {
            let slow = Slow(), own = slow.own, made = notifications(slow, own: own)
            own.put(one("a"), at: nil)
            own.put(one("b", "Jam", in: 60), at: one("b", in: 60).when)
            try withService(made) { host in
                let bytes = try answer(host, ServiceTableTests.effect(1, kind: 211))
                var now: [UInt8] = []
                Wire.putI64(&now, 2028)
                now += [2, 28]
                Wire.putU32(&now, 43_200)
                var body = now
                Wire.putU32(&body, 2)
                for text in ["a", "Tea", ""] { Wire.putStr(&body, text) }
                body.append(0)
                for text in ["b", "Jam", ""] { Wire.putStr(&body, text) }
                body += [1] + now.dropLast(4)
                Wire.putU32(&body, 43_260)
                try check(bytes == Wire.serviceAnswer(tag: 242, body, handleCount: 0, last: true), "The list is \(bytes ?? []).")
                own.decided = .denied
                try check(try answer(host, ServiceTableTests.effect(2, kind: 208)) == Wire.serviceAnswer(tag: 240, [2], handleCount: 0, last: true), "The permission is another.")
            }
        },
        // A change that macOS did in part has not done what the app asked.
        Case("NotificationTests.theRecordingSaysThatAChangeFailed", process: .own) {
            let (made, own) = quick()
            let steps = try EffectSpanTests.recordedSteps(1...4) {
                try withService(made) { host in
                    _ = try answer(host, changes(1, [one("a", in: 60)]))
                    _ = try answer(host, changes(2, [one("b", in: 60), one("", in: 60)]))
                    own.decided = .denied
                    _ = try answer(host, changes(3, [one("c", in: 60)]))
                    _ = try answer(host, ServiceTableTests.effect(4, kind: 208))
                }
            }
            try check(own.waits.map(\.tag) == ["a", "b"], "It holds \(own.waits).")
            try check(steps == [0, 3, 3, 0].map { "effect 0, complete \($0), send 0" }, "The requests are recorded as \(steps).")
        },
        Case("NotificationTests.oneDialogAnswersAll") {
            let slow = Slow(), made = notifications(slow, own: slow.own)
            slow.own.decided = .notAsked
            try withService(made) { host in
                try check(host.serviceTable.personKinds == [59, 60, 65, 203, 209, 216], "A list would wait for the dialog.")
                host.apply([0] + ServiceTableTests.effect(1, kind: 209) + ServiceTableTests.effect(2, kind: 209) + ServiceTableTests.effect(3, kind: 209)
                    + ServiceTableTests.cancel(3), layout: false)
                try check(slow.asks == 1, "The person was asked \(slow.asks) times.")
                try check(host.shouldTerminate(keyWindow: nil) == .terminateNow, "A dialog held up Quit.")
            }
            try withService(made) { host in
                host.apply([0] + ServiceTableTests.effect(4, kind: 209), layout: false)
                let before = ServiceTableTests.received.count
                try check(slow.own.answer(.denied), "No dialog is open.")
                try MainLoop.wait { ServiceTableTests.received.count > before }
                try check(slow.asks == 1 && ServiceTableTests.received.last == .init(id: 4, bytes: Wire.serviceAnswer(tag: 240, [2], handleCount: 0, last: true)),
                          "The next page did not get the answer.")
            }
            // Allowed in System Settings, while macOS still has its dialog.
            slow.own.decided = .notAsked
            var heard: [NotificationPermission] = []
            made.ask { heard.append($0) }
            slow.own.decided = .allowed
            made.ask { heard.append($0) }
            try MainLoop.wait { heard.count == 2 }
            try check(heard == [.allowed, .allowed], "They heard \(heard).")
        },
        Case("NotificationTests.withoutABundleTheAuthorHearsIt") {
            let slow = Slow(isAvailable: false), made = notifications(slow, own: slow.own)
            try withService(made) { host in
                for (id, kind) in [(UInt64(1), UInt16(208)), (2, 209), (3, 211)] {
                    try check(try answer(host, ServiceTableTests.effect(id, kind: kind)) == Wire.serviceAnswer(tag: 243, [1], handleCount: 0, last: true), "Kind \(kind) answered something else.")
                }
                try check(slow.asks == 0, "It asked macOS.")
            }
            var said: [String] = []
            for _ in 0..<2 { try check(!made.isAvailable { said.append($0) }, "It has notifications.") }
            try check(said.isEmpty, "The author heard it more than once.")
            let other = notifications(slow, own: slow.own)
            for _ in 0..<2 { _ = other.isAvailable { said.append($0) } }
            try check(said.count == 1, "The author heard \(said).")
        },
        Case("NotificationTests.aQuitWaitsForAChange") {
            let slow = Slow(), made = notifications(slow, own: slow.own), inFlight = InFlight()
            try withService(made, inFlight) { host in
                host.quitWait = QuitWait(for: inFlight, ask: nil)
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0] + changes(1, [one("a", in: 60)]), layout: false)
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The app quit before its change.")
                try MainLoop.wait { !replies.isEmpty }
                try check(replies == [true] && slow.own.waits.count == 1, "The quit went on with \(replies) and \(slow.own.waits).")
            }
        },
        // Several changes share one limit, also one that begins after it.
        Case("NotificationTests.aQuitWaitsOnlyForSoLong") {
            let slow = Slow(), made = notifications(slow, own: slow.own), inFlight = InFlight()
            slow.own.put(one("a", in: 60), at: one("a", in: 60).when)
            slow.lags = [.max]
            var limits: [@MainActor @Sendable () -> Void] = [], looks: [@MainActor @Sendable () -> Void] = []
            made.quitLimit = { limits.append($0) }
            made.pause = { looks.append($1) }
            try withService(made, inFlight) { host in
                host.quitWait = QuitWait(for: inFlight, ask: nil)
                var replies: [Bool] = []
                host.replyToTermination = { replies.append($0) }
                host.apply([0] + remove(1, "a") + changes(2, [one("b", in: 60)]), layout: false)
                try check(host.shouldTerminate(keyWindow: nil) == .terminateLater, "The app quit before its change.")
                host.apply([0] + changes(3, [one("c", in: 60)]), layout: false)
                try MainLoop.wait { looks.count == 1 }
                try check(limits.count == 1 && replies.isEmpty, "The quit has \(limits.count) limits and \(replies).")
                limits[0]()
                try MainLoop.wait { !replies.isEmpty }
                try check(replies == [true], "The quit went on with \(replies).")
            }
        },
    ]

    private static func withService(_ made: Notifications, _ inFlight: InFlight = InFlight(), _ body: (Host) throws -> Void) throws {
        var services = ServiceRegistry.core
        services.grants = try GrantTable.decode(HttpOriginTests.response([.notifications]))
        services.register(teardownOrder: 8) { NotificationService($0, made, inFlight) }
        try ServiceTableTests.recording(services, body)
    }

    private static func answer(_ host: Host, _ commands: [UInt8]) throws -> [UInt8]? {
        let before = ServiceTableTests.received.count
        host.apply([0] + commands, layout: false)
        try MainLoop.wait { ServiceTableTests.received.count > before }
        return ServiceTableTests.received.last?.bytes
    }

    private static func changes(_ id: UInt64, _ posts: [AppNotification]) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putU32(&body, UInt32(posts.count))
        for one in posts {
            body.append(1)
            for text in [one.tag, one.title, one.body] { Wire.putStr(&body, text) }
            body += [1, one.when == nil ? 0 : 1]
            if let when = one.when {
                Wire.putI64(&body, Int64(when.year))
                body += [UInt8(when.month), UInt8(when.day)]
                Wire.putU32(&body, UInt32(when.second))
            }
            Wire.putU32(&body, UInt32(one.buttons.count))
            for button in one.buttons { for text in [button.id, button.label] { Wire.putStr(&body, text) } }
        }
        return ServiceTableTests.effect(id, kind: 210, body: body)
    }

    private static func remove(_ id: UInt64, _ tag: String) -> [UInt8] {
        var body: [UInt8] = []
        Wire.putU32(&body, 1)
        body.append(0)
        Wire.putStr(&body, tag)
        return ServiceTableTests.effect(id, kind: 210, body: body)
    }
}
