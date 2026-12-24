import AppKit
import HostCore

/// `ui-file-image`: the picture in a file of the app's, drawn as `ui-asset-image` draws an asset.
@MainActor
final class FileImageKind: ElementHandler, ElementKind {
    static let names = ["ui-file-image"]

    func make(_ n: Node) -> NSView? {
        let picture = Picture()
        picture.onMeasure = { [weak self, weak n] in
            guard let host = self?.host, let n, let item = n.item, item.width.exact == nil || item.height.exact == nil else { return }
            host.sizeAsked(n)
        }
        picture.onRefusal = { [weak self, weak n, weak picture] why in
            let origin = picture?.origin
            self?.host?.post { [weak self, weak n] in
                guard let host = self?.host, host.canTurn(), let n, let view = n.view as? Picture, host.byView[ObjectIdentifier(view)] === n,
                      view.isRefused, view.origin == origin else { return }
                host.dispatch("picture-failed", at: n, text: why.rawValue, event: .passing)
            }
        }
        return picture
    }

    func layout(_ n: Node, _ item: LayoutItem) { item.wraps = true }

    func isPaintOnly(_ attr: String) -> Bool { attr == "label" }

    func set(_ n: Node, _ name: String, _ value: String?) -> Bool {
        guard let host, let picture = n.view as? Picture else { return false }
        switch name {
        case "file": picture.show(value.flatMap { host.file($0) })
        case "scaling": picture.scaling = Host.imageScaling(value ?? "fit")
        case "label": picture.label(value ?? "")
        default: return false
        }
        return true
    }

    func detach(_ n: Node) {
        guard let picture = n.view as? Picture else { return }
        picture.onMeasure = nil
        picture.onRefusal = nil
        picture.show(nil)
    }
}

private extension Host {
    /// The file of an attribute, which has its token, start and length. An empty one has no file.
    /// Roc holds the file for as long as the element is there, because `Ui.file_image` reads it from a state.
    func file(_ words: String) -> FileRange? {
        guard !words.isEmpty else { return nil }
        let numbers = words.split(separator: " ").compactMap { UInt64($0) }
        guard numbers.count == 3 else { fatal("a picture's file \(words) is not a token, a start and a length") }
        guard let entry = pageHandles.batchFile(numbers[0]) else { fatal("a picture names a file that the page does not hold") }
        let (end, overflow) = numbers[1].addingReportingOverflow(numbers[2])
        guard !overflow, end <= entry.size else { fatal("a picture names a part outside its file") }
        return FileRange(entry: entry, start: numbers[1], length: numbers[2])
    }
}
