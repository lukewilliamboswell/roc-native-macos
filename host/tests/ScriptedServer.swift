import Foundation
import Synchronization

/// Answers every request of a session in place of the network, with what a test wrote for
/// the path of the address.
final class ScriptedServer: URLProtocol, @unchecked Sendable {
    struct Answer: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var pieces: [[UInt8]] = []
        /// Nil for a server that stops in the middle of its answer.
        var end: Result<Void, URLError>? = .success(())
    }

    private static let answers = Mutex<[String: Answer]>([:])

    static func configuration(_ answers: [String: Answer]) -> URLSessionConfiguration {
        self.answers.withLock { $0 = answers }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedServer.self]
        return configuration
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let answer = Self.answers.withLock({ $0[url.path] }),
              let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for piece in answer.pieces { client?.urlProtocol(self, didLoad: Data(piece)) }
        switch answer.end {
        case .success: client?.urlProtocolDidFinishLoading(self)
        case .failure(let error): client?.urlProtocol(self, didFailWithError: error)
        case nil: break
        }
    }
}
