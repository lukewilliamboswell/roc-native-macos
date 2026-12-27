import Foundation

/// How the user's region writes dates, times and numbers.
package enum Region {
    /// The region of a spec, which `(set-region …)` changes as a person does in System Settings.
    @MainActor private static var specLocale = Locale(identifier: "en_US")

    /// False when macOS doesn't know the name. `en-DE` is English as Germany writes dates.
    @MainActor package static func setSpec(_ name: String) -> Bool {
        let identifier = name.replacingOccurrences(of: "-", with: "_")
        // macOS formats every language in every region, and lists only the usual pairs.
        let known = Locale.availableIdentifiers, parts = identifier.split(separator: "_").map(String.init)
        guard known.contains(identifier)
                || parts.count == 2 && known.contains(parts[0]) && known.contains(where: { $0.hasSuffix("_" + parts[1]) }) else { return false }
        specLocale = Locale(identifier: identifier)
        return true
    }

    /// With the user's own choices, such as a clock of 24 hours.
    @MainActor package static var locale: Locale { Settings.current.usesSpecRegion ? specLocale : .current }

    /// The body of boot section 5 (`Format.Conventions`).
    package static func bytes(_ locale: Locale) -> [UInt8] {
        let numbers = NumberFormatter()
        numbers.locale = locale
        numbers.numberStyle = .decimal
        let dates = DateFormatter()
        dates.locale = locale
        dates.calendar = Calendar(identifier: .gregorian)
        dates.dateStyle = .medium
        dates.timeStyle = .none
        let date = dates.dateFormat ?? ""
        dates.dateStyle = .none
        dates.timeStyle = .short
        let time = dates.dateFormat ?? ""

        var bytes: [UInt8] = []
        for digit in 0...9 { Wire.putStr(&bytes, numbers.string(from: digit as NSNumber) ?? String(digit)) }
        for sign in [numbers.decimalSeparator, numbers.groupingSeparator, numbers.minusSign] { Wire.putStr(&bytes, sign ?? "") }
        let last = numbers.usesGroupingSeparator ? numbers.groupingSize : 0
        for size in [last, numbers.secondaryGroupingSize, numbers.minimumGroupingDigits] { bytes.append(UInt8(clamping: size)) }
        for pattern in [date, time] { Wire.putStr(&bytes, pattern) }
        let months = dates.shortMonthSymbols ?? []
        for month in 0..<12 { Wire.putStr(&bytes, months.indices.contains(month) ? months[month] : "") }
        for half in [dates.amSymbol, dates.pmSymbol] { Wire.putStr(&bytes, half ?? "") }
        return bytes
    }
}
