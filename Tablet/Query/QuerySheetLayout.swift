#if !os(macOS)
import SwiftUI

/// A query on iPhone: the SQL fills the screen, and its results come up in a sheet over it once
/// there are any.
///
/// The sheet rests at one of three heights: a bar with the counts, just below the SQL, or just
/// below the toolbar, so Run stays in reach. It gets out of the way while the SQL is edited and
/// comes back up when the query runs.
struct QuerySheetLayout: View {
    var session: DatabaseSession
    var query: QueryEditor
    @State private var position = ResultsPosition.belowSQL
    /// Where to return to when editing ends without running the query.
    @State private var positionBeforeEditing: ResultsPosition?
    @State private var textHeight: CGFloat = 0
    @State private var assistantHeight: CGFloat = 0
    @State private var editorHeight: CGFloat = 0
    /// The split view keeps this view while its sidebar covers it, where the sheet doesn't belong.
    @State private var isOnScreen = false

    var body: some View {
        VStack(spacing: 0) {
            QueryAssistantPanel(session: session, query: query)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { assistantHeight = $0 }
            SQLEditorView(
                editor: query,
                catalog: { [weak session] in session?.completionCatalog },
                bottomInset: showsResults && !query.isFocused ? heights.belowSQL : 0,
                onTextHeightChange: { textHeight = $0 }
            )
            // The results sheet covers it, and has the message for what failed to run.
            .modifier(DiagnosticOverlay(query: query, isHidden: showsResults && !query.isFocused, includesFailure: true))
        }
        // At full height the sheet covers all but the SQL's edges.
        .opacity(position == .full && session.showsResultsSheet ? 0 : 1)
        .animation(.easeInOut(duration: 0.2), value: position)
        .background {
            // The room without the keyboard, which the sheet's heights don't depend on.
            Color(.systemBackground)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { editorHeight = $0 }
                .ignoresSafeArea(.keyboard)
        }
        .onAppear { isOnScreen = true }
        .onDisappear {
            isOnScreen = false
            session.showsResultsSheet = false
        }
        .onChange(of: showsResults && isOnScreen, initial: true) { _, isShown in session.showsResultsSheet = isShown }
        .onChange(of: query.isRunning) { runningChanged() }
        .onChange(of: query.isFocused) { focusChanged() }
        .onChange(of: query.assistant.panel) { assistantChanged() }
        .onChange(of: session.export.map(ObjectIdentifier.init)) { exportChanged() }
        .sheet(isPresented: .constant(session.showsResultsSheet)) {
            QueryResultsSheet(session: session, query: query)
                .presentationDetents(heights.detents, selection: $position[in: heights])
                .presentationBackgroundInteraction(.enabled)
                .presentationContentInteraction(.scrolls)
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled()
        }
    }

    private var showsResults: Bool {
        guard !session.showsCommandPalette else { return false }
        switch query.status {
        case .failed: return true
        default: return query.isRunning || query.result != nil
        }
    }

    private var heights: ResultsPosition.Heights {
        ResultsPosition.Heights(available: editorHeight, text: textHeight + assistantHeight, isMessage: query.result == nil && !query.isRunning)
    }

    private func runningChanged() {
        guard query.isRunning else { return }
        positionBeforeEditing = nil
        if position == .bar { position = .belowSQL }
    }

    /// Makes room for the panel above the SQL.
    private func assistantChanged() {
        if query.assistant.panel != nil, position == .full { position = .belowSQL }
    }

    /// Makes room for the exported file, which shows over the rows.
    private func exportChanged() {
        guard session.export != nil else { return }
        positionBeforeEditing = nil
        if query.isFocused { Platform.dismissKeyboard() }
        if position == .bar { position = .belowSQL }
    }

    private func focusChanged() {
        if query.isFocused {
            positionBeforeEditing = position
            position = .bar
        } else if let previous = positionBeforeEditing {
            positionBeforeEditing = nil
            position = previous
        }
    }
}

/// Where the results sheet rests.
enum ResultsPosition: CaseIterable {
    case bar, belowSQL, full

