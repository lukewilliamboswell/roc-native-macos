import Foundation

/// The launch configuration shared by the page and its workers.
package struct Settings: Sendable {
    package enum Appearance: String, Sendable { case system, dark, light }
    package enum Screen: Sendable { case live, virtual }
    package enum Storage: Equatable, Sendable {
        case standard, suite(String), ephemeral

        /// The app's folder in Application Support, or nil when the run keeps
        /// nothing.
        package var folder: String? {
            let app: String
            switch self {
            case .standard: app = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
            case .suite(let name): app = name
            case .ephemeral: return nil
            }
            return Settings.applicationSupport + "/" + app.replacingOccurrences(of: "/", with: "-")
        }
    }
    package static var applicationSupport: String {
        NSSearchPathForDirectoriesInDomains(.applicationSupportDirectory, .userDomainMask, true)[0]
    }
    /// A run that no person uses, such as a spec or a host test, leaves what the
    /// person has copied alone.
    package enum Clipboard: Sendable { case general, own }
    /// Such a run also has notifications of its own, and asks the person nothing.
    package enum Notifications: Sendable { case system, own }
    package enum Scale: Equatable, Sendable { case window, fixed(Int) }
    package enum Pointer: Sendable { case live, scripted }
    package enum Frames: Sendable { case display, manual }

    private final class Installed: Sendable {
        let value: Settings

        init(_ value: Settings) { self.value = value }
    }

    // Installed once on the main thread, before any Roc entry point or worker starts.
    nonisolated(unsafe) private static var installed: Installed?
    package static var current: Settings { installed!.value }

    // These accessors load the flags without copying the settings on every allocation.
    package static var poisonAllocations: Bool { installed!.value.poisonAllocations }
    package static var countAllocations: Bool { installed!.value.countAllocations }

    package static func isApplicationBundle(bundlePath: String, infoDictionary: [String: Any]?) -> Bool {
        bundlePath.lowercased().hasSuffix(".app") || infoDictionary?["CFBundlePackageType"] as? String == "APPL"
    }

    /// Whether this program runs in a bundle, where only the bundle's own `Info.plist`
    /// says what `macos.json` said.
    package static var isInBundle: Bool {
        isApplicationBundle(bundlePath: Bundle.main.bundlePath, infoDictionary: Bundle.main.infoDictionary)
    }

    package static func allowsDevelopmentVariables(bundlePath: String, infoDictionary: [String: Any]?) -> Bool {
        if !isApplicationBundle(bundlePath: bundlePath, infoDictionary: infoDictionary) { return true }
        // A Bool cast also accepts NSNumber integers. Compare with the bridged plist boolean itself.
        return (infoDictionary?["RocDevelopmentVariables"] as? NSNumber) === NSNumber(value: true)
    }

    /// Only the host consumes these inputs. App-declared environment and TMPDIR still use the process environment.
    package static func launchOptions(bundlePath: String, infoDictionary: [String: Any]?,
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

    /// `attended` is false in a run that no person uses, such as the host tests. It keeps
    /// nothing, whatever the environment says.
    @MainActor package static func start(environment: [String: String] = ProcessInfo.processInfo.environment,
                                 spec: Bool = false, observing: Bool = false, attended: Bool = true) {
        precondition(installed == nil)
        installed = Installed(Settings(environment: environment,
                                       spec: spec, observing: observing, attended: attended))
    }

    package let trace: Bool
    package let bench: Bool
    /// `roc run macos dev` started the app and waits for it.
    package let development: Bool
    /// What `macos.json` says, for a program outside a bundle (`Grants`).
    package let infoPlist: String?
    let poisonAllocations: Bool
    let countAllocations: Bool
    package let assetsDir: String?
    package let appearance: Appearance
    package let storage: Storage
    package let storageFallback: Storage
    package let maxFileBytes: UInt64
    package let maxOutputBytes: UInt64
    package let workers: Int
    package let surfaceRenderer: String?
    package let surfaceTiming: Bool
    package let surfaceShots: String?
    package let avTiming: Bool
    package let audioDevice: String?

    package let screen: Screen
    /// Whether the host may put up a dialog or make the alert sound.
    package let alerts: Bool
    package let clipboard: Clipboard
    package let notifications: Notifications
    /// Whether a link or a file that the app opens reaches another app of the Mac.
    package let opensOtherApps: Bool
    package let scale: Scale
    package let pointer: Pointer
    package let frames: Frames

    private let spec: Bool
    var usesSpecRegion: Bool { spec }
    /// The zone of the Mac as it is now. Foundation keeps the first that it read, and a
    /// person can travel while the app is open.
    package var timeZone: TimeZone {
        if spec { return NSTimeZone.default }
        NSTimeZone.resetSystemTimeZone()
        return TimeZone.current
    }

    init(environment: [String: String], spec: Bool = false, observing: Bool = false, attended: Bool = true,
         activeProcessorCount: Int = ProcessInfo.processInfo.activeProcessorCount) {
        self.spec = spec
        trace = environment["ROC_TRACE"] != nil
        bench = environment["ROC_BENCH"] != nil
        development = environment["ROC_DEV"] == "1"
        infoPlist = environment["ROC_INFO_PLIST"]
        poisonAllocations = environment["ROC_POISON"] != nil
        countAllocations = spec || observing
        assetsDir = environment["ROC_ASSETS"]
        appearance = environment["ROC_APPEARANCE"].flatMap(Appearance.init(rawValue:)) ?? .system
        storageFallback = attended && !spec ? .standard : .ephemeral
        storage = attended ? environment["ROC_STORAGE_SUITE"].map(Storage.suite) ?? storageFallback : .ephemeral
        maxFileBytes = environment["ROC_MAX_FILE_BYTES"].flatMap { UInt64($0) } ?? 256 << 20
        maxOutputBytes = environment["ROC_MAX_OUTPUT_BYTES"].flatMap { UInt64($0) } ?? 256 << 20
        if let given = environment["ROC_WORKERS"].flatMap({ Int($0) }), given >= 1 {
            workers = min(given, WorkerSchedule.maxLimit)
        } else {
            workers = max(1, min(8, activeProcessorCount - 1))
        }
        surfaceRenderer = environment["ROC_SURFACE_RENDERER"]
        surfaceTiming = environment["ROC_SURFACE_TIMING"] == "1"
        surfaceShots = environment["ROC_SURFACE_SHOTS"]
        avTiming = environment["ROC_AV_TIMING"] == "1"
        audioDevice = environment["ROC_AUDIO_DEVICE"]

        screen = spec ? .virtual : .live
        alerts = attended && !spec
        clipboard = attended && !spec ? .general : .own
        notifications = attended && !spec ? .system : .own
        opensOtherApps = attended && !spec
        scale = spec ? .fixed(2) : .window
        pointer = spec ? .scripted : .live
        frames = spec ? .manual : .display
    }
}
