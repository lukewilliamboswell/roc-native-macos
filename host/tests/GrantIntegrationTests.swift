import AppKit
@testable import HostAudio
@testable import HostCore
@testable import HostCoreTests
@testable import HostHttp
@testable import HostTestSupport
@testable import HostWorkers
import RocABI
@testable import RocHost
import Synchronization

/// The C engine stub stores a borrowed declaration list. As in the generated
/// ABI, each call returns a new list that the host takes ownership of.
@_cdecl("roc_test_copy_bytes")
func rocTestCopyBytes(_ input: RocList) -> RocList { .ownedBytes(input.bytes) }

extension ServiceRegistry {
    /// The services of every app, for one that lists `Grants.files`.
    static var files: ServiceRegistry {
        var registry = Self.core
        registry.grants = try! GrantTable.decode(HttpOriginTests.response([.files]))
        return registry
    }

    /// Only tests link every service independently of a Roc registration.
    static var builtIn: ServiceRegistry {
        var registry = Self.core
        registry.grants = GrantIntegrationTests.all
        registry.register(teardownOrder: 3, WorkService.init)
        registry.register(teardownOrder: 4, AudioService.init)
        registry.register(teardownOrder: 1, HttpService.init)
        return registry
    }
}

@MainActor
enum GrantIntegrationTests {
    static var all: GrantTable {
        try! GrantTable.decode(HttpOriginTests.response([.http, .workers, .audio, .files, .clipboard, .notifications, .openURLs, .openFiles, .print], origins: [
            (true, "example.invalid", 443), (true, "example.test", 443)
        ], schemes: ["https"]))
    }

