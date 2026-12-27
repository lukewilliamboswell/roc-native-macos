import AppKit
import CoreText
@testable import HostTestSupport
@testable import RocHost

@MainActor
enum PackagedFontTests {
    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("tests/apps/windows/assets/fonts", isDirectory: true)

    private static func path(_ name: String) -> String {
        directory.appendingPathComponent(name).path
    }

    private static func inAssets(_ body: (String, Assets.Folder?) throws -> Void) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let assets = root.appendingPathComponent("assets")
        try files.createDirectory(at: assets, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let physical = try require(realpath(assets.path, nil), "Resolve the temporary asset directory.")
        defer { free(physical) }
        let path = String(cString: physical)
        try body(path, Assets.Folder(path))
    }

    private static func refuseAsset(_ name: String, in folder: Assets.Folder?, because reason: String) throws {
        do {
            _ = try PackagedFonts.assetPath(name, in: folder)
            try check(false, "Accepted font asset \(String(reflecting: name)).")
        } catch let failure as PackagedFonts.Failure {
            try check(failure.message.contains(reason), "Unexpected font asset failure: \(failure.message)")
        }
    }

    static let cases: [Case] = [
        Case("packaged-font validates path components as POSIX bytes") {
            try inAssets { assets, folder in
                let files = FileManager.default
                try files.createDirectory(atPath: "\(assets)/fonts", withIntermediateDirectories: false)
                let filename = "\u{0301}face.ttf"
                for name in [filename, "fonts/\(filename)"] {
                    let path = "\(assets)/\(name)"
                    try check(files.createFile(atPath: path, contents: Data()), "Create the valid font filename.")
                    try check(try PackagedFonts.assetPath(name, in: folder) == path, "Resolve a valid Unicode filename.")
                }
                for name in ["", "fonts/./\(filename)", "fonts//\(filename)", "fonts/../\(filename)", "/fonts/\(filename)", "\(filename)\0extra"] {
                    try refuseAsset(name, in: folder, because: "is not a name inside the app's assets/")
                }
            }
        },
        Case("packaged-font contains symlinks and checks the extension") {
            try inAssets { assets, folder in
                let files = FileManager.default
                let file = "\(assets)/my.face.OTF"
                let outside = assets + "-outside"
                try files.createDirectory(atPath: outside, withIntermediateDirectories: false)
                try check(files.createFile(atPath: file, contents: Data()), "Create the contained file.")
                try check(files.createFile(atPath: "\(outside)/face.ttf", contents: Data()), "Create the adjacent file.")
                try files.createSymbolicLink(atPath: "\(assets)/inside.ttf", withDestinationPath: file)
                try files.createSymbolicLink(atPath: "\(assets)/outside.ttf", withDestinationPath: "\(outside)/face.ttf")
                try files.createSymbolicLink(atPath: "\(assets)/inside.txt", withDestinationPath: file)
                try check(try PackagedFonts.assetPath("my.face.OTF", in: folder) == file, "Accept an uppercase font extension.")
                try check(try PackagedFonts.assetPath("inside.ttf", in: folder) == file, "Resolve a contained link.")
                try check(try PackagedFonts.assetPath(String(file.dropFirst()), in: Assets.Folder("/")) == file, "Allow a filesystem-root asset base.")
                try refuseAsset("outside.ttf", in: folder, because: "is not in the app's assets")
                try refuseAsset("inside.txt", in: folder, because: "must have a .ttf or .otf extension")
            }
        },
        Case("packaged-font matches each face and caches the descriptor") {
            let files: [(PackagedFonts.Face, String)] = [
                (.regular, "Regular"), (.bold, "Bold"), (.italic, "Italic"), (.boldItalic, "BoldItalic"),
            ]
            for (face, suffix) in files {
                let name = "IBMPlexMono-\(suffix)"
                let file = path("\(name).otf")
                let descriptor = try PackagedFonts.descriptor(path: file, family: "IBM Plex Mono", face: face)
                let font = try require(NSFont(descriptor: descriptor as NSFontDescriptor, size: 23), "make selected font")
                let expectedName = face == .regular ? "IBMPlexMono" : name
                try check(font.fontName == expectedName && font.pointSize == 23, "AppKit resolved \(font.fontName) at \(font.pointSize) pt")
                let reused = try PackagedFonts.descriptor(path: file, family: "IBM Plex Mono", face: face)
                try check(descriptor === reused, "the request should reuse its registered descriptor")

                let missing: PackagedFonts.Face = face == .bold ? .italic : .bold
                do {
                    _ = try PackagedFonts.descriptor(path: file, family: "IBM Plex Mono", face: missing)
                    throw CheckFailure(message: "matched the wrong face", file: #filePath, line: #line)
                } catch let failure as PackagedFonts.Failure {
                    try check(failure.message.contains("has no \(missing.rawValue) face"), "explain the missing face")
                    try check(failure.message.hasSuffix("found (\"IBM Plex Mono\", \(face.rawValue))"), "list traits in the file")
                }
            }
        },
        Case("packaged-font names the available family") {
            let file = path("IBMPlexMono-Regular.otf")
            do {
                _ = try PackagedFonts.descriptor(path: file, family: "Imaginary Font", face: .regular)
                throw CheckFailure(message: "matched the wrong family", file: #filePath, line: #line)
            } catch let failure as PackagedFonts.Failure {
                try check(
                    failure.message == "font asset \"\(file)\" has no regular face in family \"Imaginary Font\"; found (\"IBM Plex Mono\", regular)",
                    "name the requested family and the file's actual family"
                )
            }
        },
        Case("packaged-font takes ownership of a corrupt file error") {
            let file = path("corrupt.ttf")
            for _ in 0..<8 {
                do {
                    _ = try PackagedFonts.descriptor(path: file, family: "IBM Plex Mono", face: .regular)
                    throw CheckFailure(message: "registered a corrupt font", file: #filePath, line: #line)
                } catch let failure as PackagedFonts.Failure {
                    try check(failure.message.hasPrefix("cannot register font asset \"\(file)\": "), "name the corrupt file")
                    try check(!failure.message.hasSuffix("unknown Core Text error"), "include Core Text's error")
                }
            }
        },
    ]
}
