import Foundation
@testable import HostCore
@testable import HostTestSupport

@MainActor
enum SettingsTests {
    static let cases: [Case] = [
        Case("SettingsTests.observation") {
            let key = "ROC_HOST_OBSERVE"
            for raw in ["", "1", "summary", "standard", "full", "max=1", "max=1048576", "lossless", "to=some,file.db"] {
                let parsed = try Settings.observation(environment: [key: raw], arguments: ["--spec", "here"])
                try check(parsed.arguments == ["--spec", "here"] && (parsed.options == nil) == raw.isEmpty,
                          "Unexpected recorder setting for \(raw).")
            }
            let off = try Settings.observation(environment: [:], arguments: [])
            try check(off.options == nil, "Recording was enabled by default.")
            let flag = try Settings.observation(environment: [key: "bogus"], arguments: ["--host-observe"])
            try check(flag.arguments.isEmpty && flag.options == Settings.Observation(), "Flag did not select the defaults.")
            let explicit = try Settings.observation(environment: [key: "1"],
                arguments: ["--host-observe=summary,max=7,lossless,to=é=,max=2,", "--spec", "/"])
            try check(explicit.options == Settings.Observation(detail: .summary, lossless: true, maxMiB: 7,
                                                              destination: "é=,max=2,") && explicit.arguments == ["--spec", "/"],
                      "Recorder did not preserve the path or argument precedence.")
            let tuned = try Settings.observation(environment: [key: "full,sample=1,buffer=4096"], arguments: [])
            try check(tuned.options == Settings.Observation(detail: .full, sampleRate: 1, detailBuffer: 4096)
                      && tuned.options?.detailBufferMiB == 4096, "Recorder lost the explicit sample rate or capacity.")
            let upper = try Settings.observation(environment: [key: "sample=1000000,buffer=1"], arguments: [])
            try check(upper.options?.sampleRate == 1_000_000 && upper.options?.detailBufferMiB == 1,
                      "Recorder rejected supported bounds.")
            try check(Settings.Observation().sampleRate == 64 && Settings.Observation().detailBufferMiB == 16
                      && Settings.Observation(detail: .full).detailBufferMiB == 256, "Recorder defaults changed.")
            let budget = try Settings.observation(environment: ["ROC_HOST_OBSERVE": "sentry,to=none"], arguments: [])
            try check(budget.options == Settings.Observation(sentry: true, noFile: true), "Fileless budget setting changed.")
            let paired = try Settings.observation(environment: [:], arguments: ["--host-observe=signposts,sentry,lossless"])
            try check(paired.options == Settings.Observation(lossless: true, signposts: true, sentry: true), "A paired sink was lost.")
            let traceOnly = try Settings.observation(environment: [key: "signposts,to=none"], arguments: [])
            try check(traceOnly.options == Settings.Observation(signposts: true, noFile: true),
                      "Signposts alone still requested a file.")
            let file = try Settings.observation(environment: [:], arguments: ["--host-observe=signposts,to=none,more"])
            try check(file.options == Settings.Observation(destination: "none,more", signposts: true),
                      "The destination did not consume its entire path.")
            let combiningPath = "\u{301}x, --full"
            let full = try Settings.observation(environment: [key: "full,lossless,to=" + combiningPath], arguments: [])
            try check(full.options == Settings.Observation(detail: .full, lossless: true, destination: combiningPath),
                      "Recorder lost the bytes after to=.")
            for raw in ["standard,full", "full,full", "bogus", "1,summary", "standard,summary", "summary,summary", "standard,standard",
                        "lossless,lossless", "max=1,max=2", "max=", "max=0", "max=1048577", "max=１２", "max=+1",
                        "max=-1", "max=1000000000000000000000", "max=1x",
                        "sample=0", "sample=1000001", "sample=1,sample=2", "sample=4294967297", "sample=+1", "sample=",
                        "buffer=0", "buffer=4097", "buffer=1,buffer=2", "buffer=4294967297", "buffer=１", "buffer=",
                        "to=none", "sentry,sentry", "sentry,lossless,to=none", "sentry,max=2048,to=none",
                        "signposts,signposts", "lossless,signposts,to=none", "signposts,max=2048,to=none",
                        "to=", "to=\0", "summary,", ",", ",standard"] {
                do {
                    _ = try Settings.observation(environment: [key: raw], arguments: [])
                    try check(false, "Accepted invalid observation \(raw).")
                } catch let problem as Settings.InvalidObservation {
                    try check(problem.message.hasSuffix(".") && problem.message.contains("max="), "Missing settings diagnostic.")
                }
            }
            for args in [["--host-observe="], ["--host-observe", "--host-observe=summary"], ["--host-observe=max=0"]] {
                do {
                    _ = try Settings.observation(environment: [key: "1"], arguments: args)
                    try check(false, "Accepted conflicting flag \(args).")
                } catch is Settings.InvalidObservation {}
            }
            let locked = Settings.launchOptions(bundlePath: "/tmp/Dist.app", infoDictionary: nil,
                                                environment: [key: "lossless"], arguments: ["--host-observe=bad"])
            let ignored = try Settings.observation(environment: locked.environment, arguments: locked.arguments)
            try check(ignored.options == nil && ignored.arguments.isEmpty, "A locked bundle honored a recorder switch.")
        },
        Case("SettingsTests.theZoneFollowsThePerson") {
            let before = ProcessInfo.processInfo.environment["TZ"], settings = Settings(environment: [:])
            defer {
                if let before { setenv("TZ", before, 1) } else { unsetenv("TZ") }
                NSTimeZone.resetSystemTimeZone()
            }
            for name in ["Asia/Tokyo", "America/New_York"] {
                setenv("TZ", name, 1)
                try check(settings.timeZone.identifier == name, "It is still \(settings.timeZone.identifier).")
            }
        },
        Case("SettingsTests.developmentVariablePolicy") {
            let key = "RocDevelopmentVariables"
            for (path, info, expected): (String, [String: Any]?, Bool) in [
                ("/tmp/program", nil, true), ("/tmp/program", [key: true], true),
                ("/tmp/Example.app", nil, false), ("/tmp/Example.app", [key: true], true),
                ("/tmp/Example.APP", nil, false), ("/tmp/Example.App", [key: true], true),
                ("/tmp/Renamed", ["CFBundlePackageType": "APPL"], false),
                ("/tmp/Renamed", ["CFBundlePackageType": "APPL", key: true], true),
                ("/tmp/Bare", ["CFBundlePackageType": "BNDL"], true),
                ("/tmp/Example.app", [:], false), ("/tmp/Example.app", [key: false], false),
                ("/tmp/Example.app", [key: NSNumber(value: true)], true),
            ] {
                try check(Settings.allowsDevelopmentVariables(bundlePath: path, infoDictionary: info) == expected,
                          "Development variables used the wrong policy for \(path) with \(String(describing: info)).")
            }
            for (xml, expected) in [
                ("<true/>", true), ("<false/>", false), ("<integer>0</integer>", false),
                ("<integer>1</integer>", false), ("<real>1.0</real>", false), ("<string>true</string>", false),
            ] {
                let plist = "<plist version=\"1.0\"><dict><key>\(key)</key>\(xml)</dict></plist>"
                let info = try PropertyListSerialization.propertyList(from: Data(plist.utf8), format: nil) as? [String: Any]
                try check(Settings.allowsDevelopmentVariables(bundlePath: "/tmp/Example.app", infoDictionary: info) == expected,
                          "Development variables accepted the wrong plist value \(xml).")
            }
        },
        Case("SettingsTests.filteredLaunchOptions") {
            let key = "RocDevelopmentVariables"
            let environment = [
                "ROC_SPEC": "", "ROC_TRACE": "1", "ROC_STORAGE_SUITE": "foreign",
                "ROC_HOST_OBSERVE": "full,to=/tmp/capture.sqlite", "ROC_ENV_APP": "declared", "TMPDIR": "/tmp",
            ]
            let arguments = ["--host-observe=full,to=/tmp/capture.sqlite", "--spec", "fixtures"]
            for (path, info): (String, [String: Any]?) in [("/tmp/program", nil), ("/tmp/Example.app", [key: true])] {
                let launch = Settings.launchOptions(bundlePath: path, infoDictionary: info,
                                                    environment: environment, arguments: arguments)
                try check(launch.environment == environment && launch.arguments == arguments && launch.warning == nil,
                          "A development launch lost its options.")
            }
            let locked = Settings.launchOptions(bundlePath: "/tmp/Example.app", infoDictionary: nil,
                                                 environment: environment, arguments: arguments)
            try check(locked.environment.isEmpty && locked.arguments.isEmpty,
                      "A locked launch did not supply the empty environment and arguments to the host.")
            try check(locked.warning == "ROC_SPEC is ignored in an app signed for distribution",
                      "The attempted spec did not yield one warning.")
            let settings = Settings(environment: locked.environment, spec: !locked.arguments.isEmpty)
            try check(!settings.trace && settings.storage == .standard && settings.screen == .live, "A locked launch did not use the live defaults.")

            let legacy = Settings.launchOptions(bundlePath: "/tmp/Example.app", infoDictionary: nil,
                                                 environment: ["ROC_SPEC": ""], arguments: [])
            try check(legacy.environment.isEmpty && legacy.warning == locked.warning,
                      "The legacy variable on its own did not yield the distribution warning.")
            let spec = Settings.launchOptions(bundlePath: "/tmp/Example.app", infoDictionary: nil,
                                               environment: [:], arguments: ["--spec", "fixtures"])
            try check(spec.arguments.isEmpty && spec.warning == "--spec is ignored in an app signed for distribution",
                      "An attempted spec over stdin did not yield one warning.")
            let observe = Settings.launchOptions(bundlePath: "/tmp/Example.app", infoDictionary: nil,
                                                  environment: ["ROC_HOST_OBSERVE": "full"], arguments: [arguments[0]])
            try check(observe.environment.isEmpty && observe.arguments.isEmpty && observe.warning == nil,
                      "A locked launch did not silently ignore observation options.")
        },
        Case("SettingsTests.liveDefaults") {
            let settings = Settings(environment: [:], activeProcessorCount: 4)
            try check(!settings.trace && !settings.bench && !settings.poisonAllocations && !settings.countAllocations,
                      "Default diagnostics or allocation checks were on.")
            try check(settings.assetsDir == nil && settings.appearance == .system, "The app did not use its default assets and appearance.")
            try check(settings.storage == .standard, "The app did not use standard storage.")
            try check(settings.maxFileBytes == 256 << 20 && settings.maxOutputBytes == 256 << 20, "The file or worker output ceiling was wrong.")
            try check(settings.workers == 3, "The worker pool did not leave one core for the UI.")
            try check(settings.surfaceRenderer == nil && !settings.surfaceTiming && settings.surfaceShots == nil
                      && !settings.avTiming && settings.audioDevice == nil, "A media setting overrode the default.")
            try check(settings.screen == .live && settings.alerts && settings.scale == .window
                      && settings.pointer == .live && settings.frames == .display, "The host did not use live window defaults.")
        },
        Case("SettingsTests.observingCountsAllocations") {
            let settings = Settings(environment: [:], observing: true)
            try check(settings.countAllocations && !settings.poisonAllocations,
                      "An ordinary captured launch did not count allocations independently of poisoning.")
        },
        Case("SettingsTests.specDefaults") {
            let settings = Settings(environment: [:], spec: true)
            try check(settings.countAllocations && !settings.poisonAllocations, "Specs did not count allocations independently of poisoning.")
            try check(settings.screen == .virtual && settings.scale == .fixed(2), "Specs did not use a virtual screen at 2x.")
            try check(settings.storage == .ephemeral && !settings.alerts,
                      "Specs could read saved data or block on a dialog.")
            try check(settings.clipboard == .own, "Specs could replace what the person had copied.")
            try check(!settings.opensOtherApps && !Settings.current.opensOtherApps, "A spec or a host test could open another app.")
            try check(Settings.current.clipboard == .own, "A host test could replace what the person had copied.")
            try check(settings.notifications == .own && Settings.current.notifications == .own,
                      "A spec or a host test could show the person a notification.")
            try check(settings.pointer == .scripted && settings.frames == .manual, "Specs did not use scripted input and manual frames.")
        },
        Case("SettingsTests.storageSuite") {
            let environment = ["ROC_STORAGE_SUITE": "host-tests"]
            for spec in [false, true] {
                let settings = Settings(environment: environment, spec: spec)
                try check(settings.storage == .suite("host-tests"), "The explicit storage suite lost precedence.")
                try check(settings.storageFallback == (spec ? .ephemeral : .standard), "Suite fallback did not match the launch mode.")
            }
            let headless = Settings(environment: environment, attended: false)
            try check(headless.storage == .ephemeral && headless.storageFallback == .ephemeral, "A run that no person uses would keep what it stores.")
            try check(!headless.alerts && headless.screen == .live, "Headless tests did not disable alerts independently of spec mode.")
        },
        Case("SettingsTests.workers") {
            for (word, count) in [("1", 1), ("7", 7), ("31", 31), ("32", 31),
                                  ("0", 3), ("-1", 3), ("bad", 3), ("", 3), ("18446744073709551615", 3)] {
                let settings = Settings(environment: ["ROC_WORKERS": word], activeProcessorCount: 4)
                try check(settings.workers == count, "The worker count for '\(word)' was \(settings.workers), expected \(count).")
            }
            try check(Settings(environment: [:], activeProcessorCount: 1).workers == 1, "A one-core Mac received no workers.")
            try check(Settings(environment: [:], activeProcessorCount: 32).workers == 8, "The default worker count exceeded eight.")
        },
        Case("SettingsTests.byteLimits") {
            let environment = ["ROC_MAX_FILE_BYTES": "0", "ROC_MAX_OUTPUT_BYTES": String(UInt64.max)]
            let settings = Settings(environment: environment)
            try check(settings.maxFileBytes == 0 && settings.maxOutputBytes == UInt64.max, "Byte limits lost their unsigned bounds.")
            let reversed = Settings(environment: ["ROC_MAX_FILE_BYTES": "17", "ROC_MAX_OUTPUT_BYTES": "0"])
            try check(reversed.maxFileBytes == 17 && reversed.maxOutputBytes == 0, "Byte limits lost valid overrides.")
            for word in ["", "-1", "bad", "18446744073709551616"] {
                let limits = Settings(environment: ["ROC_MAX_FILE_BYTES": word, "ROC_MAX_OUTPUT_BYTES": word])
                try check(limits.maxFileBytes == 256 << 20 && limits.maxOutputBytes == 256 << 20,
                          "Invalid byte limit '\(word)' did not fall back to 256 MiB.")
            }
        },
        Case("SettingsTests.switchesAndNames") {
            let settings = Settings(environment: [
                "ROC_TRACE": "", "ROC_BENCH": "0", "ROC_POISON": "false", "ROC_APPEARANCE": "dark",
                "ROC_ASSETS": "", "ROC_SURFACE_RENDERER": "invalid-renderer", "ROC_SURFACE_TIMING": "1",
                "ROC_SURFACE_SHOTS": "/tmp/test-frames", "ROC_AV_TIMING": "1", "ROC_AUDIO_DEVICE": "unavailable-device",
                "ROC_HOST_TOOLCHAIN": "irrelevant",
            ])
            try check(settings.trace && settings.bench && settings.poisonAllocations, "Presence-based switches required a specific value.")
            try check(!settings.development && Settings(environment: ["ROC_DEV": "1"]).development,
                      "Only ROC_DEV=1 starts a development session.")
            try check(!settings.countAllocations && settings.appearance == .dark && settings.assetsDir == "",
                      "The launch mode, dark appearance or empty asset override changed.")
            try check(settings.surfaceRenderer == "invalid-renderer" && settings.audioDevice == "unavailable-device",
                      "Settings did not defer renderer and audio-device validation to the subsystem.")
            try check(settings.surfaceTiming && settings.avTiming && settings.surfaceShots == "/tmp/test-frames",
                      "Timing or snapshot settings did not keep their overrides.")

            let light = Settings(environment: ["ROC_APPEARANCE": "light", "ROC_SURFACE_TIMING": "true", "ROC_AV_TIMING": "0"])
            try check(light.appearance == .light && !light.surfaceTiming && !light.avTiming,
                      "Light appearance or exact-value timing switches changed.")
            let invalid = Settings(environment: ["ROC_APPEARANCE": "Dark", "ROC_UNKNOWN": "1"])
            try check(invalid.appearance == .system, "An unrecognised appearance did not fall back to the system.")
        },
    ]
}
