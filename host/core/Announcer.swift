import Foundation

/// Coalesces accessibility announcements at the end of one host batch.
@MainActor
package final class Announcer {

    package init() {}
    package enum Kind: String { case statusText, announce }
    package enum Politeness: String { case polite, assertive }
    package enum Level: String {
        case quiet, polite, assertive

        var politeness: Politeness? { Politeness(rawValue: rawValue) }
    }

    private struct Element {
        let kind: Kind
        var mounting = true
        var text = ""
        var previousText = ""
        var seq: UInt64 = 0
        var previousSeq: UInt64 = 0
        var level = Level.polite
        var spokenSeqs: Set<UInt64> = []
        var queued = false
    }

    private var elements: [UInt32: Element] = [:]
    private var queue: [UInt32] = []

    package func mount(_ element: UInt32, _ kind: Kind) {
        elements[element] = Element(kind: kind)
        enqueue(element)
    }

    package func setText(_ element: UInt32, _ text: String) {
        guard let state = elements[element], state.text != text else { return }
        elements[element]?.text = text
        if state.kind == .statusText { enqueue(element) }
    }

    package func setSeq(_ element: UInt32, _ seq: UInt64) {
        guard let state = elements[element], state.kind == .announce, state.seq != seq else { return }
        elements[element]?.seq = seq
        enqueue(element)
    }

    package func setPoliteness(_ element: UInt32, _ level: Level) {
        elements[element]?.level = level
    }

    package func forget(_ element: UInt32) {
        elements.removeValue(forKey: element)
        queue.removeAll { $0 == element }
    }

    package func reload() {
        elements.removeAll()
        queue.removeAll()
    }

    package func endBatch(post: (UInt32, String, Politeness) -> Void) {
        guard !queue.isEmpty else { return }
        var messages: [(UInt32, String, Politeness)] = []
        for element in queue {
            guard var state = elements.removeValue(forKey: element) else { continue }
            let changed = switch state.kind {
            case .statusText: !state.mounting && state.text != state.previousText
            case .announce: (state.mounting || state.seq != state.previousSeq) && !state.spokenSeqs.contains(state.seq)
            }
            if changed, messages.count < 32, let politeness = state.level.politeness,
               !state.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                messages.append((element, state.text, politeness))
                if state.kind == .announce { state.spokenSeqs.insert(state.seq) }
            }
            state.mounting = false
            state.previousSeq = state.seq
            state.previousText = state.text
            state.queued = false
            elements[element] = state
        }
        queue.removeAll(keepingCapacity: true)
        for (element, text, politeness) in messages { post(element, text, politeness) }
    }

    private func enqueue(_ element: UInt32) {
        guard elements[element]?.queued == false else { return }
        elements[element]?.queued = true
        queue.append(element)
    }
}
