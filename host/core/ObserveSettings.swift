// Parse the one recorder setting before starting any page or worker.
extension Settings {
    package struct Observation: Sendable, Equatable {
        package enum Detail: String, Sendable { case summary, standard, full }

        package var detail: Detail = .standard
        package var lossless = false
        package var maxMiB: Int64 = 2048
        package var destination: String?
        package var sampleRate: UInt32 = 64
        var detailBuffer: UInt32?
        package var signposts = false
        package var sentry = false
        package var noFile = false

        package var detailBufferMiB: Int { detailBuffer.map(Int.init) ?? (detail == .full ? 256 : 16) }
    }

    package struct InvalidObservation: Error {
        package let message = "Use ROC_HOST_OBSERVE or --host-observe with 1 or a comma-separated list of summary, standard or full, signposts, sentry, lossless, max=1 through 1048576, sample=1 through 1000000, buffer=1 through 4096 and a final to=PATH, each at most once, or combine to=none with sentry or signposts and omit lossless and max=N."

        package init() {}
    }

    /// The flag takes precedence over the environment, even if that value
    /// was invalid. Strip only recorder switches from the host arguments.
    package static func observation(environment: [String: String], arguments: [String]) throws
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
        var sampleSet = false
        // The delimiter and prefix are ASCII; the path may start with a combining mark.
        var tail = Array(text.utf8)[...]
        while true {
            // A path can contain commas, including a trailing one.
            if tail.starts(with: "to=".utf8) {
                let path = String(decoding: tail.dropFirst(3), as: UTF8.self)
                guard !path.isEmpty, !path.utf8.contains(0) else { throw InvalidObservation() }
                if path == "none" {
                    guard result.signposts || result.sentry, !result.lossless, !limitSet else { throw InvalidObservation() }
                    result.noFile = true
                } else {
                    result.destination = path
                }
                break
            }
            let comma = tail.firstIndex(of: 44)
            let word = String(decoding: tail[..<(comma ?? tail.endIndex)], as: UTF8.self)
            if let level = Observation.Detail(rawValue: word), !detailSet {
                result.detail = level
                detailSet = true
            } else if word == "sentry", !result.sentry {
                result.sentry = true
            } else if word == "signposts", !result.signposts {
                result.signposts = true
            } else if word == "lossless", !result.lossless {
                result.lossless = true
            } else if word.hasPrefix("max="), !limitSet {
                result.maxMiB = Int64(try observationNumber(word.dropFirst(4), max: 1_048_576))
                limitSet = true
            } else if word.hasPrefix("sample="), !sampleSet {
                result.sampleRate = try observationNumber(word.dropFirst(7), max: 1_000_000)
                sampleSet = true
            } else if word.hasPrefix("buffer="), result.detailBuffer == nil {
                result.detailBuffer = try observationNumber(word.dropFirst(7), max: 4096)
            } else {
                throw InvalidObservation()
            }
            guard let comma else { break }
            tail = tail[tail.index(after: comma)...]
        }
        return (result, rest)
    }

    private static func observationNumber(_ digits: Substring, max: UInt32) throws -> UInt32 {
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = UInt32(digits), (1...max).contains(value) else { throw InvalidObservation() }
        return value
    }
}
