import SwiftUI

#if os(macOS)
import AppKit
import TabletMCP
#endif

/// Keys for preferences other than the grid's appearance, which `GridAppearance` names.
enum Preferences {
    /// Page timings in the status bar and open timings in the inspector, for diagnosing speed.
    static let showsPerformanceDetailsKey = "ShowsPerformanceDetails"
    /// Whether open databases are checked for changes other apps make; on unless turned off.
    static let refreshesOnChangeKey = "RefreshesOnChange"

    /// Read with `bool(forKey:)`, which also understands a launch argument's "NO".
    static var refreshesOnChange: Bool {
        UserDefaults.standard.object(forKey: refreshesOnChangeKey) == nil || UserDefaults.standard.bool(forKey: refreshesOnChangeKey)
    }

    /// Whether published builds send usage data; on unless turned off. See ``Analytics``.
    static let sharesUsageDataKey = "SharesUsageData"

    static var sharesUsageData: Bool {
        UserDefaults.standard.object(forKey: sharesUsageDataKey) == nil || UserDefaults.standard.bool(forKey: sharesUsageDataKey)
    }

    #if os(macOS)
    /// Whether the MCP server runs; off unless turned on.
    static let mcpServerEnabledKey = "MCPServerEnabled"
    static let mcpServerPortKey = "MCPServerPort"
    /// The access token assistants send. Made the first time the server starts.
    static let mcpServerTokenKey = "MCPServerToken"
    static let defaultMCPServerPort = 47_811
    static let mcpServerPorts = 1024...65535

    static var mcpServerEnabled: Bool { UserDefaults.standard.bool(forKey: mcpServerEnabledKey) }

    static var mcpServerPort: UInt16 {
        let port = UserDefaults.standard.integer(forKey: mcpServerPortKey)
        return UInt16(mcpServerPorts.contains(port) ? port : defaultMCPServerPort)
    }

    /// The token, made and saved if there isn't one yet.
    static var mcpServerToken: String {
        if let token = UserDefaults.standard.string(forKey: mcpServerTokenKey), !token.isEmpty { return token }
        let token = TabletMCPService.makeToken()
        UserDefaults.standard.set(token, forKey: mcpServerTokenKey)
        return token
    }
    #endif
}

#if os(macOS)
/// Tablet > Settings (⌘,). Row density and alternating rows are also in the View menu.
struct SettingsView: View {
    @AppStorage(GridAppearance.densityKey) private var density = GridDensity.regular
    @AppStorage(GridAppearance.alternatesRowsKey) private var alternatesRows = false
    @AppStorage(Preferences.showsPerformanceDetailsKey) private var showsPerformanceDetails = false
    @AppStorage(Preferences.refreshesOnChangeKey) private var refreshesOnChange = true
    @AppStorage(Preferences.mcpServerEnabledKey) private var mcpServerEnabled = false
    @AppStorage(Preferences.mcpServerPortKey) private var mcpServerPort = Preferences.defaultMCPServerPort

    var body: some View {
        Form {
            Section("Rows") {
                Picker("Row density", selection: $density) {
                    ForEach(GridDensity.allCases) { density in
                        Text(density.title).tag(density)
                    }
                }
                Toggle("Alternating row colors", isOn: $alternatesRows)
            }
            Section {
                Toggle("Show changes other apps make", isOn: $refreshesOnChange)
            } footer: {
                Text(
                    "When another app changes an open database, Tablet reloads the visible rows and keeps your place. Databases opened as snapshots, without their write-ahead log, don’t update."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            MCPServerSection(isEnabled: $mcpServerEnabled, port: $mcpServerPort)
            Section {
                Toggle("Show performance details", isOn: $showsPerformanceDetails)
            } footer: {
                Text("Shows page load times in the status bar and database open times in the inspector.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            UsageDataSection()
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Settings > MCP Server: lets AI assistants on this Mac read the open databases.
private struct MCPServerSection: View {
    @Binding var isEnabled: Bool
    @Binding var port: Int
    @State private var portText = ""
    @State private var confirmsTokenReset = false
    private var controller: MCPServerController { .shared }

    var body: some View {
        Section {
            Toggle("Let AI assistants read open databases", isOn: $isEnabled)
            if isEnabled {
                LabeledContent("Status") {
                    status
                }
                LabeledContent("Port") {
                    TextField("Port", text: $portText, prompt: Text(String(Preferences.defaultMCPServerPort)))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .onSubmit(applyPort)
                }
                LabeledContent("Set up an assistant") {
                    HStack {
                        Button("Copy JSON") { copy(controller.configurationJSON) }
                            .help("Copy an mcpServers entry, including the access token, for an assistant’s configuration file")
                        Button("Copy Claude Code Command") { copy(controller.claudeCodeCommand) }
                            .help("Copy a claude mcp add command, including the access token, to paste in Terminal")
                    }
                }
                LabeledContent("Access token") {
                    Button("Reset Token…") { confirmsTokenReset = true }
                        .help("Create a new access token. Assistants that use the old token can no longer connect.")
                }
            }
        } header: {
            Text("MCP Server")
        } footer: {
            Text(
                "Assistants such as Claude Code, Codex, and VS Code can list open databases, read their schemas, run read-only queries, see the rows you select, and show tables or queries in Tablet. Only apps on this Mac with the access token can connect, and they can’t change any database."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { portText = String(port) }
        .onChange(of: isEnabled) { controller.update() }
        .onChange(of: port) {
            portText = String(port)
            controller.update()
        }
        .confirmationDialog("Reset the access token?", isPresented: $confirmsTokenReset) {
            Button("Reset Token", role: .destructive) { controller.resetToken() }
        } message: {
            Text("Assistants that use the current token need the new configuration to connect.")
        }
    }

    @ViewBuilder private var status: some View {
        switch controller.status {
        case .off, .starting:
            Text("Starting…").foregroundStyle(.secondary)
        case .running(let url):
            Text(url.absoluteString)
                .font(.callout.monospaced())
                .textSelection(.enabled)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .labelStyle(.titleAndIcon)
        }
    }

    private func applyPort() {
        guard let value = Int(portText.trimmingCharacters(in: .whitespaces)), Preferences.mcpServerPorts.contains(value) else {
            portText = String(port)
            NSSound.beep()
            return
        }
        port = value
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
#endif
