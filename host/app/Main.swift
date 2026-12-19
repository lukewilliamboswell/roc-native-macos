import AppKit

@main
@MainActor
struct Main {
    static func main() {
        Bench.launched = Bench.now()
        let arguments = Array(CommandLine.arguments.dropFirst())
        Settings.start(spec: !arguments.isEmpty)
        let spec = SpecSteps.launch(arguments)
        registerWorkers()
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
