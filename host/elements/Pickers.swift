import AppKit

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

@MainActor
final class CivilPicker: NSDatePicker {
    private(set) var showsDate = false
    private var showsSeconds: Bool { datePickerElements == .hourMinuteSecond }

    private var isClock: Bool { !showsDate && datePickerStyle == .clockAndCalendar }

    override var acceptsFirstResponder: Bool { isClock ? isEnabled : super.acceptsFirstResponder }

    /// AppKit's graphical clock uses the calendar's arrow behavior. Give
    /// those keys time increments so its keyboard and dial edit the same value.
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard isClock, isEnabled, modifiers.isEmpty, let key = Host.keyName(event),
              let delta = clockIncrement(key) else {
            super.keyDown(with: event)
            return
        }
        let day = PickerWire.secondsPerDay
        dateValue = anchoredTime((timeOfDay + delta + day) % day)
        _ = sendAction(action, to: target)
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

    func usesPlainKey(_ key: String) -> Bool {
        if isClock { return clockIncrement(key) != nil }
        if ["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown"].contains(key) { return true }
        return datePickerStyle != .clockAndCalendar
            && key.utf8.count == 1 && key.utf8.contains(where: { (48...57).contains($0) })
    }

    static func make(showsDate: Bool) -> CivilPicker {
        let picker = CivilPicker(frame: .zero)
        picker.showsDate = showsDate
        picker.timeZone = TimeZone(secondsFromGMT: 0)
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = showsDate ? .yearMonthDay : .hourMinute
        picker.applyValue([:])
        return picker
    }

    func setStyle(_ word: String?) {
        switch word ?? "field-and-stepper" {
        case "field-and-stepper": datePickerStyle = .textFieldAndStepper
        case "field": datePickerStyle = .textField
        case "calendar" where showsDate, "clock" where !showsDate: datePickerStyle = .clockAndCalendar
        case let style: fatal("\(kind): invalid style \(Host.quote(style))")
        }
    }

    func setPrecision(_ word: String?) {
        switch word ?? "minutes" {
        case "minutes": datePickerElements = .hourMinute
        case "seconds": datePickerElements = .hourMinuteSecond
        case let precision: fatal("\(kind): invalid precision \(Host.quote(precision))")
        }
    }

    func applyValue(_ attrs: [String: String]) {
        let value: Date
        if showsDate {
            let lower = limit(attrs["min"], default: PickerWire.firstDay, name: "min")
            let upper = max(lower, limit(attrs["max"], default: PickerWire.lastDay, name: "max"))
            let minimum = PickerWire.date(lower)
            let maximum = PickerWire.date(upper)
            // Preserve a valid native interval at each write, even for a jump
            // across the previous range in one attribute batch.
            if let maxDate, minimum > maxDate { self.maxDate = maximum }
            if minDate != minimum { minDate = minimum }
            if maxDate != maximum { maxDate = maximum }
            let wanted = read(attrs["value"], default: 0, name: "value")
            value = PickerWire.date(min(upper, max(lower, wanted)))
        } else {
            value = anchoredTime(read(attrs["value"], default: 0, name: "value"))
        }
        if dateValue != value { dateValue = value }
    }

    func observation(fullTime: Bool = false) -> String {
        if showsDate { return PickerWire.dateText(PickerWire.day(at: dateValue)) }
        return PickerWire.timeText(timeOfDay, includeSeconds: showsSeconds || fullTime)
    }

    func enter(_ word: String) -> Bool {
        if showsDate {
            guard let day = PickerWire.day(word) else { return false }
            dateValue = min(max(PickerWire.date(day), minDate ?? PickerWire.date(PickerWire.firstDay)),
                            maxDate ?? PickerWire.date(PickerWire.lastDay))
        } else {
            guard let seconds = PickerWire.seconds(word) else { return false }
            dateValue = anchoredTime(seconds)
        }
        return true
    }

    /// AppKit may retain the previous time of day in a date selection or
    /// advance its hidden day when the user steps over midnight.
    func change(_ attrs: [String: String]) -> String? {
        let payload: String
        if showsDate {
            let picked = PickerWire.day(at: dateValue)
            let lower = minDate.map(PickerWire.day(at:)) ?? PickerWire.firstDay
            let upper = maxDate.map(PickerWire.day(at:)) ?? PickerWire.lastDay
            payload = PickerWire.dateText(min(upper, max(lower, picked)))
        } else {
            payload = PickerWire.timeText(timeOfDay, includeSeconds: true)
        }
        applyValue(attrs)
        return isEnabled ? payload : nil
    }

    private var kind: String { showsDate ? "ui-date-picker" : "ui-time-picker" }

    private var timeOfDay: Int64 {
        PickerWire.timeOfDay(dateValue, includeSeconds: showsSeconds)
    }

    private func anchoredTime(_ seconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(showsSeconds ? seconds : seconds - seconds % 60))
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

extension Host {
    @objc func pickerChanged(_ sender: CivilPicker) {
        guard let node = byView[ObjectIdentifier(sender)],
              !turnQueue.applying, let payload = sender.change(node.attrs) else { return }
        dispatch("change", at: node, text: payload)
    }
}
