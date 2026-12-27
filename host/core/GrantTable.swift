import Foundation

package enum Feature: Hashable, Sendable {
    case http
    case workers
    case audio
    case sqlite
    case tcp
    case cmd
    case files
    case clipboard
    case notifications
    case openURLs
    case openFiles
    case print

    /// The wire IDs start at 1 and follow this order.
    static let allCases: [Feature] = [.http, .workers, .audio, .sqlite, .tcp, .cmd, .files, .clipboard, .notifications, .openURLs, .openFiles, .print]

    init?(wireID: UInt8) {
        guard wireID >= 1, wireID <= Self.allCases.count else { return nil }
        self = Self.allCases[Int(wireID) - 1]
    }

    package var grantName: String {
        switch self {
        case .http: return "Grants.http"
        case .workers: return "Grants.workers"
        case .audio: return "Grants.audio"
        case .sqlite: return "Grants.sqlite"
        case .tcp: return "Grants.tcp"
        case .cmd: return "Grants.cmd"
        case .files: return "Grants.files"
        case .clipboard: return "Grants.clipboard"
        case .notifications: return "Grants.notifications"
        case .openURLs: return "Grants.open_urls"
        case .openFiles: return "Grants.open_files"
        case .print: return "Grants.print"
        }
    }

    /// Whether every app has the feature's service, so that nothing registers it.
    var isInCore: Bool { [.files, .clipboard, .openURLs, .openFiles, .print].contains(self) }
}

/// The App Sandbox that `macos.json` asks for, compared with the grants before the app
/// starts, because macOS refuses what the entitlements lack without a reason.
package struct Sandbox: Equatable, Sendable {
    private static let entitled: [(name: String, feature: Feature)] = [("http", .http), ("tcp", .tcp), ("files", .files), ("print", .print)]

    private let listed: [Feature]
    /// Whether the bundle was signed into the sandbox, as a package is.
    private let signed: Bool

    /// Whether this process runs in the sandbox. One whose signature lost it doesn't start.
    package static var isActive: Bool {
        let info = Bundle.main.infoDictionary
        return info?["RocSandbox"] != nil && info?["RocSandboxSigned"] != nil
    }

    /// The list in a bundle's `Info.plist`, or nil when the app asks for no sandbox.
    init?(infoDictionary: [String: Any]?) throws {
        guard let value = infoDictionary?["RocSandbox"] else { return nil }
        guard let names = value as? [String] else { throw GrantProblem("RocSandbox in Info.plist is not a list of names") }
        try self.init(names: names, signed: infoDictionary?["RocSandboxSigned"] != nil)
    }

    private init(names: [String], signed: Bool) throws {
        listed = try names.map { name in
            guard let feature = Self.entitled.first(where: { $0.name == name })?.feature else {
                throw GrantProblem("the sandbox lists \"\(name)\", which no entitlement allows")
            }
            return feature
        }
        self.signed = signed
    }

    /// `support` is the Application Support folder, which macOS puts in the app's container.
    func check(_ grants: GrantTable, support: String) throws {
        if grants.contains(.cmd) {
            throw GrantProblem("Grants.cmd does not work in the App Sandbox, where a program that the app starts has the app's own limits: remove the grant, or remove \"sandbox\" from macos.json")
        }
        for (name, feature) in Self.entitled {
            switch (grants.contains(feature), listed.contains(feature)) {
            case (true, false):
                throw GrantProblem("the app has \(feature.grantName), and \"sandbox\" in macos.json does not list \"\(name)\", so macOS would refuse it: add \"\(name)\" there, or remove the grant")
            case (false, true):
                throw GrantProblem("\"sandbox\" in macos.json lists \"\(name)\", and the app does not have \(feature.grantName): remove \"\(name)\" there, or add the grant")
            default: break
            }
        }
        let folders = support.split(separator: "/")
        let contained = zip(folders, folders.dropFirst()).contains { $0 == "Library" && $1 == "Containers" }
        if signed && !contained {
            throw GrantProblem("the app was packaged for the App Sandbox and runs outside it, because its signature no longer asks for the sandbox: package it again")
        }
    }
}

struct GrantProblem: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

