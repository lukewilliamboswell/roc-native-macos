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
        try! GrantTable.decode(HttpOriginTests.response([.http, .workers, .audio], origins: [
            (true, "example.invalid", 443), (true, "example.test", 443)
        ]))
    }

    static let cases: [Case] = [
        Case("GrantIntegrationTests.onlyRegisteredServices") {
            let plain = Grants()
            plain.seal(HttpOriginTests.response([])) {}
            let first = ServiceTableTests.makeHost(plain.services)
            defer { first.retire() }
            let free = ServicePolicy.authorities.compactMap { kind, policy in policy == .free ? kind : nil }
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
        Case("GrantIntegrationTests.audioCommand", fatalMessage: "Audio.send needs Grants.audio in the app's grants") {
            ServiceTableTests.makeHost(.core).apply([0] + ServiceTableTests.command(340, body: []), layout: false)
        },
        Case("GrantIntegrationTests.workerRequest", fatalMessage: "a worker task needs Grants.workers in the app's grants") {
            ServiceTableTests.makeHost(.core).apply([0] + ServiceTableTests.effect(12, kind: 8), layout: false)
        },
    ]
}
