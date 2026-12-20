import Foundation

@MainActor
enum WindowServiceTests {
    static let cases = [
        Case("WindowServiceTests.consumesTitleCommandAfterWindowGone") {
            let window = ServiceWindow(nil)
            let service = WindowService(window)
            var body: [UInt8] = []
            Wire.putStr(&body, "Unused title")
            var reader = Reader(body)
            service.command(kind: 106, handles: [], &reader, observation: nil)
            try check(reader.done && window.owner == nil, "A disappeared window left its title command unread.")
        },
    ]
}
