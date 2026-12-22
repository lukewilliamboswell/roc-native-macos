import AppKit
import HostCore
import HostObserve

@main
@MainActor
struct Main {
    static func main() {
        let launched = HostClock.now()
        installFatalHandler()
        let bundle = Bundle.main
        let options = Settings.launchOptions(bundlePath: bundle.bundlePath,
                                             infoDictionary: bundle.infoDictionary,
                                             environment: ProcessInfo.processInfo.environment,
                                             arguments: Array(CommandLine.arguments.dropFirst()))
        if let warning = options.warning {
            fputs("roc-native-macos: \(warning)\n", __stderrp)
        }
        let launch: (options: Settings.Observation?, arguments: [String])
        do {
            launch = try Settings.observation(environment: options.environment, arguments: options.arguments)
        } catch {
            fputs("roc-native-macos: \(Settings.InvalidObservation().message)\n", __stderrp)
            exit(1)
        }
        Settings.start(environment: options.environment, spec: !launch.arguments.isEmpty, observing: launch.options?.noFile == false)
        raiseDescriptorLimit()
        Observe.start(launch.options)
        // A trace alone has nowhere to put the counts.
        if !launch.arguments.isEmpty || launch.options.map({ $0.sentry || !$0.noFile }) == true {
            LayoutCounts.install()
        }
        Observe.current?.observeMainRunLoop()
        var observers: [any Probe] = []
        if Settings.current.bench { observers.append(Bench(launched: launched)) }
        if Settings.current.trace { observers.append(TraceProbe()) }
        if let session = Observe.current { observers.append(CaptureProbe(session)) }
        let probes = Probes(observers)
        let spec = SpecSteps.launch(launch.arguments)
        let app = Observe.current != nil ? CaptureApplication.shared : NSApplication.shared
        app.setActivationPolicy(.regular)
        // The keys that this Mac's owner chose in System Settings are not
        // the app's, so a spec has the same keys on every Mac.
        if spec != nil { NSMenuItem.usesUserKeyEquivalents = false }
        let reloadMode = AppDelegate.reloadMode(development: Settings.current.development, bundlePath: bundle.bundlePath, infoDictionary: bundle.infoDictionary)
        let delegate = AppDelegate(spec: spec, reloadMode: reloadMode, probes: probes)
        Menus.buildStandardBar(delegate: delegate)
        app.delegate = delegate
        app.run()
    }
}

/// Every file the app holds keeps a descriptor open, and macOS starts an app
/// with room for 256. Raise it to the most the system lets one process
/// have open (OPEN_MAX in <sys/syslimits.h>), which leaves room beside a full
/// handle table.
private func raiseDescriptorLimit() {
    var limit = rlimit()
    guard getrlimit(RLIMIT_NOFILE, &limit) == 0, limit.rlim_cur < rlim_t(OPEN_MAX) else { return }
    limit.rlim_cur = min(rlim_t(OPEN_MAX), limit.rlim_max)
    // A refusal leaves the limit as it was. The files past it count as refused.
    _ = setrlimit(RLIMIT_NOFILE, &limit)
}

/// A native action can attach input only while AppKit dispatches its event.
@MainActor
private final class CaptureApplication: NSApplication {
    override func sendEvent(_ event: NSEvent) {
        if let session = Observe.current, let loop = session.runLoop {
            loop.dispatching(event, at: session.now()) { super.sendEvent(event) }
        } else {
            super.sendEvent(event)
        }
    }
}