package struct GrantTable: Equatable, Sendable {
    private let features: [Feature]
    private let origins: [HttpOrigin]
    private let endpoints: [TcpEndpoint]
    private let programs: [String]
    private let schemes: [String]

    package static let empty = GrantTable(features: [], origins: [], endpoints: [], programs: [], schemes: [])
    private static let malformed = GrantProblem("the engine returned a malformed grant table")

    package func contains(_ feature: Feature) -> Bool { features.contains(feature) }

    package func validateWorkerDeclarations(present: Bool) throws {
        if present && !contains(.workers) {
            throw GrantProblem("the app declares worker tasks, which need Grants.workers in its grants")
        }
    }

    /// Compare the grants with what `macos.json` says, in the `Info.plist` of a bundle or
    /// in `ROC_INFO_PLIST` or a spec's input. macOS holds an app to both, so a difference
    /// would fail for a person later without a reason.
    package func check(infoDictionary: [String: Any]?, support: String) throws {
        guard let infoDictionary else { return }
        try Sandbox(infoDictionary: infoDictionary)?.check(self, support: support)
        let transport = infoDictionary["NSAppTransportSecurity"] as? [String: Any]
        // The tool never writes this, but someone can make a bundle by hand.
        if transport?["NSAllowsArbitraryLoads"] as? Bool == true { return }
        let exceptions = transport?["NSExceptionDomains"] as? [String: Any]
        for origin in origins where !origin.secure && origin.needsException {
            let exception = exceptions?[origin.host] as? [String: Any]
            guard exception?["NSExceptionAllowsInsecureHTTPLoads"] as? Bool == true else {
                throw GrantProblem("Grants.http lists http://\(origin.host), which macOS refuses in an app bundle. Add \"\(origin.host)\" to insecure_http_hosts in macos.json.")
            }
        }
    }

    /// The JSON of `ROC_INFO_PLIST` and of a spec's `info-plist`.
    package static func info(json: String) throws -> [String: Any] {
        guard let info = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw GrantProblem("what the tool read in macos.json did not arrive as a JSON object: \(json)")
        }
        return info
    }

    /// A granted host that is surely on the local network, where macOS asks the person first.
    package var localNetworkHost: String? {
        let named = endpoints.compactMap { if case .exact(let host, _) = $0 { host } else { nil } }
        return (origins.map(\.host) + named).first { host in
            let parts = host.split(separator: ".")
            guard HttpOrigin.isAddress(host), let second = Int(parts[1]) else { return host.hasSuffix(".local") }
            switch parts[0] {
            case "10": return true
            case "172": return (16...31).contains(second)
            case "192": return second == 168
            case "169": return second == 254
            default: return false
            }
        }
    }

    /// Validate the same URL passed to the transport. The original spelling
    /// also matters when Foundation normalizes an authority while parsing.
    package func admits(url: URL, source: String? = nil) -> Bool {
        guard let origin = HttpOrigin(url), origins.contains(origin) else { return false }
        guard let source else { return true }
        return HttpOrigin.authority(in: source) == origin
    }

    /// Whether a job may connect. `HostName` in the platform wrote the host as it
    /// writes the grant's.
    package func admits(host: String, port: UInt16) -> Bool {
        endpoints.contains { endpoint in
            switch endpoint {
            case .exact(let granted, let number): granted == host && number == port
            case .anyHost(let number): number == port
            case .any: true
            }
        }
    }

    /// Whether a job may start the program at this path. Another spelling of a path in
    /// the list, such as one with `..`, is another path.
    package func admits(program: String) -> Bool { programs.contains { $0.utf8.elementsEqual(program.utf8) } }

    /// Whether the app may open a URL with this scheme in another app.
    package func admits(scheme: String) -> Bool { schemes.contains(scheme.lowercased()) }

    package enum RedirectDecision: Equatable {
        case follow
        case returnResponse
        case deny
    }

    package func redirect(from initial: URL, to target: URL?) -> RedirectDecision {
        guard let target, let destination = HttpOrigin(target), origins.contains(destination) else { return .deny }
        return destination == HttpOrigin(initial) ? .follow : .returnResponse
    }

    /// roc_engine_grants prefixes its result with 0 (table) or 1 (UTF-8 problem).
    static func decode(_ bytes: [UInt8]) throws -> GrantTable {
        var input = GrantReader(bytes: bytes[...])
        switch try input.byte() {
        case 0: break
        case 1:
            guard let problem = String(bytes: input.bytes, encoding: .utf8),
                  !problem.isEmpty, !problem.utf8.contains(0), !problem.utf8.contains(10), !problem.utf8.contains(13) else {
                throw malformed
            }
            throw GrantProblem(problem)
        default: throw malformed
        }

        let count = try input.length()
        guard count <= Feature.allCases.count else { throw malformed }
        var features: [Feature] = []
        var origins: [HttpOrigin] = []
        var endpoints: [TcpEndpoint] = []
        var programs: [String] = []
        var schemes: [String] = []
        var previous: UInt8 = 0
        for _ in 0..<count {
            let id = try input.byte()
            guard id > previous, let feature = Feature(wireID: id) else { throw malformed }
            previous = id
            features.append(feature)
            let length = try input.length()
            var body = GrantReader(bytes: try input.take(length))
            if feature == .http { origins = try body.httpOrigins() }
            if feature == .tcp { endpoints = try body.tcpEndpoints() }
            if feature == .cmd { programs = try body.programs() }
            if feature == .openURLs { schemes = try body.schemes() }
            guard body.bytes.isEmpty else { throw malformed }
        }
        guard input.bytes.isEmpty else { throw malformed }
        return GrantTable(features: features, origins: origins, endpoints: endpoints, programs: programs, schemes: schemes)
    }

    private struct GrantReader {
        var bytes: ArraySlice<UInt8>

        mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count <= bytes.count else { throw malformed }
            let prefix = bytes.prefix(count)
            bytes = bytes.dropFirst(count)
            return prefix
        }

        mutating func byte() throws -> UInt8 {
            guard let first = bytes.first else { throw malformed }
            bytes = bytes.dropFirst()
            return first
        }

        mutating func length() throws -> Int {
            var number = 0
            for shift in 0..<4 { number |= Int(try byte()) << (shift * 8) }
            return number
        }

        mutating func tcpEndpoints() throws -> [TcpEndpoint] {
            let count = try length()
            guard count <= 64 else { throw malformed }
            return try (0..<count).map { _ in
                let form = try byte(), hostLength = try length()
                guard hostLength <= 253 else { throw malformed }
                let host = String(decoding: try take(hostLength), as: UTF8.self)
                let port = UInt16(try byte()) | UInt16(try byte()) << 8
                switch form {
                case 0 where port != 0 && (host.utf8.contains(UInt8(ascii: ":")) || HttpOrigin.canonicalHost(host) == host): return .exact(host, port)
                case 1 where port != 0 && host.isEmpty: return .anyHost(port)
                case 2 where port == 0 && host.isEmpty: return .any
                default: throw malformed
                }
            }
        }

        mutating func programs() throws -> [String] {
            let count = try length()
            guard count <= 64 else { throw malformed }
            return try (0..<count).map { _ in
                let path = try take(try length())
                guard path.first == UInt8(ascii: "/"), !path.contains(0) else { throw malformed }
                return String(decoding: path, as: UTF8.self)
            }
        }

        /// The platform seals each in lowercase and refuses `file`.
        mutating func schemes() throws -> [String] {
            let count = try length()
            guard count <= 64 else { throw malformed }
            return try (0..<count).map { _ in
                let scheme = String(decoding: try take(try length()), as: UTF8.self)
                guard !scheme.isEmpty, scheme == scheme.lowercased(), scheme != "file" else { throw malformed }
                return scheme
            }
        }

        mutating func httpOrigins() throws -> [HttpOrigin] {
            let count = try length()
            guard count <= 64 else { throw malformed }
            var origins: [HttpOrigin] = []
            var previous: HttpOrigin?
            for _ in 0..<count {
                let secure = try byte()
                let hostLength = try length()
                guard secure <= 1, (1...253).contains(hostLength) else { throw malformed }
                let host = String(decoding: try take(hostLength), as: UTF8.self)
                let port = UInt16(try byte()) | UInt16(try byte()) << 8
                guard HttpOrigin.canonicalHost(host) == host, port != 0 else { throw malformed }
                let origin = HttpOrigin(secure: secure == 1, host: host, port: port)
                if let previous, !previous.precedes(origin) { throw malformed }
                previous = origin
                origins.append(origin)
            }
            return origins
        }
    }
}

