import XCTest
@testable import Quotepad

/// Stands in for a server whose access token has expired and whose refresh tokens work only once.
private final class RotatingServer: URLProtocol {
    private static let lock = NSLock()
    private static var _refreshes = 0
    private static var current = "old"
    private static var refreshToken = "r0"

    static var refreshes: Int { lock.withLock { _refreshes } }
    static func reset() { lock.withLock { _refreshes = 0; current = "new0"; refreshToken = "r0" } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "todo.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = Self.body(of: request)
        // Slow enough that requests sent together overlap.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { [self] in
            let (status, reply) = request.url?.path == "/token" ? Self.token(body) : Self.call(request, body)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: reply))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private static func token(_ body: Data) -> (Int, [String: Any]) {
        lock.withLock {
            guard String(decoding: body, as: UTF8.self).contains("refresh_token=\(refreshToken)") else {
                return (400, ["error": "invalid_grant"])
            }
            _refreshes += 1
            current = "new\(_refreshes)"
            refreshToken = "r\(_refreshes)"
            return (200, ["access_token": current, "refresh_token": refreshToken, "expires_in": 3600])
        }
    }

    private static func call(_ request: URLRequest, _ body: Data) -> (Int, [String: Any]) {
        lock.withLock {
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(current)" else { return (401, [:]) }
            let id = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["id"] ?? 0
            return (200, ["jsonrpc": "2.0", "id": id, "result": ["structuredContent": ["ok": true]]])
        }
    }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(contentsOf: buffer[..<count]) }
        return data
    }
}

@MainActor
final class MCPTests: XCTestCase {
    override func setUp() async throws {
        RotatingServer.reset()
        URLProtocol.registerClass(RotatingServer.self)
    }
    override func tearDown() async throws { URLProtocol.unregisterClass(RotatingServer.self) }

    private func client(expiresAt: Date?) -> MCPClient {
        MCPClient(endpoint: URL(string: "https://todo.test/mcp")!, credentials: MCPCredentials(
            accessToken: "expired", refreshToken: "r0", expiresAt: expiresAt, clientID: "c",
            tokenEndpoint: "https://todo.test/token"))
    }

    func testOnlySecureWebAddressesAreOpened() {
        for allowed in ["https://example.com/authorize", "http://127.0.0.1:8080/authorize", "http://localhost/a", "http://[::1]:3000/a"] {
            XCTAssertTrue(OAuth.isSecureWebURL(URL(string: allowed)!), allowed)
        }
        for refused in ["http://example.com/authorize", "file:///Applications/Calculator.app", "x-apple.systempreferences:a", "https:///a", "http://localhost.example.com"] {
            XCTAssertFalse(OAuth.isSecureWebURL(URL(string: refused)!), refused)
        }
    }

    func testOverlappingCallsShareOneRefreshWhenTheTokenHasExpired() async throws {
        try await callTogether(client(expiresAt: .distantPast))
    }

    func testOverlappingCallsShareOneRefreshAfterA401() async throws {
        try await callTogether(client(expiresAt: nil))
    }

    private func callTogether(_ client: MCPClient) async throws {
        var saved: [String?] = []
        client.onCredentialsChange = { saved.append($0.refreshToken) }
        async let first = client.callTool("list_todos", [:])
        async let second = client.callTool("add_todo", [:])
        let results = try await [first, second]
        XCTAssertEqual(results.map { $0.structured["ok"] as? Bool }, [true, true])
        XCTAssertEqual(RotatingServer.refreshes, 1)
        XCTAssertEqual(saved, ["r1"])
        _ = try await client.callTool("list_todos", [:])
        XCTAssertEqual(RotatingServer.refreshes, 1)
    }
}
