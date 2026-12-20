import Foundation

@MainActor
enum FileServiceTests {
    static let cases = [
        Case("FileServiceTests.cancelInBatchAndReuseFileRequest") {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let content: [UInt8] = [1, 2, 3, 4]
            try Data(content).write(to: url)
            try ServiceTableTests.recording(.core) { host in
                let files = try require(host.fileService, "Missing file service.")
                let entry = try require(host.fileEntry(url.path), "Missing file entry.")
                let box = try require(host.pageHandles.mint(entry, as: .file), "Missing file handle.")
                defer { host.pageHandles.releaseUnsent(box) }
                let token = RocBoxU64.value(of: box)
                @MainActor func read(start: UInt64) -> [UInt8] {
                    var body: [UInt8] = [1]
                    Wire.putU64(&body, start)
                    Wire.putU64(&body, 2)
                    Wire.putU64(&body, 2)
                    return ServiceTableTests.effect(3, kind: 11, handles: [token], body: body)
                }

                var submitted: [UInt64] = []
                files.didSubmitRead = { submitted.append($0.sequence) }
                host.apply([0] + read(start: 0) + ServiceTableTests.cancel(3) + read(start: 2), layout: false)
                try check(host.pending.requests == 1, "Reusing the ID leaked or undercounted a pending claim.")
                try ServiceTableTests.wait { host.pending.requests == 0 }
                let reply = Wire.serviceAnswer(tag: 16, [3, 4], handleCount: 0, last: true)
                try check(submitted == [2] && ServiceTableTests.received == [.init(id: 3, bytes: reply)] && host.request(3) == nil,
                          "The cancelled read started on the file queue, answered, or kept its flight.")
            }
        },
    ]
}
