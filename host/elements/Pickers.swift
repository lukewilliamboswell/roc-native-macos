import AppKit
import HostCore

/// The wire uses proleptic Gregorian dates and times of day, even when AppKit
/// presents the picker's segments using a different calendar or locale.
enum PickerWire {
    static let secondsPerDay: Int64 = 86_400
    static let firstDay = daysFromCivil(1583, 1, 1)
    static let lastDay = daysFromCivil(9999, 12, 31)

    static func day(_ text: String) -> Int64? {
        let negative = text.utf8.first == 45
        let positive = text.utf8.first == 43
        let parts = text.utf8.dropFirst(negative || positive ? 1 : 0)
            .split(separator: 45, omittingEmptySubsequences: false)
        guard parts.count == 3,
              let magnitude = digits(parts[0], length: 4...10),
              let year = Int32(exactly: negative ? -magnitude : magnitude),
              let month = digits(parts[1], length: 2...2), (1...12).contains(month),
              let day = digits(parts[2], length: 2...2), day >= 1 else { return nil }
        // Match GregorianDate.to_text, including its signed expanded years.
        guard negative ? magnitude != 0 && (parts[0].count == 4 || parts[0].first != 48)
                : positive ? magnitude >= 10_000 && parts[0].first != 48
                : parts[0].count == 4 else { return nil }
        let y = Int64(year)
        let leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
        let lengths: [Int64] = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day <= lengths[Int(month) - 1] else { return nil }
        return daysFromCivil(y, month, day)
    }

    static func seconds(_ text: String) -> Int64? {
        let parts = text.utf8.split(separator: 46, omittingEmptySubsequences: false)
        guard parts.count == 1 || (parts.count == 2 && !parts[1].isEmpty && parts[1].allSatisfy(isDigit)) else {
            return nil
        }
        let hms = parts[0].split(separator: 58, omittingEmptySubsequences: false)
        guard hms.count == 3,
              let hour = digits(hms[0], length: 2...2), hour < 24,
              let minute = digits(hms[1], length: 2...2), minute < 60,
              let second = digits(hms[2], length: 2...2), second < 60 else { return nil }
        return hour * 3600 + minute * 60 + second
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

    private static func digits(_ bytes: Substring.UTF8View, length: ClosedRange<Int>) -> Int64? {
        guard length.contains(bytes.count), bytes.allSatisfy(isDigit) else { return nil }
        return bytes.reduce(0) { $0 * 10 + Int64($1 - 48) }
    }

    static func date(_ day: Int64) -> Date {
        Date(timeIntervalSince1970: Double(day * secondsPerDay))
    }

    static func day(at date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 / Double(secondsPerDay)).rounded(.down))
    }

    static func timeOfDay(_ date: Date, includeSeconds: Bool) -> Int64 {
        let seconds = Int64(date.timeIntervalSince1970.rounded(.down)) % secondsPerDay
        let positive = seconds < 0 ? seconds + secondsPerDay : seconds
        return includeSeconds ? positive : positive - positive % 60
    }

    static func dateText(_ day: Int64) -> String {
        let (year, month, day) = civilFromDays(day)
        let magnitude = String(abs(year))
        let padded = String(repeating: "0", count: max(0, 4 - magnitude.count)) + magnitude
        let sign = year < 0 ? "-" : year > 9999 ? "+" : ""
        return "\(sign)\(padded)-\(two(month))-\(two(day))"
    }

    static func timeText(_ seconds: Int64, includeSeconds: Bool) -> String {
        let time = "\(two(seconds / 3600)):\(two(seconds / 60 % 60))"
        return includeSeconds ? "\(time):\(two(seconds % 60))" : time
    }

    private static func two(_ number: Int64) -> String { number < 10 ? "0\(number)" : String(number) }

    // Howard Hinnant's civil calendar algorithms, in whole Gregorian days
    // relative to 1970-01-01 (howardhinnant.github.io/date_algorithms.html).
    static func daysFromCivil(_ year: Int64, _ month: Int64, _ day: Int64) -> Int64 {
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let shiftedMonth = month + (month > 2 ? -3 : 9)
        let dayOfYear = (153 * shiftedMonth + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    static func civilFromDays(_ days: Int64) -> (Int64, Int64, Int64) {
        let shifted = days + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let month = shiftedMonth + (shiftedMonth < 10 ? 3 : -9)
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        return (year, month, day)
    }
}

/// Reads and writes the values of a picker. An edit can have its turn when the
/// picker is out of sight, without a view.
@MainActor private struct PickerWords {
    let showsDate: Bool
    let showsSeconds: Bool

    var kind: String { showsDate ? "ui-date-picker" : "ui-time-picker" }

    func limits(_ attrs: [String: String]) -> (Int64, Int64) {
        let lower = limit(attrs["min"], default: PickerWire.firstDay, name: "min")
        return (lower, max(lower, limit(attrs["max"], default: PickerWire.lastDay, name: "max")))
    }

    func date(_ attrs: [String: String], _ value: String?) -> Date {
        let wanted = read(value, default: 0, name: "value")
        guard showsDate else { return anchoredTime(wanted) }
        let (lower, upper) = limits(attrs)
        return PickerWire.date(min(upper, max(lower, wanted)))
    }

    func anchoredTime(_ seconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(showsSeconds ? seconds : seconds - seconds % 60))
    }

    /// The value for the app. AppKit may keep the old time of day in a new date,
    /// or go to another day when a step passes midnight.
    func text(_ attrs: [String: String], _ date: Date) -> String {
        guard showsDate else {
            return PickerWire.timeText(PickerWire.timeOfDay(date, includeSeconds: showsSeconds), includeSeconds: true)
        }
        let (lower, upper) = limits(attrs)
        return PickerWire.dateText(min(upper, max(lower, PickerWire.day(at: date))))
    }

    private func read(_ word: String?, default fallback: Int64, name: String) -> Int64 {
        guard let word else { return fallback }
        guard let value = showsDate ? PickerWire.day(word) : PickerWire.seconds(word) else {
            fatal("\(kind): invalid \(name) \(Host.quote(word))")
        }
        return value
    }

    private func limit(_ word: String?, default fallback: Int64, name: String) -> Int64 {
        if word == "none" { return fallback }
        return min(PickerWire.lastDay, max(PickerWire.firstDay, read(word, default: fallback, name: name)))
    }
}