    /// The heights of the positions, for an editor and its text.
    struct Heights: Hashable {
        /// Room for the sheet's own bar, with the same space below its buttons as above them.
        var bar: CGFloat = 76
        var belowSQL: CGFloat
        var full: CGFloat

        /// - Parameter isMessage: Whether there's only a message to show, which needs less room.
        init(available: CGFloat, text: CGFloat, isMessage: Bool) {
            // The system measures a sheet from a little above the bottom safe area.
            full = max(available + 14, 200).rounded()
            // Long SQL scrolls behind the sheet, and short SQL doesn't leave it nearly full height.
            belowSQL = (available - text).clamped(to: available * 0.45...available * 0.88).rounded()
            belowSQL = min(max(belowSQL, 160), isMessage ? 220 : full)
        }

        var detents: Set<PresentationDetent> { Set(ResultsPosition.allCases.map { detent($0) }) }

        func detent(_ position: ResultsPosition) -> PresentationDetent {
            switch position {
            case .bar: .height(bar)
            case .belowSQL: .height(belowSQL)
            case .full: .height(full)
            }
        }
    }

    subscript(in heights: Heights) -> PresentationDetent {
        get { heights.detent(self) }
        set { self = Self.allCases.first { heights.detent($0) == newValue } ?? self }
    }
}

/// The results in their sheet, with a bar that says how many rows there are and how long they took.
private struct QueryResultsSheet: View {
    var session: DatabaseSession
    var query: QueryEditor
    @FocusState private var filterFocused: Bool
    /// Whether there's only room for the bar, which the rows and what floats over them would overlap.
    @State private var isCollapsed = false

    var body: some View {
        NavigationStack {
            QueryResults(session: session, query: query, isInSheet: true)
                .modifier(NoticeOverlay(session: session))
                .modifier(HiddenWhenCollapsed(isCollapsed: isCollapsed))
                .modifier(
                    ResultsFilter(session: session, isAvailable: query.result != nil, isCollapsed: isCollapsed, isFocused: $filterFocused)
                )
                .navigationTitle(title)
                .windowSubtitle(subtitle)
                .toolbarTitleDisplayMode(.inline)
                // Without these, the bar takes on the document's leading title and Back button.
                .toolbarRole(.navigationStack)
                .navigationBarBackButtonHidden()
                .toolbar {
                    if query.result != nil {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Inspector", systemImage: "info.circle") { session.showsInspector = true }
                        }
                    }
                }
        }
        .onGeometryChange(for: Bool.self, of: { $0.size.height < 130 }) { isCollapsed = $0 }
        .modifier(SessionModals(session: session, isActive: true, isCompact: true))
    }

    private var title: String {
        if query.isRunning { return String(localized: "Running…") }
        if let result = query.result { return StatusBar.rowCountText(for: result.grid) }
        return String(localized: "Couldn’t Run the Query")
    }

    private var subtitle: String {
        guard !query.isRunning, let result = query.result else { return "" }
        return "\(QueryResults.timing(result.elapsed)) · \(StatusBar.columnCountText(for: result.grid))"
    }
}

/// Fades out what's below the sheet's bar as the sheet is lowered to it.
private struct HiddenWhenCollapsed: ViewModifier {
    var isCollapsed: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isCollapsed ? 0 : 1)
            .animation(.easeInOut(duration: 0.15), value: isCollapsed)
            .allowsHitTesting(!isCollapsed)
            .accessibilityHidden(isCollapsed)
    }
}

/// The filter field, as a button in the sheet's bar, once there are rows to filter.
private struct ResultsFilter: ViewModifier {
    var session: DatabaseSession
    var isAvailable: Bool
    var isCollapsed: Bool
    var isFocused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        if isAvailable {
            content
                .modifier(FilterField(model: session.filterBar, isFocused: isFocused, showsSuggestions: false))
                .overlay(alignment: .bottom) {
                    DescribedFilterButton(model: session.filterBar)
                        .modifier(HiddenWhenCollapsed(isCollapsed: isCollapsed))
                }
                .searchToolbarBehavior(.minimize)
                .toolbar { DefaultToolbarItem(kind: .search, placement: .topBarLeading) }
        } else {
            content
        }
    }
}
#endif
