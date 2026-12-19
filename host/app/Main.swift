import AppKit

@main
@MainActor
struct Main {
    static func main() {
        Bench.launched = Bench.now()
        let options = Settings.launchOptions(bundlePath: Bundle.main.bundlePath,
                                             infoDictionary: Bundle.main.infoDictionary,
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
        Settings.start(environment: options.environment, spec: !launch.arguments.isEmpty, observing: launch.options != nil)
        Observe.start(launch.options)
        let spec = SpecSteps.launch(launch.arguments)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let menu = NSMenu()
        let item = NSMenuItem()
        item.submenu = NSMenu()
        let delegate = AppDelegate(spec: spec)
        if AppDelegate.reloads {
            item.submenu?.addItem(withTitle: "Reload", action: #selector(AppDelegate.reloadEngine(_:)), keyEquivalent: "r").target = delegate
        }
        item.submenu?.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(item)
        app.mainMenu = menu
        app.delegate = delegate
        app.run()
    }
}
