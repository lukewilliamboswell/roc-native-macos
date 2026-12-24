import AppKit
import HostCore
import HostObserve
import RocABI

@main
@MainActor
struct Main {
    static func main() {
        let launched = HostClock.now()
        crash_report_signals()
        installFatalHandler()
        OpenFiles.raiseLimit()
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
        Observe.start(launch.options)
        Observe.current?.beginLaunch(at: launched)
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
        Observe.current?.launch?.enter(.application)
        let app = Observe.current != nil ? CaptureApplication.shared : HostApplication.shared
        // A wrong text stops the app when it seals its grants.
        app.setActivationPolicy(Grants.activationPolicy(try? Grants.launchInfo()))
        // The keys that this Mac's owner chose in System Settings are not
        // the app's, and neither is their choice to open windows as tabs, so
        // a spec has the same keys and windows on every Mac.
        if spec != nil {
            NSMenuItem.usesUserKeyEquivalents = false
            NSWindow.allowsAutomaticWindowTabbing = false
        }
        Observe.current?.launch?.enter(.menus)
        let reloadMode = AppDelegate.reloadMode(development: Settings.current.development, bundlePath: bundle.bundlePath, infoDictionary: bundle.infoDictionary)
        let delegate = AppDelegate(spec: spec, reloadMode: reloadMode, probes: probes)
        Menus.buildStandardBar(delegate: delegate)
        app.delegate = delegate
        Observe.current?.launch?.enter(.appkit)
        app.run()
    }
}

/// The recording needs to know when AppKit asks for an event, and which event
/// it dispatches.
@MainActor
private final class CaptureApplication: HostApplication {
    override func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?, inMode mode: RunLoop.Mode,
                            dequeue deqFlag: Bool) -> NSEvent? {
        guard let session = Observe.current, let loop = session.runLoop else {
            return super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: deqFlag)
        }
        return loop.askingForEvent(now: session.now) {
            super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: deqFlag)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if let session = Observe.current, let loop = session.runLoop {
            loop.dispatching(event, at: session.now()) { super.sendEvent(event) }
        } else {
            super.sendEvent(event)
        }
    }
}
