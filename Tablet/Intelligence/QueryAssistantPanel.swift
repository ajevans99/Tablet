import SwiftUI

/// Describes or explains the query with Apple Intelligence. Shows nothing without it.
struct IntelligenceMenu: View {
    var session: DatabaseSession
    var query: QueryEditor

    var body: some View {
        if Intelligence.isAvailable {
            Menu("Apple Intelligence", systemImage: "apple.intelligence") {
                Button(
                    query.statementToChange == nil ? String(localized: "Describe a Query") : String(localized: "Describe a Change"), systemImage: "text.bubble"
                ) {
                    query.assistant.showRequest()
                }
                Button("Explain Query", systemImage: "text.magnifyingglass") { session.explainQuery(query) }
                    .disabled(query.isBlank)
            }
            .help("Describe the rows you want, or explain this query, with Apple Intelligence")
        }
    }
}

/// The panel above the SQL where someone describes the rows they want, or reads what the SQL does.
struct QueryAssistantPanel: View {
    var session: DatabaseSession
    var query: QueryEditor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if let panel = query.assistant.panel, Intelligence.isAvailable {
                VStack(spacing: 0) {
                    switch panel {
                    case .request: QueryRequestField(session: session, query: query)
                    case .explanation: QueryExplanation(assistant: query.assistant)
                    }
                    Divider()
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: query.assistant.panel)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: query.assistant.status)
    }
}

private struct QueryRequestField: View {
    var session: DatabaseSession
    var query: QueryEditor
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var assistant = query.assistant
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "apple.intelligence")
                    .foregroundStyle(.secondary)
                    .symbolEffect(.breathe, isActive: assistant.isWorking)
                    .accessibilityHidden(true)
                TextField(prompt, text: $assistant.request)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .submitLabel(.go)
                    .disabled(assistant.isWorking)
                    .onSubmit { writeButtonTapped() }
                    .writingToolsBehavior(.disabled)
                if assistant.isWorking {
                    Button("Stop", systemImage: "stop.circle.fill") { assistant.stop() }
                } else if assistant.request.isEmpty {
                    CloseButton { assistant.panel = nil }
                } else {
                    Button("Write Query", systemImage: "arrow.up.circle.fill") { writeButtonTapped() }
                        .foregroundStyle(.tint)
                }
            }
            if case .failed(let message) = assistant.status {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .assistantPanelStyle()
        .onChange(of: assistant.focusRequests, initial: true) {
            guard assistant.focusRequests != assistant.metFocusRequests else { return }
            assistant.metFocusRequests = assistant.focusRequests
            isFocused = true
        }
        #if os(macOS)
        .onExitCommand { assistant.panel = nil }
        #endif
    }

    private var prompt: LocalizedStringKey {
        if query.assistant.isWorking { return "Writing…" }
        return query.statementToChange == nil ? "Describe the rows you want" : "Describe a change"
    }

    private func writeButtonTapped() {
        isFocused = false
        session.writeQuery(query)
    }
}

private struct QueryExplanation: View {
    var assistant: QueryAssistant

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "apple.intelligence")
                .foregroundStyle(.secondary)
                .symbolEffect(.breathe, isActive: assistant.isWorking)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if case .failed(let message) = assistant.status {
                    Text(message)
                        .foregroundStyle(.secondary)
                } else if assistant.explanation.isEmpty {
                    Text("Reading the query…")
                        .foregroundStyle(.secondary)
                } else {
                    Text(assistant.explanation)
                        .textSelection(.enabled)
                    Text("Apple Intelligence can make mistakes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            CloseButton { assistant.panel = nil }
        }
        .assistantPanelStyle()
    }
}

private struct CloseButton: View {
    var action: () -> Void

    var body: some View {
        Button("Close", systemImage: "xmark.circle.fill", action: action)
            .foregroundStyle(.tertiary)
            .help("Close")
    }
}

extension View {
    fileprivate func assistantPanelStyle() -> some View {
        labelStyle(.iconOnly)
            .buttonStyle(.plain)
            #if os(macOS)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
            #else
        .imageScale(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
            #endif
            .background(.bar)
    }
}