@MainActor
final class CivilPicker: NSDatePicker, TypedControl {
    override class var cellClass: AnyClass? {
        get { PickerCell.self }
        set { super.cellClass = newValue }
    }
    private(set) var showsDate = false
    private var showsSeconds: Bool { datePickerElements == .hourMinuteSecond }

    private var words: PickerWords { PickerWords(showsDate: showsDate, showsSeconds: showsSeconds) }
    private var isClock: Bool { !showsDate && datePickerStyle == .clockAndCalendar }

    /// What the app and the waiting edits gave, before the person's next edit.
    private var given = PickerWire.date(0)
    /// Whether the person types digits into a part of the field.
    private(set) var isTyping = false
    /// The person typed since AppKit last told of a value. It waits after a digit
    /// for the next one.
    private(set) var holdsTyped = false
    private(set) var isTelling = false

    override var acceptsFirstResponder: Bool { isClock ? isEnabled : super.acceptsFirstResponder }

    /// AppKit's graphical clock uses the calendar's arrow behavior. Give
    /// those keys time increments so its keyboard and dial edit the same value.
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard isClock, isEnabled, modifiers.isEmpty, let key = Host.keyName(event),
              let delta = clockIncrement(key) else {
            note(event)
            holdsTyped = isTyping && datePickerStyle != .clockAndCalendar
            super.keyDown(with: event)
            return
        }
        let day = PickerWire.secondsPerDay
        dateValue = words.anchoredTime((timeOfDay + delta + day) % day)
        _ = sendAction(action, to: target)
    }

    /// Arrow keys take a step, and any other key types.
    func note(_ key: NSEvent) { isTyping = Host.keyName(key)?.hasPrefix("Arrow") != true }

    func giveUp(at node: Node, to host: Host) { release() }

    /// AppKit tells of the number when the focus leaves, and keeps the part of the
    /// date that is selected for when it comes back.
    private func release() {
        guard holdsTyped, !isTelling, let window, window.firstResponder === self else { return }
        isTelling = true
        defer { isTelling = false }
        window.makeFirstResponder(nil)
        window.makeFirstResponder(self)
        holdsTyped = false
    }

    /// The page removes the picker. Its new value, if the person typed that.
    /// AppKit has no use for some keys, and then the picker shows what it did.
    func typedText(_ attrs: [String: String], _ value: String?, waits: Bool) -> String? {
        guard holdsTyped || waits && isTyping else { return nil }
        target = nil
        release()
        guard dateValue != given else { return waits ? value : nil }
        return edit()(attrs, value) ?? (waits ? value : nil)
    }

    override func mouseDown(with event: NSEvent) {
        isTyping = false
        super.mouseDown(with: event)
    }

    private func clockIncrement(_ key: String) -> Int64? {
        switch key {
        case "ArrowUp": 3600
        case "ArrowDown": -3600
        case "ArrowRight": 60
        case "ArrowLeft": -60
        case "PageUp" where showsSeconds: 1
        case "PageDown" where showsSeconds: -1
        default: nil
        }
    }

    static func make(showsDate: Bool) -> CivilPicker {
        let picker = CivilPicker(frame: .zero)
        picker.showsDate = showsDate
        picker.takeRegion()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = showsDate ? .yearMonthDay : .hourMinute
        // What `applyControlSize` gives. A new picker has another font object
        // of the same name and size, in which a date is wider.
        picker.font = .systemFont(ofSize: NSFont.systemFontSize)
        picker.applyValue([:], nil)
        return picker
    }

    /// Show the parts of a date or time in the order and calendar of the user's region.
    func takeRegion() {
        locale = Region.locale
        calendar = Region.locale.calendar
        timeZone = TimeZone(secondsFromGMT: 0)
    }

    func setStyle(_ word: String?) {
        switch word ?? "field-and-stepper" {
        case "field-and-stepper": datePickerStyle = .textFieldAndStepper
        case "field": datePickerStyle = .textField
        case "calendar" where showsDate, "clock" where !showsDate: datePickerStyle = .clockAndCalendar
        case let style: fatal("\(words.kind): invalid style \(Host.quote(style))")
        }
    }

    func setPrecision(_ word: String?) {
        switch word ?? "minutes" {
        case "minutes": datePickerElements = .hourMinute
        case "seconds": datePickerElements = .hourMinuteSecond
        case let precision: fatal("\(words.kind): invalid precision \(Host.quote(precision))")
        }
    }

    /// Show `value`. While edits wait, no limit stops the next one, because the
    /// app can still refuse them.
    func applyValue(_ attrs: [String: String], _ value: String?, waits: Bool = false) {
        if showsDate {
            let (lower, upper) = waits ? (PickerWire.firstDay, PickerWire.lastDay) : words.limits(attrs)
            let minimum = PickerWire.date(lower)
            let maximum = PickerWire.date(upper)
            // Preserve a valid native interval at each write, even for a jump
            // across the previous range in one attribute batch.
            if let maxDate, minimum > maxDate { self.maxDate = maximum }
            if minDate != minimum { minDate = minimum }
            if maxDate != maximum { maxDate = maximum }
        }
        given = words.date(attrs, value)
        if dateValue != given { dateValue = given }
    }

    func observation(fullTime: Bool = false) -> String {
        if showsDate { return PickerWire.dateText(PickerWire.day(at: dateValue)) }
        return PickerWire.timeText(timeOfDay, includeSeconds: showsSeconds || fullTime)
    }

    /// A spec gives a whole value at once.
    private var isEntered = false

    func enter(_ word: String) -> Bool {
        if showsDate {
            guard let day = PickerWire.day(word) else { return false }
            dateValue = min(max(PickerWire.date(day), minDate ?? PickerWire.date(PickerWire.firstDay)),
                            maxDate ?? PickerWire.date(PickerWire.lastDay))
        } else {
            guard let seconds = PickerWire.seconds(word) else { return false }
            dateValue = words.anchoredTime(seconds)
        }
        isEntered = true
        return true
    }

    /// What the person did, from the value that they saw. It is made to the
    /// value that the picker has at its turn, with nil if that changes nothing.
    func edit() -> @MainActor ([String: String], String?) -> String? {
        holdsTyped = false
        let from = given, to = dateValue, calendar = presentedCalendar, words = self.words
        // A calendar and a clock give a new value. A field changes one part.
        guard datePickerStyle != .clockAndCalendar, !isEntered else {
            isEntered = false
            return { attrs, _ in words.text(attrs, to) }
        }
        let units: [NSCalendar.Unit] = showsDate ? [.day, .month, .year] : [.hour, .minute, .second]
        if !isTyping {
            for unit in units {
                for amount in [1, -1] where calendar.date(byAdding: unit, value: amount, to: from) == to {
                    return { attrs, value in
                        let old = words.date(attrs, value)
                        let new = calendar.date(byAdding: unit, value: amount, to: old).map { words.text(attrs, $0) }
                        return new == words.text(attrs, old) ? nil : new
                    }
                }
            }
        }
        let old = Parts(from, in: calendar), new = Parts(to, in: calendar)
        return { attrs, value in
            var parts = Parts(words.date(attrs, value), in: calendar)
            if words.showsDate {
                if new.era != old.era { parts.era = new.era }
                if new.year != old.year { parts.year = new.year }
                if new.month != old.month { parts.month = new.month }
                // The last day of a shorter month is not what the person typed.
                let isShort = (new.month != old.month || new.year != old.year) && new.day < old.day && new.day == calendar.days(inMonthOf: to)
                let day = new.day != old.day && !isShort ? new.day : parts.day
                parts.day = 1
                guard let first = parts.date(in: calendar) else { return nil }
                parts.day = min(day, calendar.days(inMonthOf: first))
            } else {
                if new.hour != old.hour { parts.hour = new.hour }
                if new.minute != old.minute { parts.minute = new.minute }
                if new.second != old.second { parts.second = new.second }
            }
            return parts.date(in: calendar).map { words.text(attrs, $0) }
        }
    }

    private struct Parts {
        var era, year, month, day, hour, minute, second: Int

        init(_ date: Date, in calendar: NSCalendar) {
            func part(_ unit: NSCalendar.Unit) -> Int { calendar.component(unit, from: date) }
            (era, year, month, day) = (part(.era), part(.year), part(.month), part(.day))
            (hour, minute, second) = (part(.hour), part(.minute), part(.second))
        }

        func date(in calendar: NSCalendar) -> Date? {
            calendar.date(era: era, year: year, month: month, day: day, hour: hour, minute: minute, second: second, nanosecond: 0)
        }
    }

    /// The calendar whose parts the picker shows.
    private var presentedCalendar: NSCalendar {
        guard let calendar = (value(forKey: #keyPath(NSDatePicker.calendar)) as? NSCalendar)?.copy() as? NSCalendar, let utc = TimeZone(secondsFromGMT: 0) else {
            fatal("\(words.kind): there is no calendar")
        }
        calendar.timeZone = utc
        return calendar
    }

    private var timeOfDay: Int64 {
        PickerWire.timeOfDay(dateValue, includeSeconds: showsSeconds)
    }
}

private extension NSCalendar {
    func date(byAdding unit: Unit, value: Int, to date: Date) -> Date? { self.date(byAdding: unit, value: value, to: date, options: []) }
    func days(inMonthOf date: Date) -> Int { range(of: .day, in: .month, for: date).length }
}