private enum TcpEndpoint: Equatable, Sendable {
    case exact(String, UInt16), anyHost(UInt16), any
}

private struct HttpOrigin: Equatable, Sendable {
    let secure: Bool
    let host: String
    let port: UInt16

    init(secure: Bool, host: String, port: UInt16) {
        self.secure = secure
        self.host = host
        self.port = port
    }

    init?(_ url: URL) {
        let ns = url as NSURL
        guard ns.user == nil, ns.password == nil,
              let absolute = ns.absoluteString,
              let origin = Self.authority(in: absolute),
              let scheme = ns.scheme, Self.secureScheme(Array(scheme.utf8)[...]) == origin.secure,
              let host = ns.host, Self.canonicalHost(host) == origin.host,
              (ns.port?.intValue ?? Self.defaultPort(secure: origin.secure)) == Int(origin.port) else { return nil }
        self = origin
    }

    /// Whether macOS refuses plain HTTP to this host in a bundle that has no exception for it.
    /// It lets names of one label, `.local` names and this Mac through. Where that is not
    /// certain the answer is no, because an app that works must not stop.
    var needsException: Bool {
        guard host.utf8.contains(46) else { return false }
        return Self.isAddress(host) ? !host.hasPrefix("127.") : ![".local", ".localhost"].contains { host.hasSuffix($0) }
    }

