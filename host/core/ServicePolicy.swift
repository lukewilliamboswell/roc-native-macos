enum Authority: Equatable {
    case free
    case grant(Feature, denied: Denial)
}

enum Denial: Equatable {
    /// The first byte is the result tag. The rest is its payload.
    case answer([UInt8])
    case stop
}

/// Policy is complete even when the corresponding handler is absent from the binary.
package enum ServicePolicy {
    package enum Decision: Equatable {
        case run
        case deny([UInt8])
        case stop
        case unknown
    }

    private struct Entry {
        let name: String
        let authority: Authority
    }

    private static let entries: [UInt16: Entry] = [
        1: Entry(name: "HTTP request", authority: .grant(.http, denied: .answer(HttpFailure.notGranted.payload))),
        2: Entry(name: "storage read", authority: .free),
        3: Entry(name: "timer", authority: .free),
        4: Entry(name: "repeating timer", authority: .free),
        8: Entry(name: "worker job", authority: .grant(.workers, denied: .stop)),
        12: Entry(name: "upload of a file", authority: .grant(.http, denied: .answer(HttpFailure.notGranted.payload))),
        13: Entry(name: "file digests", authority: .free),
        14: Entry(name: "file URL", authority: .free),
        16: Entry(name: "media query changes", authority: .free),
        17: Entry(name: "storage read", authority: .free),
        19: Entry(name: "copy of text", authority: .grant(.clipboard, denied: .answer([253]))),
        22: Entry(name: "environment snapshot", authority: .free),
        59: Entry(name: "choice of files", authority: .grant(.files, denied: .answer([253]))),
        60: Entry(name: "choice of a folder", authority: .grant(.files, denied: .answer([253]))),
        61: Entry(name: "file store", authority: .free),
        62: Entry(name: "stored file", authority: .free),
        63: Entry(name: "file removal", authority: .free),
        64: Entry(name: "copy of a picture", authority: .grant(.clipboard, denied: .answer([253]))),
        65: Entry(name: "file save", authority: .grant(.files, denied: .answer([253]))),
        102: Entry(name: "local storage write", authority: .free),
        103: Entry(name: "local storage removal", authority: .free),
        104: Entry(name: "session storage write", authority: .free),
        105: Entry(name: "session storage removal", authority: .free),
        184: Entry(name: "streaming worker job", authority: .grant(.workers, denied: .stop)),
        185: Entry(name: "kept worker input", authority: .grant(.workers, denied: .stop)),
        202: Entry(name: "file for a drop", authority: .grant(.files, denied: .answer([253]))),
        203: Entry(name: "preview of a file", authority: .grant(.files, denied: .answer([253]))),
        204: Entry(name: "shipped file", authority: .free),
        205: Entry(name: "file to remember", authority: .grant(.files, denied: .answer([253]))),
        206: Entry(name: "remembered file", authority: .grant(.files, denied: .answer([253]))),
        207: Entry(name: "file to forget", authority: .grant(.files, denied: .answer([253]))),
        208: Entry(name: "notification permission", authority: .grant(.notifications, denied: .answer([253]))),
        209: Entry(name: "question about notifications", authority: .grant(.notifications, denied: .answer([253]))),
        210: Entry(name: "change of notifications", authority: .grant(.notifications, denied: .answer([253]))),
        211: Entry(name: "list of notifications", authority: .grant(.notifications, denied: .answer([253]))),
        216: Entry(name: "print", authority: .grant(.print, denied: .answer([253]))),
        224: Entry(name: "app events", authority: .free),
        228: Entry(name: "URL to open", authority: .grant(.openURLs, denied: .answer([253]))),
        229: Entry(name: "file to open", authority: .grant(.openFiles, denied: .answer([253]))),
        230: Entry(name: "files to show in Finder", authority: .grant(.files, denied: .answer([253]))),
        231: Entry(name: "cancel quit", authority: .free),
        232: Entry(name: "quit", authority: .free),
        233: Entry(name: "continue quit", authority: .free),
        261: Entry(name: "copy of files", authority: .grant(.clipboard, denied: .answer([253]))),
        340: Entry(name: "audio playback command", authority: .grant(.audio, denied: .stop)),
        341: Entry(name: "audio events", authority: .grant(.audio, denied: .stop)),
        342: Entry(name: "audio status", authority: .grant(.audio, denied: .stop)),
        343: Entry(name: "audio analysis", authority: .grant(.audio, denied: .stop)),
    ]

    static let authorities: [UInt16: Authority] = entries.mapValues(\.authority)

    package static let specFeatures: [String: Feature] = [
        "stub-http": .http, "fail-http": .http, "http-progress": .http,
        "open-files": .files, "close-quick-look": .files,
        "pool": .workers, "workers": .workers,
        "database": .sqlite, "database-pages": .sqlite,
        "notifications": .notifications, "answer-notifications": .notifications, "posted-notification": .notifications,
        "click-notification": .notifications, "observe-notifications": .notifications,
        "print-to-pdf": .print, "cancel-print": .print, "fail-print": .print, "observe-printed": .print,
        "audio-clock": .audio, "render": .audio, "require-av-timing": .audio, "mark-av-timing": .audio,
        "av-timing": .audio, "stall-analysis": .audio, "audio-status": .audio, "tone": .audio,
        "snapshot": .audio, "history": .audio, "eq": .audio, "sources": .audio,
    ]

    /// What a sentence for the developer calls a request.
    package static func name(of kind: UInt16) -> String {
        entries[kind]?.name ?? "request kind \(Int(kind))"
    }

    package static func check(kind: UInt16, grants: GrantTable) -> Decision {
        switch entries[kind]?.authority {
        case nil: return .unknown
        case .free: return .run
        case .grant(let feature, let denied):
            if grants.contains(feature) { return .run }
            switch denied {
            case .answer(let payload): return .deny(payload)
            case .stop: return .stop
            }
        }
    }
}
