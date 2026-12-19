import Foundation

/// The launch configuration shared by the page and its workers.
struct Settings: Sendable {
    enum Appearance: Sendable { case system, dark, light }
    enum Screen: Sendable { case live, virtual }
    enum Storage: Equatable, Sendable { case standard, suite(String), ephemeral }
    enum Scale: Equatable, Sendable { case window, fixed(Int) }
    enum Saves: Equatable, Sendable { case panel, directory(String), skipped }
    enum Pointer: Sendable { case live, scripted }
    enum Frames: Sendable { case display, manual }

    private final class Installed: Sendable {
        let value: Settings

        init(_ value: Settings) { self.value = value }
    }

    // Installed once on the main thread, before any Roc entry point or worker starts.
    nonisolated(unsafe) private static var installed: Installed?
    static var current: Settings { installed!.value }

    // These accessors load the flags without copying the settings on every allocation.
    static var poisonAllocations: Bool { installed!.value.poisonAllocations }
    static var countAllocations: Bool { installed!.value.countAllocations }

    static func isApplicationBundle(bundlePath: String, infoDictionary: [String: Any]?) -> Bool {
        bundlePath.lowercased().hasSuffix(".app") || infoDictionary?["CFBundlePackageType"] as? String == "APPL"
    }

    static func allowsDevelopmentVariables(bundlePath: String, infoDictionary: [String: Any]?) -> Bool {
        if !isApplicationBundle(bundlePath: bundlePath, infoDictionary: infoDictionary) { return true }
        // A Bool cast also accepts NSNumber integers. Compare with the bridged plist boolean itself.
        return (infoDictionary?["RocDevelopmentVariables"] as? NSNumber) === NSNumber(value: true)
    }

    /// Only the host consumes these inputs. App-declared environment and TMPDIR still use the process environment.
    static func launchOptions(bundlePath: String, infoDictionary: [String: Any]?,
                              environment: [String: String], arguments: [String])
        -> (environment: [String: String], arguments: [String], warning: String?) {
        if allowsDevelopmentVariables(bundlePath: bundlePath, infoDictionary: infoDictionary) {
            return (environment, arguments, nil)
        }
        let warning: String?
        if environment["ROC_SPEC"] != nil {
            warning = "ROC_SPEC is ignored in an app signed for distribution"
        } else if arguments.contains("--spec") {
            warning = "--spec is ignored in an app signed for distribution"
        } else {
            warning = nil
        }
        return ([:], [], warning)
    }

    @MainActor static func start(environment: [String: String] = ProcessInfo.processInfo.environment,
                                 spec: Bool = false, observing: Bool = false, allowsAlerts: Bool = true) {
        precondition(installed == nil)
        installed = Installed(Settings(environment: environment,
                                       spec: spec, observing: observing, allowsAlerts: allowsAlerts))
    }

    let trace: Bool
    let bench: Bool
    let poisonAllocations: Bool
    let countAllocations: Bool
    let assetsDir: String?
    let appearance: Appearance
    let storage: Storage
    let storageFallback: Storage
    let saves: Saves
    let maxFileBytes: UInt64
    let maxOutputBytes: UInt64
    let workers: Int
    let surfaceRenderer: String?
    let surfaceTiming: Bool
    let surfaceShots: String?
    let avTiming: Bool
    let audioDevice: String?

    let screen: Screen
    let alerts: Bool
    let scale: Scale
    let pointer: Pointer
    let frames: Frames

    private let spec: Bool
    var timeZone: TimeZone { spec ? NSTimeZone.default : TimeZone.current }

    init(environment: [String: String], spec: Bool = false, observing: Bool = false, allowsAlerts: Bool = true,
         activeProcessorCount: Int = ProcessInfo.processInfo.activeProcessorCount) {
        self.spec = spec
        trace = environment["ROC_TRACE"] != nil
        bench = environment["ROC_BENCH"] != nil
        poisonAllocations = environment["ROC_POISON"] != nil
        countAllocations = spec || observing
        assetsDir = environment["ROC_ASSETS"]
        switch environment["ROC_APPEARANCE"] {
        case "dark": appearance = .dark
        case "light": appearance = .light
        default: appearance = .system
        }
        storageFallback = spec ? .ephemeral : .standard
        storage = environment["ROC_STORAGE_SUITE"].map(Storage.suite) ?? storageFallback
        saves = environment["ROC_SAVE_DIR"].map(Saves.directory) ?? (spec ? .skipped : .panel)
        maxFileBytes = environment["ROC_MAX_FILE_BYTES"].flatMap { UInt64($0) } ?? 256 << 20
        maxOutputBytes = environment["ROC_MAX_OUTPUT_BYTES"].flatMap { UInt64($0) } ?? 256 << 20
        if let given = environment["ROC_WORKERS"].flatMap({ Int($0) }), given >= 1 {
            workers = min(given, 64)
        } else {
            workers = max(1, min(8, activeProcessorCount - 1))
        }
        surfaceRenderer = environment["ROC_SURFACE_RENDERER"]
        surfaceTiming = environment["ROC_SURFACE_TIMING"] == "1"
        surfaceShots = environment["ROC_SURFACE_SHOTS"]
        avTiming = environment["ROC_AV_TIMING"] == "1"
        audioDevice = environment["ROC_AUDIO_DEVICE"]

        screen = spec ? .virtual : .live
        alerts = allowsAlerts && !spec
        scale = spec ? .fixed(2) : .window
        pointer = spec ? .scripted : .live
        frames = spec ? .manual : .display
    }
}
