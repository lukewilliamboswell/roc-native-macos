import AppKit
import HostCore

/// One seal per app delegate. Only the optional service whose Roc thunk
/// runs contributes a factory to this registry. The registry survives reload.
@MainActor
package final class Grants {
    private var sealState = GrantSeal()
    private static var registering: Grants?
    private(set) var services = ServiceRegistry.core
    var table: GrantTable { sealState.table! }
    var sealingActive: Bool { Self.registering === self && sealState.phase == .sealing }

    private func read() -> [UInt8] {
        let list = Roc.grantsForHost()
        defer { list.releaseBytes() }
        return list.bytes
    }

    func seal() {
        seal(read(), register: Roc.registerGrantsForHost)
        do {
            let info = try Self.launchInfo()
            try table.check(infoDictionary: info, support: Settings.applicationSupport)
            if Settings.current.development, let info, info["NSLocalNetworkUsageDescription"] == nil, let host = table.localNetworkHost {
                fputs("roc-native-macos: The grants list \(host), which is on the local network. macOS asks the person before a packaged app may use it, so say what for in local_network in macos.json.\n", __stderrp)
            }
        } catch {
            fatal(String(describing: error))
        }
    }

    /// What `macos.json` says: a bundle has it in its own `Info.plist` alone, so nobody can
    /// widen a shipped app from outside. Nil for a program that the tool did not start.
    static func launchInfo() throws -> [String: Any]? {
        if Settings.isInBundle { return Bundle.main.infoDictionary ?? [:] }
        return try Settings.current.infoPlist.map(GrantTable.info)
    }

    /// Without a Dock icon the app isn't in the App Switcher either, and its menus don't show.
    static func activationPolicy(_ info: [String: Any]?) -> NSApplication.ActivationPolicy {
        info?["LSUIElement"] as? Bool == true ? .accessory : .regular
    }

    func seal(_ bytes: [UInt8], register: () -> Void) {
        do {
            try sealState.begin(bytes)
            guard Self.registering == nil else { fatal("another app is already registering services") }
            services.grants = table
            Self.registering = self
            register()
            Self.registering = nil
            try sealState.finish()
        } catch {
            fatal(String(describing: error))
        }
    }

    /// Called only by each optional service's own C entry point. Reject
    /// off-main calls without reading the process's mutable launch state.
    package nonisolated static func register(_ feature: Feature, teardownOrder: Int,
                                     _ factory: @escaping @MainActor (ServiceContext) -> ServiceHandler) -> UInt8 {
        guard Thread.isMainThread else { return 254 }
        return MainActor.assumeIsolated {
            guard let app = registering, app.sealingActive else {
                fatal("\(feature.grantName) can only register during grant sealing")
            }
            do {
                guard try app.sealState.register(feature, fromMainThread: true) == .registered else { return 254 }
                app.services.register(teardownOrder: teardownOrder, factory)
            } catch {
                fatal(String(describing: error))
            }
            return 0
        }
    }

    func verifyReload() { verifyReload(read()) }

    func verifyReload(_ bytes: [UInt8]) {
        do { try sealState.verifyReload(bytes) }
        catch { fatal(String(describing: error)) }
    }
}
