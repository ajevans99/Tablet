public import Foundation
import MCP
import Synchronization

/// Tablet's MCP server: the tools of ``TabletTools`` over Streamable HTTP at
/// `http://127.0.0.1:<port>/mcp`.
///
/// One ``MCP/StatelessHTTPServerTransport`` serves clients of both protocol eras: 2026-07-28
/// clients send each request on its own, and older clients' `initialize` is answered without
/// a session, since the tools keep no state between calls.
///
/// Requests must come from this Mac (the server listens on the loopback interface), must not
/// come from a web page (``MCP/OriginValidator`` refuses other origins, which also stops DNS
/// rebinding), and must carry the access token as `Authorization: Bearer <token>`, so another
/// app can't read the databases open in Tablet without the token.
public final class TabletMCPService: Sendable {
    public static let path = "/mcp"

    private let http: LocalHTTPServer
    private let server: Server

    public var port: UInt16 { http.port }
    public var endpoint: URL { URL(string: "http://127.0.0.1:\(port)\(Self.path)")! }

    private init(http: LocalHTTPServer, server: Server) {
        self.http = http
        self.server = server
    }

    /// Starts serving on `port` (0 for any free port). Throws if the port can't be used.
    public static func start(
        host: any TabletMCPHost,
        port: UInt16,
        token: String,
        version: String,
        timeout: Duration = .seconds(30)
    ) async throws -> TabletMCPService {
        let server = Server(
            info: Implementation(name: "tablet", version: version, title: "Tablet"),
            instructions: """
                Tablet is a read-only SQLite browser on the user’s Mac. These tools read the databases open in its windows: \
                list_databases first, then list_tables and describe_table to learn a schema, and run_query to read rows. \
                get_selection tells you which rows the user means by “this” or “these”. show_in_tablet shows a table, \
                filter or query in the user’s window. Nothing can write to a database.
                """,
            capabilities: [.tools(listChanged: false)]
        )
        await TabletTools(host: host, timeout: timeout).register(on: server)

        // The port the validators allow is the one bound, which is only known after binding;
        // requests that arrive before the transport is ready are refused.
        let transport = Mutex<StatelessHTTPServerTransport?>(nil)
        let http = try await LocalHTTPServer.start(port: port) { request in
            guard request.path == Self.path else {
                return .error(statusCode: 404, .invalidRequest("Not found: Tablet serves MCP at \(Self.path)"))
            }
            guard let transport = transport.withLock({ $0 }) else {
                return .error(statusCode: 503, .internalError("Starting"))
            }
            return await transport.handleRequest(request)
        }
        let stateless = StatelessHTTPServerTransport(validators: [
            OriginValidator.localhost(port: Int(http.port)),
            AccessTokenValidator(token: token),
            AcceptHeaderValidator(mode: .requiresJSON),
            ContentTypeValidator(),
            ProtocolVersionValidator(),
        ])
        do {
            try await server.start(transport: stateless)
        } catch {
            await http.stop()
            throw error
        }
        transport.withLock { $0 = stateless }
        return TabletMCPService(http: http, server: server)
    }

    /// Stops listening, ends requests in flight and stops the server.
    public func stop() async {
        await http.stop()
        await server.stop()
    }

    /// A new random access token: 32 bytes, base64url.
    public static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Requires `Authorization: Bearer <token>`, compared in constant time.
struct AccessTokenValidator: HTTPRequestValidator {
    let token: String

    func validate(_ request: MCP.HTTPRequest, context: HTTPValidationContext) async -> MCP.HTTPResponse? {
        let header = request.value(forHeader: "Authorization") ?? ""
        let scheme = "bearer "
        if header.count > scheme.count, header.prefix(scheme.count).lowercased() == scheme,
            Self.constantTimeEquals(Array(header.dropFirst(scheme.count).utf8), Array(token.utf8))
        {
            return nil
        }
        var response = MCP.HTTPResponse.error(
            statusCode: 401,
            .invalidRequest("Missing or invalid access token. Copy the configuration from Tablet > Settings > MCP Server.")
        )
        response.headers["WWW-Authenticate"] = "Bearer realm=\"Tablet\""
        return response
    }

    static func constantTimeEquals(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        var difference = UInt8(truncatingIfNeeded: a.count ^ b.count)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            difference |= x ^ y
        }
        return difference == 0 && a.count == b.count
    }
}