    static let cases: [Case] = [
        Case("GrantIntegrationTests.onlyRegisteredServices") {
            let plain = Grants()
            plain.seal(HttpOriginTests.response([])) {}
            let first = ServiceTableTests.makeHost(plain.services)
            defer { first.retire() }
            let free = ServicePolicy.authorities.compactMap { kind, policy in policy == .free || [19, 59, 60, 64, 65, 202, 203, 216, 228, 229, 230, 261].contains(kind) ? kind : nil }
            try check(first.serviceTable.keys.sorted() == free.sorted(), "The free app built an optional handler.")
            let app = Grants()
            let bytes = HttpOriginTests.response([.http])
            var active = false
            var reply: UInt8 = 255
            app.seal(bytes) {
                active = app.sealingActive
                reply = rocGrantRegisterHttp()
            }
            try check(active && reply == 0 && !app.sealingActive, "Registration was not limited to the seal.")
            app.verifyReload(bytes)
            for _ in 0..<2 {
                let host = ServiceTableTests.makeHost(app.services)
                defer { host.retire() }
                try check(host.grants == app.table && host.serviceTable.keys.sorted() == (free + [1]).sorted(),
                          "The host lost or widened the grant table.")
            }
        },
        Case("GrantIntegrationTests.sandboxAgreesWithTheGrants") {
            let container = "/Users/a/Library/Containers/com.example.a/Data/Library/Application Support"
            func problem(_ info: [String: Any], _ features: Set<Feature>, support: String = "/Users/a/Library/Application Support") -> String? {
                let table = try! GrantTable.decode(HttpOriginTests.response(features))
                do { try table.check(infoDictionary: info, support: support) } catch { return String(describing: error) }
                return nil
            }
            try check(problem([:], [.files, .cmd]) == nil, "An app without a sandbox was checked.")
            try check(problem(["RocSandbox": ["files"]], [.workers, .files, .clipboard]) == nil, "A sandbox that agrees was refused.")
            try check(problem(["RocSandbox": [String]()], [.files])?.contains("add \"files\" there") == true, "A grant that the list lacks passed.")
            try check(problem(["RocSandbox": ["files"]], [])?.contains("remove \"files\" there") == true, "A name without its grant passed.")
            try check(problem(["RocSandbox": [String]()], [.cmd])?.contains("Grants.cmd") == true, "Grants.cmd passed.")
            try check(problem(["RocSandbox": "files"], [.files]) != nil && problem(["RocSandbox": ["workers"]], []) != nil, "A malformed list passed.")
            let signed: [String: Any] = ["RocSandbox": ["files"], "RocSandboxSigned": true]
            try check(problem(signed, [.files])?.contains("outside it") == true, "A lost sandbox passed.")
            try check(problem(signed, [.files], support: container) == nil, "An app in its container was refused.")
        },
        Case("GrantIntegrationTests.plainHttpNeedsAnException") {
            func problem(_ hosts: [String], secure: Bool = false, _ info: [String: Any]?) -> String? {
                let table = try! GrantTable.decode(HttpOriginTests.response([.http], origins: hosts.sorted().map { (secure, $0, 80) }))
                do { try table.check(infoDictionary: info, support: "/") } catch { return String(describing: error) }
                return nil
            }
            func allowing(_ hosts: String...) -> [String: Any] {
                ["NSAppTransportSecurity": ["NSExceptionDomains": Dictionary(uniqueKeysWithValues: hosts.map { ($0, ["NSExceptionAllowsInsecureHTTPLoads": true]) })]]
            }
            for host in ["printer.example.com", "192.168.1.20", "localhost.example"] {
                try check(problem([host], [:]) == "Grants.http lists http://\(host), which macOS refuses in an app bundle. Add \"\(host)\" to insecure_http_hosts in macos.json.", "\(host) passed without an exception.")
                try check(problem([host], allowing(host, "unused.example")) == nil, "The exception for \(host) was not seen.")
                try check(problem([host], secure: true, [:]) == nil, "HTTPS to \(host) needed an exception.")
                try check(problem([host], nil) == nil, "A program that the tool did not start was checked.")
                try check(problem([host], ["NSAppTransportSecurity": ["NSAllowsArbitraryLoads": true]]) == nil, "A bundle that allows every load was stopped.")
            }
            try check(problem(["localhost", "127.0.0.1", "printer", "printer.local"], [:]) == nil, "A host that macOS lets through was stopped.")
            try check(problem(["a.printer.example"], allowing("printer.example"))?.contains("Add \"a.printer.example\"") == true, "An exception took in a subdomain.")
            try check(problem(["printer.example"], ["NSAppTransportSecurity": "yes"]) != nil, "A malformed exception passed.")
            for json in ["", "[]", "{"] {
                try check((try? GrantTable.info(json: json)) == nil, "\(json) was taken for an object.")
            }
        },
        Case("GrantIntegrationTests.localNetworkHosts") {
            func local(_ hosts: [String]) -> String? {
                try! GrantTable.decode(HttpOriginTests.response([.http], origins: hosts.sorted().map { (true, $0, 443) })).localNetworkHost
            }
            for host in ["10.0.0.1", "172.16.0.1", "172.31.0.1", "192.168.1.20", "169.254.1.1", "printer.local"] {
                try check(local(["example.com", host]) == host, "\(host) was not seen as local.")
            }
            try check(local(["8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.0.1", "10.example.com", "localhost", "127.0.0.1", "printer"]) == nil, "A host that may not be local was named.")
        },
        Case("GrantIntegrationTests.filesNeedNoRegistration") {
            let app = Grants()
            app.seal(HttpOriginTests.response([.files])) {}
            try check(app.table.contains(.files), "The grant for files was not sealed.")
        },
        Case("GrantIntegrationTests.workerRegistration") {
            let result = Mutex<[UInt8]>([])
            let done = DispatchSemaphore(value: 0)
            let app = Grants()
            app.seal(HttpOriginTests.response([.workers, .audio])) {
                Thread.detachNewThread {
                    let replies = [rocGrantRegisterHttp(), rocGrantRegisterAudio(), rocGrantRegisterWorkers(), rocGrantRegisterSqlite(), rocGrantRegisterTcp(), rocGrantRegisterCmd()]
                    result.withLock { $0 = replies }
                    done.signal()
                }
                guard done.wait(timeout: .now() + 3) == .success else { fatal("worker registration blocked") }
                _ = rocGrantRegisterWorkers()
                _ = rocGrantRegisterAudio()
            }
            defer { workerRuntimeHooks = nil }
            try check(result.withLock { $0 } == [254, 254, 254, 254, 254, 254], "An off-main callback escaped WrongContext.")
            try check(workerRuntimeHooks != nil, "No hooks after worker registration.")
            let host = ServiceTableTests.makeHost(app.services)
            defer { host.retire() }
            try check(host.serviceTable[8] != nil && host.serviceTable[340] != nil && host.serviceTable[1] == nil,
                      "An off-main callback changed the registered services.")
        },
        Case("GrantIntegrationTests.tcpRegistration") {
            defer { TcpService.grants.withLock { $0 = .empty } }
            let app = Grants()
            var reply: UInt8 = 255
            app.seal(HttpOriginTests.response([.tcp], endpoints: [(1, "", 9)])) { reply = rocGrantRegisterTcp() }
            let host = ServiceTableTests.makeHost(app.services)
            defer { host.retire() }
            try check(reply == 0 && TcpService.grants.withLock { $0 } == app.table, "The jobs did not get the endpoints of the app.")
        },
        Case("GrantIntegrationTests.malformed", fatalMessage: "the engine returned a malformed grant table") {
            Grants().seal([0, 0]) { fatal("ran a registration after malformed bytes") }
        },
        Case("GrantIntegrationTests.notDeclared", fatalMessage: "Grants.audio tried to register without a grant") {
            Grants().seal(HttpOriginTests.response([])) { _ = rocGrantRegisterAudio() }
        },
        Case("GrantIntegrationTests.missingRegistration", fatalMessage: "Grants.http did not register during grant sealing") {
            Grants().seal(HttpOriginTests.response([.http])) {}
        },
        Case("GrantIntegrationTests.closed", fatalMessage: "Grants.http can only register during grant sealing") {
            let app = Grants()
            app.seal(HttpOriginTests.response([.http])) { _ = rocGrantRegisterHttp() }
            _ = rocGrantRegisterHttp()
        },
        Case("GrantIntegrationTests.changedReload", fatalMessage: "grants cannot change across a reload; restart the app") {
            let app = Grants()
            app.seal(HttpOriginTests.response([])) {}
            app.verifyReload(HttpOriginTests.response([.workers]))
        },
        Case("GrantIntegrationTests.deniedBeforeDispatch") {
            try ServiceTableTests.recording(.core) { host in
                host.drive(SpecSteps("roc-spec 1"))
                let body = HttpGrantTests.requestBody("https://example.test/")
                host.apply([0] + ServiceTableTests.effect(12, kind: 1, body: body), layout: false)
                try check(host.held?.issued.map(\.stateName) == ["denied"] && ServiceTableTests.received.isEmpty,
                          "An ungranted request was held or answered synchronously.")
                try MainLoop.wait { ServiceTableTests.received.count == 1 }
                let reason = Array("HTTP needs Grants.http in the app's grants".utf8)
                let frame = Wire.serviceAnswer(tag: 253, reason, handleCount: 0, last: true)
                try check(ServiceTableTests.received == [.init(id: 12, bytes: frame)], "Missing denial frame.")
                for (verb, feature) in ServicePolicy.specFeatures {
                    let line = SpecSteps.Line(k: 1, verb: verb, fields: [])
                    guard case .failed(let reason, _) = host.serviceSpecStep(line) else {
                        try check(false, "No failure for \(verb).")
                        continue
                    }
                    try check(reason == "\(verb) needs \(feature.grantName) in the app's grants", "Wrong grant diagnostic.")
                }
            }
        },
        Case("GrantIntegrationTests.deniedSave") {
            try ServiceTableTests.recording(.core, grants: .empty) { host in
                let file = host.pageHandles.mint(FileEntry(testSize: 1, name: "a.csv", mime: "text/csv"), as: .file)!
                defer { host.pageHandles.releaseUnsent(file) }
                var body: [UInt8] = []
                Wire.putU64(&body, 0)
                Wire.putU64(&body, 0)
                Wire.putStr(&body, "a.csv")
                let first = InFlight.current.next, handles = [RocBoxU64.value(of: file)]
                host.apply([0] + ServiceTableTests.effect(12, kind: 65, handles: handles, body: body)
                    + WaitingRequestsTests.wait(1, kind: 65, handles: handles, body: body)
                    + WaitingRequestsTests.wait(2, kind: 1, body: HttpGrantTests.requestBody("https://example.test/")), layout: false)
                try check(ServiceTableTests.received.isEmpty, "The save was answered in the turn that asked.")
                try check(InFlight.current.active(in: first..<InFlight.current.next).isEmpty, "A denied save holds a quit.")
                host.apply([0] + WaitingRequestsTests.send(1, as: 13) + WaitingRequestsTests.send(2, as: 14), layout: false)
                try MainLoop.wait { ServiceTableTests.received.count == 3 }
                let frame = Wire.serviceAnswer(tag: 253, [], handleCount: 0, last: true)
                let http = Wire.serviceAnswer(tag: 253, Array("HTTP needs Grants.http in the app's grants".utf8), handleCount: 0, last: true)
                try check(ServiceTableTests.received == [.init(id: 12, bytes: frame), .init(id: 13, bytes: frame), .init(id: 14, bytes: http)],
                          "Missing NotGranted.")
                try check(host.fileService?.hasPanel(host.primaryWindow) == false, "A denied save opened a panel.")
            }
        },
        Case("GrantIntegrationTests.specNeedsADrawnControl") {
            try ServiceTableTests.recording { host in
                host.apply([0] + AlertTests.elem("ui-drop-zone", 1, in: 0))
                host.releaseTileViews(host.node(1))
                for (verb, fields) in [("files", ["a"]), ("drop", ["a"]), ("drop-at", ["1", "drop-zone#", "1", "a"])] {
                    guard case .failed(let reason, _) = host.perform(.init(k: 1, verb: verb, fields: fields)) else {
                        throw CheckFailure(message: "\(verb) reached a control that is not drawn.", file: #filePath, line: #line)
                    }
                    try check(reason.hasSuffix("is not drawn, so scroll it into view first"), "\(verb): \(reason)")
                }
            }
        },
        Case("GrantIntegrationTests.fileButton", fatalMessage: "Ui.file_button needs Grants.files in the app's grants") {
            try showUngranted("ui-file-button")
        },
        Case("GrantIntegrationTests.dropZone", fatalMessage: "Ui.drop_zone needs Grants.files in the app's grants") {
            try showUngranted("ui-drop-zone")
        },
        Case("GrantIntegrationTests.dragSource", fatalMessage: "Ui.drag_source needs Grants.files in the app's grants") {
            try showUngranted("ui-drag-source")
        },
        Case("GrantIntegrationTests.pasteFiles", fatalMessage: "Ui.paste_files needs Grants.files in the app's grants") {
            try showUngranted("ui-paste-files")
        },
        Case("GrantIntegrationTests.audioCommand", fatalMessage: "Audio.send needs Grants.audio in the app's grants") {
            ServiceTableTests.makeHost(.core).apply([0] + ServiceTableTests.command(340, body: []), layout: false)
        },
        Case("GrantIntegrationTests.workerRequest", fatalMessage: "a worker task needs Grants.workers in the app's grants") {
            ServiceTableTests.makeHost(.core).apply([0] + ServiceTableTests.effect(12, kind: 8), layout: false)
        },
    ]

    private static func showUngranted(_ kind: String) throws {
        try ServiceTableTests.recording(grants: .empty) { $0.apply([0] + AlertTests.elem(kind, 1, in: 0)) }
    }
}
