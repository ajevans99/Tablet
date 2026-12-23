import SQLiteCore
import SwiftUI
import TelemetryDeck

/// Usage data, sent to TelemetryDeck unless it's turned off in Settings: which features people use,
/// with the app and system versions, device model, language, and region.
///
/// Only published builds send it (``channel``). An ``Event`` has no room for text, so nothing from
/// a database, such as its name, its tables, or a query, can be sent by mistake.
enum Analytics {
    /// Everything Tablet reports. When this changes, update the privacy policy and
    /// docs/decisions/0019-usage-data.md.
    enum Event {
        case databaseOpened(isCoreData: Bool, isSnapshot: Bool, isSample: Bool)
        case databaseOpenFailed(OpenFailure.Reason)
        case viewShown(DetailMode)
        case queryRun
        case relationshipFollowed
        case rowsExported(RowFormat)
        case databasesCompared
        case mcpServerStarted

        fileprivate var name: String {
            switch self {
            case .databaseOpened: "Database.opened"
            case .databaseOpenFailed: "Database.openFailed"
            case .viewShown: "View.shown"
            case .queryRun: "Query.run"
            case .relationshipFollowed: "Relationship.followed"
            case .rowsExported: "Rows.exported"
            case .databasesCompared: "Databases.compared"
            case .mcpServerStarted: "MCPServer.started"
            }
        }

        fileprivate var parameters: EventParameters {
            switch self {
            case .databaseOpened(let isCoreData, let isSnapshot, let isSample):
                ["isCoreData": isCoreData, "isSnapshot": isSnapshot, "isSample": isSample]
            case .databaseOpenFailed(let reason): ["reason": reason.rawValue]
            case .viewShown(let mode): ["view": mode.rawValue]
            case .rowsExported(let format): ["format": format.rawValue]
            case .queryRun, .relationshipFollowed, .databasesCompared, .mcpServerStarted: [:]
            }
        }
    }

    private static let appID = "1ADD6A4D-FCCC-4AB2-933C-528E2CE1D418"
    private static let namespace = "organization.atlas-apps"

    /// Where this build was published, or `nil` for a build made from source, which sends nothing.
    static let channel: String? = {
        guard !LaunchOptions.isQuiet,
            let channel = Bundle.main.object(forInfoDictionaryKey: "TabletReleaseChannel") as? String, !channel.isEmpty
        else { return nil }
        return channel
    }()

    private static var isOn: Bool { channel != nil && Preferences.sharesUsageData }

    private static var hasStarted = false
    private static var change: Task<Void, Never>?

    /// Starts once the app comes to the front, so actions that Shortcuts runs in the background
    /// don't count as someone using Tablet.
    static func startWhenActive() {
        guard channel != nil else { return }
        #if os(macOS)
        let didBecomeActive = NSApplication.didBecomeActiveNotification
        #else
        let didBecomeActive = UIApplication.didBecomeActiveNotification
        #endif
        NotificationCenter.default.addObserver(forName: didBecomeActive, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { update() }
        }
    }

    /// Starts or stops to match the setting. Turning it off also discards what hasn't been sent.
    static func update() {
        guard let channel else { return }
        let previous = change
        change = Task(priority: .utility) {
            await previous?.value
            let isOn = isOn
            guard isOn || hasStarted else { return }
            await TelemetryDeck.setAnalyticsDisabled(!isOn)
            guard isOn, !hasStarted else { return }
            hasStarted = true
            try? await TelemetryDeck.initialize(
                configuration: .init(appID: appID, namespace: namespace), processors: processors(channel: channel))
        }
    }

    static func send(_ event: Event) {
        guard isOn else { return }
        TelemetryDeck.event(event.name, parameters: event.parameters)
    }

    /// The SDK's own list without accessibility settings, display sizes and the calendar, which
    /// Tablet has no use for.
    private static func processors(channel: String) -> [any EventProcessor] {
        [
            PreviewFilterProcessor(),
            DefaultParametersProcessor(parameters: ["channel": channel]),
            ValidationProcessor(),
            TestModeProcessor(),
            UserIdentifierProcessor(),
            SessionTrackingProcessor(),
            DeviceProcessor(),
            AppInfoProcessor(),
            LocaleProcessor(),
        ]
    }
}

/// The usage data setting, in builds that send it.
struct UsageDataSection: View {
    @AppStorage(Preferences.sharesUsageDataKey) private var sharesUsageData = true

    var body: some View {
        if Analytics.channel != nil {
            Section {
                #if os(macOS)
                Toggle("Share usage data", isOn: $sharesUsageData)
                #else
                Toggle("Share Usage Data", isOn: $sharesUsageData)
                #endif
            } footer: {
                Text(
                    "Shares which features you use, with your app and system versions, device model, language, and region. Never includes your databases, their names, or your queries. [Learn more](https://ajevans.dev/tablet/privacy/)"
                )
                #if os(macOS)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                #endif
            }
            .onChange(of: sharesUsageData) { Analytics.update() }
        }
    }
}
