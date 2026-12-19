struct HttpFailure {
    let message: String
    init(_ message: String) { self.message = message }
    var payload: [UInt8] { [2] + Array(message.utf8) }
}