    /// A canonical host whose last label is a number is an IPv4 address of four parts.
    static func isAddress(_ host: String) -> Bool {
        host.utf8.split(separator: 46).last?.allSatisfy(isDigit) == true
    }

    func precedes(_ other: Self) -> Bool {
        if secure != other.secure { return !secure }
        if host != other.host { return host < other.host }
        return port < other.port
    }

    /// Paths, query strings and fragments never participate in an origin.
    static func authority(in source: String) -> Self? {
        let bytes = Array(source.utf8)
        guard let colon = bytes.firstIndex(of: 58), let secure = secureScheme(bytes[..<colon]) else { return nil }
        let rest = bytes[colon...].dropFirst()
        guard rest.starts(with: [47, 47]) else { return nil }
        let authority = rest.dropFirst(2).prefix { $0 != 47 && $0 != 63 && $0 != 35 }
        let portColon = authority.firstIndex(of: 58) ?? authority.endIndex
        let hostText = String(decoding: authority[..<portColon], as: UTF8.self)
        guard let host = canonicalHost(hostText) else { return nil }
        let port: UInt16
        if portColon == authority.endIndex {
            port = UInt16(defaultPort(secure: secure))
        } else {
            guard let number = decimal(authority[portColon...].dropFirst()), number > 0 else { return nil }
            port = number
        }
        return Self(secure: secure, host: host, port: port)
    }

    static func canonicalHost(_ host: String) -> String? {
        let bytes = Array(host.utf8)
        let name = bytes.last == 46 ? bytes.dropLast() : bytes[...]
        guard (1...253).contains(name.count) else { return nil }
        let labels = name.split(separator: 46, omittingEmptySubsequences: false)
        guard let last = labels.last, !last.isEmpty else { return nil }
        if last.allSatisfy(isDigit) {
            guard bytes.last != 46, labels.count == 4,
                  labels.allSatisfy({ (decimal($0) ?? 256) < 256 }) else { return nil }
        } else {
            // A hexadecimal IPv4 component can also be interpreted numerically.
            guard !isHexComponent(last), labels.allSatisfy({ label in
                label.count <= 63 && label.first.map(isAlphanumeric) == true && label.last.map(isAlphanumeric) == true
                    && label.allSatisfy { isAlphanumeric($0) || $0 == 45 }
            }) else { return nil }
        }
        return String(decoding: name.map(asciiLower), as: UTF8.self)
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }
    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        isDigit(byte) || (97...122).contains(asciiLower(byte))
    }
    private static func asciiLower(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }

    private static func isHexComponent(_ bytes: ArraySlice<UInt8>) -> Bool {
        let lower = bytes.map(asciiLower)
        return lower.starts(with: [48, 120])
            && lower.dropFirst(2).allSatisfy { isDigit($0) || (97...102).contains($0) }
    }

    private static func secureScheme(_ bytes: ArraySlice<UInt8>) -> Bool? {
        switch bytes.map(asciiLower) {
        case [104, 116, 116, 112]: return false
        case [104, 116, 116, 112, 115]: return true
        default: return nil
        }
    }

    private static func defaultPort(secure: Bool) -> Int { secure ? 443 : 80 }

    private static func decimal(_ bytes: ArraySlice<UInt8>) -> UInt16? {
        guard let first = bytes.first, bytes.count <= 5, bytes.count == 1 || first != 48 else { return nil }
        var value = 0
        for byte in bytes {
            guard isDigit(byte) else { return nil }
            value = value * 10 + Int(byte - 48)
        }
        return UInt16(exactly: value)
    }
}
