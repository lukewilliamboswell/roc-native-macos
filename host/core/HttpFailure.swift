package struct HttpFailure {
    let message: String
    package init(_ message: String) { self.message = message }
    package var payload: [UInt8] { [2] + Array(message.utf8) }
}
