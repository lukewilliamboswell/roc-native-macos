// Parse the one recorder setting before starting any page or worker.
extension Settings {
    struct Observation: Sendable, Equatable {
        enum Detail: String, Sendable { case summary, standard }

        var detail: Detail = .standard
        var lossless = false
        var maxMiB: Int64 = 2048
        var destination: String?
    }

    struct InvalidObservation: Error {
        let message = "Use ROC_HOST_OBSERVE or --host-observe with 1 or a comma-separated list of summary or standard, lossless, max=1 through 1048576 and a final to=PATH, each at most once."
    }

    /// The flag takes precedence over the environment, even if that value
    /// was invalid. Strip only recorder switches from the host arguments.
    static func observation(environment: [String: String], arguments: [String]) throws
        -> (options: Observation?, arguments: [String]) {
        var option: String?
        var rest: [String] = []
        for arg in arguments {
            if arg == "--host-observe" || arg.hasPrefix("--host-observe=") {
                guard option == nil else { throw InvalidObservation() }
                option = arg == "--host-observe" ? "1" : String(arg.dropFirst("--host-observe=".count))
                guard option != "" else { throw InvalidObservation() }
            } else {
                rest.append(arg)
            }
        }
        let text = option ?? environment["ROC_HOST_OBSERVE"] ?? ""
        guard !text.isEmpty else { return (nil, rest) }
        var result = Observation()
        if text == "1" { return (result, rest) }
        var detailSet = false
        var limitSet = false
        var tail = text[...]
        while true {
            // A path can contain commas, including a trailing one.
            if tail.hasPrefix("to=") {
                let path = String(tail.dropFirst(3))
                guard !path.isEmpty, !path.utf8.contains(0) else { throw InvalidObservation() }
                result.destination = path
                break
            }
            let comma = tail.firstIndex(of: ",")
            let word = tail[..<(comma ?? tail.endIndex)]
            if let level = Observation.Detail(rawValue: String(word)), !detailSet {
                result.detail = level
                detailSet = true
            } else if word == "lossless", !result.lossless {
                result.lossless = true
            } else if word.hasPrefix("max="), !limitSet {
                let digits = word.dropFirst(4)
                guard digits.utf8.allSatisfy({ (48...57).contains($0) }),
                      let limit = Int64(digits), (1...1_048_576).contains(limit) else { throw InvalidObservation() }
                result.maxMiB = limit
                limitSet = true
            } else {
                throw InvalidObservation()
            }
            guard let comma else { break }
            tail = tail[tail.index(after: comma)...]
        }
        return (result, rest)
    }
}
