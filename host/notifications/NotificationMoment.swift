import Foundation

/// A date and a time on the person's clock, without a time zone.
struct NotificationMoment: Equatable, Sendable {
    var year: Int, month: Int, day: Int
    /// Of that day, from 0.
    var second: Int

    /// Seconds since 1970, as the Mac's clock has them.
    static func wallClock() -> Double {
        Date().timeIntervalSince1970
    }

    /// How far the zone is ahead of UTC then, in seconds.
    static func offset(of zone: TimeZone, at instant: Int) -> Int {
        zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(instant)))
    }

    private static let secondsOfADay = 86_400

    /// Seconds since 1970 on a clock that never changes, as UTC would show them.
    /// The two conversions are Howard Hinnant's days_from_civil and civil_from_days
    /// (https://howardhinnant.github.io/date_algorithms.html), in the public domain.
    var local: Int {
        let y = month <= 2 ? year - 1 : year, era = Self.floor(y, 400), ofEra = y - era * 400
        let ofYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146_097 + ofEra * 365 + ofEra / 4 - ofEra / 100 + ofYear - 719_468
        return days * Self.secondsOfADay + second
    }

    init(year: Int, month: Int, day: Int, second: Int) {
        (self.year, self.month, self.day, self.second) = (year, month, day, second)
    }

    init(local: Int) {
        let days = Self.floor(local, Self.secondsOfADay)
        let z = days + 719_468, era = Self.floor(z, 146_097), ofEra = z - era * 146_097
        let y = (ofEra - ofEra / 1460 + ofEra / 36_524 - ofEra / 146_096) / 365
        let ofYear = ofEra - (365 * y + y / 4 - y / 100), m = (5 * ofYear + 2) / 153
        let month = m < 10 ? m + 3 : m - 9
        self.init(year: y + era * 400 + (month <= 2 ? 1 : 0), month: month, day: ofYear - (153 * m + 2) / 5 + 1,
                  second: local - days * Self.secondsOfADay)
    }

    private static func floor(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }

    /// When this comes in `zone`, in seconds since 1970, and what the clock shows then.
    /// Of a time that comes twice this is the first. For one that the change to
    /// summer time skips it is the first moment after the change.
    func next(in zone: TimeZone) -> (instant: Int, moment: NotificationMoment) {
        let offset = { (instant: Int) in Self.offset(of: zone, at: instant) }
        let local = local, before = offset(local - Self.secondsOfADay), after = offset(local + Self.secondsOfADay)
        let early = local - before, late = local - after
        if offset(early) == before { return (early, self) }
        if offset(late) == after { return (late, self) }
        // The clock jumps between the two.
        var low = min(early, late), high = max(early, late)
        let was = offset(low)
        while high - low > 1 {
            let middle = low + (high - low) / 2
            if offset(middle) == was { low = middle } else { high = middle }
        }
        return (high, NotificationMoment(local: high + offset(high)))
    }
}
