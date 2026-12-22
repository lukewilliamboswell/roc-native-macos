import CoreFoundation
import Foundation

indirect enum ItfValue: Hashable, Sendable, CustomStringConvertible {
    case number(String)
    case bool(Bool)
    case text(String)
    case list([ItfValue])
    case set(Set<ItfValue>)
    case map([ItfValue: ItfValue])
    case tuple([ItfValue])
    case record([String: ItfValue])
    case variant(String, ItfValue)

    static func int(_ value: Int) -> Self { .number(String(value)) }

    var int: Int? {
        if case .number(let value) = self { return Int(value) }
        return nil
    }

    var description: String {
        switch self {
        case .number(let value): return value
        case .bool(let value): return String(value)
        case .text(let value): return String(reflecting: value)
        case .list(let values): return "[\(values.map(\.description).joined(separator: ", "))]"
        case .set(let values): return "{\(values.map(\.description).sorted().joined(separator: ", "))}"
        case .map(let entries):
            return "Map(\(entries.map { "\($0.key): \($0.value)" }.sorted().joined(separator: ", ")))"
        case .tuple(let values): return "(\(values.map(\.description).joined(separator: ", ")))"
        case .record(let entries):
            return "{\(entries.map { "\($0.key): \($0.value)" }.sorted().joined(separator: ", "))}"
        case .variant(let tag, let value): return "\(tag)(\(value))"
        }
    }

    init(json: Any) throws {
        switch json {
        case let object as [String: Any]:
            switch object.keys.sorted() {
            case ["#bigint"]:
                guard let value = object["#bigint"] as? String, Self.isInteger(value) else {
                    throw ItfProblem("Invalid #bigint")
                }
                self = .number(value)
            case ["#set"]:
                let members = try Self.values(object["#set"], field: "#set")
                let set = Set(members)
                guard set.count == members.count else { throw ItfProblem("Duplicate #set value") }
                self = .set(set)
            case ["#map"]:
                guard let pairs = object["#map"] as? [[Any]] else { throw ItfProblem("Invalid #map") }
                var map: [ItfValue: ItfValue] = [:]
                for pair in pairs {
                    guard pair.count == 2 else { throw ItfProblem("Invalid #map pair") }
                    let key = try Self(json: pair[0])
                    guard map[key] == nil else { throw ItfProblem("Duplicate #map key") }
                    map[key] = try Self(json: pair[1])
                }
                self = .map(map)
            case ["#tup"]:
                self = .tuple(try Self.values(object["#tup"], field: "#tup"))
            case ["tag", "value"]:
                guard let tag = object["tag"] as? String, let value = object["value"] else {
                    throw ItfProblem("Invalid ITF variant")
                }
                self = .variant(tag, try Self(json: value))
            default:
                guard !object.keys.contains(where: { $0.hasPrefix("#") }) else {
                    throw ItfProblem("Unknown ITF wrapper")
                }
                self = .record(try object.mapValues(Self.init(json:)))
            }
        case let array as [Any]:
            self = .list(try array.map(Self.init(json:)))
        case let value as String:
            self = .text(value)
        case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID():
            self = .bool(value.boolValue)
        case let value as NSNumber where Self.isInteger(value.stringValue):
            self = .number(value.stringValue)
        default:
            throw ItfProblem("Unknown ITF value")
        }
    }

    private static func values(_ json: Any?, field: String) throws -> [ItfValue] {
        guard let array = json as? [Any] else { throw ItfProblem("Invalid \(field)") }
        return try array.map(Self.init(json:))
    }

    private static func isInteger(_ value: String) -> Bool {
        let digits = value.first == "-" ? value.utf8.dropFirst() : value.utf8[...]
        return !digits.isEmpty && digits.allSatisfy { (48...57).contains($0) }
    }
}

struct ItfProblem: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct ItfTrace {
    struct State {
        let action: String
        let picks: [String: ItfValue]
        let values: ItfValue
    }

    private let variables: Set<String>
    let states: [Any]

    init(data: Data) throws {
        guard let trace = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let variables = trace["vars"] as? [String],
              let states = trace["states"] as? [Any], !states.isEmpty else {
            throw ItfProblem("Expected ITF variables and at least one state")
        }
        self.variables = Set(variables.map(Self.name))
        guard self.variables.count == variables.count else {
            throw ItfProblem("Duplicate ITF variables after removing module qualifiers")
        }
        self.states = states
    }

    func state(at index: Int) throws -> State {
        guard var raw = states[index] as? [String: Any] else { throw ItfProblem("Expected an ITF state") }
        guard let metadata = raw.removeValue(forKey: "#meta") as? [String: Any],
              let number = metadata["index"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              Int(number.stringValue) == index else {
            throw ItfProblem("Expected state index \(index)")
        }
        var fields: [String: ItfValue] = [:]
        for (key, value) in raw {
            let name = Self.name(key)
            guard fields[name] == nil else { throw ItfProblem("Duplicate ITF state field \(name)") }
            fields[name] = try ItfValue(json: value)
        }
        guard Set(fields.keys) == variables else { throw ItfProblem("State fields do not match ITF variables") }
        guard case .text(let action) = fields.removeValue(forKey: "mbt::actionTaken"),
              case .record(let options) = fields.removeValue(forKey: "mbt::nondetPicks") else {
            throw ItfProblem("Missing MBT action or picks")
        }
        var picks: [String: ItfValue] = [:]
        var names: Set<String> = []
        for (key, option) in options {
            let name = Self.name(key)
            guard names.insert(name).inserted else { throw ItfProblem("Duplicate MBT pick \(name)") }
            switch option {
            case .variant("Some", let value): picks[name] = value
            case .variant("None", .tuple([])): break
            default: throw ItfProblem("Expected Some or None for MBT pick \(key)")
            }
        }
        return State(action: Self.name(action), picks: picks, values: .record(fields))
    }

    private static func name(_ qualified: String) -> String {
        if qualified.hasPrefix("mbt::") { return qualified }
        return qualified.components(separatedBy: "::").last!
    }
}

struct ReplayFailure: Error, CustomStringConvertible {
    let model: String
    let trace: String
    let step: Int
    let problem: String
    let expected: String
    let observed: ItfValue?
    var stopped = false

    var description: String {
        let swift = stopped ? "last Swift" : "Swift"
        let state = observed.map(\.description) ?? "Unavailable before initialization"
        return "\(model) \(trace) step \(step): \(problem)\n  model: \(expected)\n  \(swift): \(state)"
    }
}

enum ReplayEvent: Codable {
    case step(String)
    case traceComplete
    case replayed(Int)
    case failed(String)
    case complete
}
