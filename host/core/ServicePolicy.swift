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

    static let authorities: [UInt16: Authority] = [
        1: .grant(.http, denied: .answer(HttpFailure.notGranted.payload)), 12: .grant(.http, denied: .answer(HttpFailure.notGranted.payload)),
        2: .free, 3: .free, 4: .free,
        8: .grant(.workers, denied: .stop),
        13: .free, 14: .free, 16: .free, 17: .free, 22: .free,
        19: .grant(.clipboard, denied: .answer([253])), 64: .grant(.clipboard, denied: .answer([253])),
        261: .grant(.clipboard, denied: .answer([253])),
        228: .grant(.openURLs, denied: .answer([253])), 229: .grant(.openFiles, denied: .answer([253])),
        230: .grant(.files, denied: .answer([253])),
        59: .grant(.files, denied: .answer([253])), 60: .grant(.files, denied: .answer([253])), 61: .free, 62: .free, 63: .free, 65: .grant(.files, denied: .answer([253])), 102: .free, 103: .free, 104: .free, 105: .free,
        184: .grant(.workers, denied: .stop), 185: .grant(.workers, denied: .stop),
        208: .grant(.notifications, denied: .answer([253])), 209: .grant(.notifications, denied: .answer([253])),
        210: .grant(.notifications, denied: .answer([253])), 211: .grant(.notifications, denied: .answer([253])),
        216: .grant(.print, denied: .answer([253])),
        202: .grant(.files, denied: .answer([253])), 203: .grant(.files, denied: .answer([253])), 204: .free,
        205: .grant(.files, denied: .answer([253])), 206: .grant(.files, denied: .answer([253])), 207: .grant(.files, denied: .answer([253])), 224: .free, 231: .free, 232: .free, 233: .free,
        340: .grant(.audio, denied: .stop), 341: .grant(.audio, denied: .stop),
        342: .grant(.audio, denied: .stop), 343: .grant(.audio, denied: .stop),
    ]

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
        switch kind {
        case 1: "HTTP request"
        case 12: "upload of a file"
        case 2, 17: "storage read"
        case 3: "timer"
        case 8: "worker job"
        case 13: "file digests"
        case 14: "file URL"
        case 202: "file for a drop"
        case 19: "copy of text"
        case 59: "choice of files"
        case 60: "choice of a folder"
        case 61: "file store"
        case 62: "stored file"
        case 63: "file removal"
        case 64: "copy of a picture"
        case 65: "file save"
        case 203: "preview of a file"
        case 204: "shipped file"
        case 205: "file to remember"
        case 206: "remembered file"
        case 207: "file to forget"
        case 185: "kept worker input"
        case 208: "notification permission"
        case 209: "question about notifications"
        case 210: "change of notifications"
        case 211: "list of notifications"
        case 216: "print"
        case 228: "URL to open"
        case 229: "file to open"
        case 230: "files to show in Finder"
        case 261: "copy of files"
        default: "request kind \(Int(kind))"
        }
    }

    package static func check(kind: UInt16, grants: GrantTable) -> Decision {
        switch authorities[kind] {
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
