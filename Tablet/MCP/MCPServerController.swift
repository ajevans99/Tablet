#if os(macOS)
import AppKit
import Network
import Observation
import TabletMCP

/// Runs Tablet's MCP server while Settings > MCP Server has it on.
@Observable
final class MCPServerController {
    static let shared = MCPServerController()

    enum Status: Equatable {
        case off
        case starting
        case running(URL)
        case failed(String)
    }

    private(set) var status = Status.off

    private struct Configuration: Equatable {
        var port: UInt16
        var token: String
    }

    @ObservationIgnored private var configuration: Configuration?
    @ObservationIgnored private var service: TabletMCPService?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Starts, restarts or stops the server to match the settings. Called at launch and when
    /// they change.
    func update() {
        let wanted =
            Preferences.mcpServerEnabled
            ? Configuration(port: Preferences.mcpServerPort, token: Preferences.mcpServerToken) : nil
        guard wanted != configuration else { return }
        configuration = wanted
        let previous = task
        task = Task {
            // One change at a time, so a restart on the same port waits for the old server to let go.
            await previous?.value
            if let service {
                self.service = nil
                await service.stop()
            }
            guard let wanted, !Task.isCancelled else {
                status = .off
                return
            }
            status = .starting
            do {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
                let started = try await TabletMCPService.start(
                    host: AppMCPHost(), port: wanted.port, token: wanted.token, version: version)
                service = started
                status = .running(started.endpoint)
                Analytics.send(.mcpServerStarted)
            } catch {
                status = .failed(Self.message(for: error, port: wanted.port))
            }
        }
    }

    /// Replaces the access token, so assistants set up with the old one can no longer connect.
    func resetToken() {
        UserDefaults.standard.set(TabletMCPService.makeToken(), forKey: Preferences.mcpServerTokenKey)
        update()
    }

    /// The URL assistants connect to, whether or not the server is running.
    var endpoint: String { "http://127.0.0.1:\(Preferences.mcpServerPort)\(TabletMCPService.path)" }

    /// The `mcpServers` entry most assistants' configuration files take (Claude, Cursor, Copilot).
    var configurationJSON: String {
        """
        {
          "mcpServers": {
            "tablet": {
              "type": "http",
              "url": "\(endpoint)",
              "headers": {
                "Authorization": "Bearer \(Preferences.mcpServerToken)"
              }
            }
          }
        }
        """
    }

    var claudeCodeCommand: String {
        "claude mcp add --transport http tablet \(endpoint) --header \"Authorization: Bearer \(Preferences.mcpServerToken)\""
    }

    private static func message(for error: any Error, port: UInt16) -> String {
        if case .posix(let code) = error as? NWError {
            switch code {
            case .EADDRINUSE: return String(localized: "Another app is using port \(String(port)). Choose a different port.")
            case .EACCES, .EPERM: return String(localized: "Tablet doesn’t have permission to use port \(String(port)).")
            default: break
            }
        }
        return error.localizedDescription
    }
}
#endif
