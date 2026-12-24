import AppKit
import HostCore
import UniformTypeIdentifiers

/// What a file button lets a person choose. A spec's step asks the same types
/// that the panel gets, so it takes no file that the panel would refuse.
@MainActor
struct FileChoice {
    let several: Bool
    /// One of `filter_words` in FileInternal.roc for each filter. None takes every file.
    private let filters: [String]
    let types: [UTTypeReference]

    init(several: Bool = false, filters: String = "") {
        self.several = several
        self.filters = filters.split(separator: "\n").map(String.init)
        types = self.filters.map { filter in
            guard let type = Self.type(of: filter) else { fatal("macOS has no file type for the filter \(filter)") }
            return type
        }
    }

    /// The attributes that `Ui.file_button` sends.
    init(of button: Node) {
        self.init(several: button.attrs["multiple"] == "true", filters: button.attrs["filters"] ?? "")
    }

    /// macOS makes a type for an ending that it does not know, and only files
    /// with that ending have it.
    private static func type(of filter: String) -> UTTypeReference? {
        switch filter {
        case "audio": UTTypeReference("public.audio")
        case "image": UTTypeReference("public.image")
        case "video": UTTypeReference("public.movie")
        default: filter.hasPrefix(".") ? UTTypeReference(filenameExtension: String(filter.dropFirst())) : nil
        }
    }

    /// Swift's own `UTType` would need a library that the host does not link.
    static func limit(_ panel: NSSavePanel, to types: [UTTypeReference]) {
        panel.setValue(types, forKey: "allowedContentTypes")
    }

    private func takes(_ name: String) -> Bool {
        guard !types.isEmpty else { return true }
        guard let type = UTTypeReference(filenameExtension: (name as NSString).pathExtension) else { return false }
        return types.contains { type.conforms(to: $0 as UTType) }
    }

    /// Why a person could not choose these files in the panel, or nil.
    func refusal(of paths: [String]) -> String? {
        if paths.isEmpty { return "takes at least one file" }
        if !several, paths.count > 1 { return "takes one file, and the step gives it \(paths.count)" }
        let names = paths.lazy.map { ($0 as NSString).lastPathComponent }
        guard let name = names.first(where: { !takes($0) }) else { return nil }
        return "takes only \(filters.joined(separator: ", ")) files, and \(name) is not one"
    }

    /// The format of a suggested name, whose usual ending macOS adds when the
    /// person types none. What counts as an ending is the same on every Mac.
    static func ending(of name: String) -> UTTypeReference? {
        let ending = (name as NSString).pathExtension.lowercased()
        let bytes = ending.utf8
        guard 1...31 ~= bytes.count, bytes.contains(where: { UInt8(ascii: "a")...UInt8(ascii: "z") ~= $0 }),
              bytes.allSatisfy({ UInt8(ascii: "a")...UInt8(ascii: "z") ~= $0 || UInt8(ascii: "0")...UInt8(ascii: "9") ~= $0
                  || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") }) else { return nil }
        return UTTypeReference(filenameExtension: ending)
    }
}
