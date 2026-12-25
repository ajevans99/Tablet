import AppIntents
import SQLiteCore
import SwiftUI

/// The document window: tables on the left, rows in the middle, details on the right.
struct DocumentWindow: View {
    var document: DatabaseDocument
    #if os(macOS)
    @Environment(\.openDocument) private var openDocument
    @Environment(\.dismissWindow) private var dismissWindow
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var isCompact: Bool { horizontalSizeClass == .compact }
    #endif

    var body: some View {
        Group {
            if let session = document.session {
                #if os(macOS)
                SessionView(session: session)
                #else
                SessionView(session: session, showsTitle: isCompact)
                    #if !os(visionOS)
                // The document's bar would sit above the split view's own, which has the same
                // Back button and title menu.
                .background { DocumentBarHider() }
                    #endif
                #endif
            } else if let failure = document.openFailure {
                ContentUnavailableView {
                    Label(failure.title, systemImage: "exclamationmark.triangle")
                        .symbolEffectOnAppear(.wiggle)
                } description: {
                    Text(failure.message)
                } actions: {
                    Text(failure.detail)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            } else {
                DelayedProgressView("Opening…")
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        #if os(macOS)
        .frame(minWidth: 720, minHeight: 420)
        .background {
            WindowReader { window in
                TabOpener.shared.windowDidAppear(window, showing: document.configuration.fileURL)
            }
        }
        .onAppear {
            TabOpener.shared.openDocument = openDocument
            // However the database was opened (Finder, Open Recent, the welcome window), the
            // welcome window has done its job.
            dismissWindow(id: WelcomeWindow.id)
        }
        #endif
    }
}

struct SessionView: View {
    @Bindable var session: DatabaseSession
    #if !os(macOS)
    /// Whether the rows' bar names the database, because the document's bar is hidden.
    var showsTitle = false
    /// Closes a database shown outside a document window, such as the sample. A document window
    /// has the system's Back button and title instead, so it leaves this `nil`.
    var close: (() -> Void)?
    #endif
    @FocusState private var filterFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    #if os(macOS)
    private let isCompact = false
    private let showsResultsInSheet = false
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var isCompact: Bool { horizontalSizeClass == .compact }
    /// Whether a query's results are in a sheet over its SQL. Not on an iPhone on its side, where a
    /// sheet covers the whole screen.
    private var showsResultsInSheet: Bool { isCompact && verticalSizeClass == .regular }
    #endif

    var body: some View {
        NavigationSplitView(columnVisibility: $session.showsSidebar.columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
        } detail: {
            // The table's grid stays in the hierarchy while a query shows, so coming back to it
            // keeps its scroll position.
            ZStack {
                TableDetailView(session: session)
                    .opacity(session.activeQuery == nil ? 1 : 0)
                    .allowsHitTesting(session.activeQuery == nil)
                    .accessibilityHidden(session.activeQuery != nil)
                if let query = session.activeQuery {
                    QueryDetailView(session: session, query: query, showsResultsInSheet: showsResultsInSheet)
                }
            }
            .modifier(
                WindowFilter(session: session, isCompact: isCompact, isShown: !showsResultsInSheet || session.activeQuery == nil, isFocused: $filterFocused)
            )
            .modifier(InspectorPanel(session: session, isSheet: isCompact))
            #if !os(macOS)
            // Presented from the detail column, where the More menu is: on iPhone the split view
            // collapses into a stack, and sheets attached to it don't appear. They come before
            // the editor role, which would otherwise give their bars the document's Back button.
            .modifier(SessionModals(session: session, isActive: !session.showsResultsSheet, isCompact: isCompact))
            // On iPad the detail column's bar holds the document's title and controls; items
            // attached to the whole split view don't appear there.
            .windowSubtitle(subtitle)
            .toolbar { toolbarContent }
            // Keeps the document's title at the leading edge, clear of the centered picker.
            .toolbarRole(.editor)
            .modifier(StandaloneBar(title: close != nil || showsTitle ? session.database.url.lastPathComponent : nil))
            #endif
        }
        #if os(macOS)
        .windowSubtitle(subtitle)
        .toolbar { toolbarContent }
        #endif
        .overlay(alignment: .top) {
            if session.showsCommandPalette {
                ZStack(alignment: .top) {
                    // A light scrim keeps the glass legible over the grid; clicking it dismisses.
                    Rectangle()
                        .fill(.black.opacity(colorSchemeContrast == .increased ? 0.3 : 0.12))
                        .ignoresSafeArea()
                        .onTapGesture { session.showsCommandPalette = false }
                        .accessibilityHidden(true)
                    CommandPalette(session: session)
                        .padding(.top, 64)
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: session.showsCommandPalette)
        // Bounces, wiggles and turns of symbols are motion too.
        .symbolEffectsRemoved(reduceMotion)
        .background {
            if isInScene { WindowStateKeeper(session: session) }
        }
        #if os(macOS)
        .background { WindowReader { MCPRegistry.shared.register(session, window: $0) } }
        #endif
        .focusedSceneValue(\.session, session)
        .appEntityIdentifier(session.tableEntityIdentifier)
        .onChange(of: session.filterFocusRequests) { filterFocused = true }
        .onDisappear {
            #if os(macOS)
            MCPRegistry.shared.unregister(session)
            #endif
            session.close()
        }
    }

    /// Whether the window belongs to a SwiftUI scene, which can save its state. The sample's view
    /// controller doesn't, and scene storage there only gives default values.
    private var isInScene: Bool {
        #if os(macOS)
        true
        #else
        close == nil
        #endif
    }

    #if !os(macOS)
    /// On iPad, the Back button the editor role gives the detail column closes the database.
    private var showsClose: Bool {
        #if os(visionOS)
        true
        #else
        isCompact
        #endif
    }
    #endif

    private var sidebar: some View {
        #if os(macOS)
        SidebarView(session: session)
        #else
        SidebarView(session: session, isCompact: isCompact)
            .modifier(StandaloneBar(title: close == nil ? nil : session.database.url.lastPathComponent, close: showsClose ? close : nil))
        #endif
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        #if os(macOS)
        ToolbarItem(placement: .navigation) {
            ControlGroup {
                Button("Back", systemImage: "chevron.backward") { session.goBack() }
                    .disabled(!session.canGoBack)
                    .help("Go back to the previous table or row (⌘[)")
                Button("Forward", systemImage: "chevron.forward") { session.goForward() }
                    .disabled(!session.canGoForward)
                    .help("Go forward (⌘])")
            }
            .controlGroupStyle(.navigation)
        }
        #endif
        // On iPhone the More menu holds the picker, rather than a second overflow menu.
        if !isCompact {
            ToolbarItem(placement: Self.pickerPlacement) {
                if session.activeQuery == nil {
                    DetailModePicker(selection: $session.detailMode)
                        .pickerStyle(.segmented)
                        .labelStyle(.titleOnly)
                        .help("Show the table’s rows, its structure, or a diagram of the database")
                }
            }
            // In a narrow window the toolbar drops low-priority items into its overflow menu
            // first; the inspector also has ⌃⌘I and a View menu item.
            #if !os(visionOS)
            .visibilityPriority(.high)
            #endif
        }
        #if !os(macOS)
        if let query = session.activeQuery {
            ToolbarItem(placement: .primaryAction) {
                IntelligenceMenu(session: session, query: query)
            }
            // On iPhone it's in the More menu, which leaves room for the title.
            if !isCompact {
                ToolbarItem(placement: .primaryAction) {
                    HistoryMenu(session: session, query: query)
                }
            }
        }
        #endif
        // When a query's results are in a sheet, so is the inspector's button.
        if !showsResultsInSheet || session.activeQuery == nil {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    session.showsInspector.toggle()
                } label: {
                    Label("Inspector", systemImage: "info.circle")
                }
                .help("Show or hide the inspector (⌃⌘I)")
            }
            #if !os(visionOS)
            .visibilityPriority(.low)
            #endif
        }
        #if !os(macOS)
        ToolbarItem(placement: .primaryAction) {
            SessionMenu(session: session, isCompact: isCompact)
        }
        if let query = session.activeQuery {
            #if !os(visionOS)
            ToolbarSpacer(.fixed, placement: .primaryAction)
            #endif
            ToolbarItem(placement: .primaryAction) {
                RunButton(session: session, query: query)
                    .prominentToolbarButton()
            }
        }
        #endif
    }

    /// On iPad, a principal item replaces the bar's title view, where the document's title menu
    /// still takes taps; with the editor role, secondary actions sit in the center instead.
    private static var pickerPlacement: ToolbarItemPlacement {
        #if os(macOS)
        .principal
        #else
        .secondaryAction
        #endif
    }

    private var subtitle: String {
        var parts: [String] = []
        if let query = session.activeQuery {
            parts.append(query.name)
        } else if let table = session.selectedTableName {
            let title = session.summary(for: session.selection).flatMap { session.coreData?.title(of: $0) }
            parts.append(title.map { "\($0) (\(table))" } ?? table)
        }
        if session.openMode == .immutable { parts.append("Snapshot") }
        if let size = session.opened.info.fileSize {
            parts.append(size.formatted(.byteCount(style: .file)))
        }
        return parts.joined(separator: " · ")
    }
}

#if os(iOS)
/// Hides the bar of the navigation controller the document is in. `toolbarVisibility` reaches only
/// the split view's own bars.
private struct DocumentBarHider: UIViewRepresentable {
    func makeUIView(context: Context) -> HiderView { HiderView() }

    func updateUIView(_ view: HiderView, context: Context) {}

    static func dismantleUIView(_ view: HiderView, coordinator: ()) { view.restore() }

    final class HiderView: UIView {
        private weak var controller: UINavigationController?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            // This view is outside the split view, so the first one up is the document's.
            controller =
                sequence(first: self as UIResponder, next: \.next).lazy
                .compactMap { ($0 as? UIViewController)?.navigationController }.first
            controller?.setNavigationBarHidden(true, animated: false)
        }

        func restore() {
            controller?.setNavigationBarHidden(false, animated: false)
        }
    }
}
#endif

#if !os(macOS)
/// The alerts and sheets of a database window. A view can't present one while it's presenting
/// another, so while a query's results are in a sheet, that sheet presents them instead.
struct SessionModals: ViewModifier {
    @Bindable var session: DatabaseSession
    var isActive: Bool
    var isCompact: Bool

    func body(content: Content) -> some View {
        content
            .alert(item: isActive ? $session.alert : .constant(nil)) { alert in
                Alert(title: Text(alert.title), message: Text(alert.message))
            }
            .fileImporter(
                isPresented: isActive ? $session.isChoosingComparisonFile : .constant(false),
                allowedContentTypes: DatabaseDocument.readableContentTypes, onCompletion: comparisonFileChosen
            )
            .fileDialogMessage("Choose a database to compare with “\(session.database.url.lastPathComponent)”, such as a copy after a migration.")
            .fileDialogConfirmationLabel("Compare")
            .sheet(item: isActive ? $session.comparison : .constant(nil)) { model in
                ComparisonSheet(model: model)
            }
            .sheet(isPresented: isActive ? $session.showsSettings : .constant(false)) {
                SettingsSheet()
            }
            // On iPhone the inspector is a sheet: the one `inspector` presents there doesn't show
            // a navigation bar.
            .sheet(isPresented: isActive && isCompact ? $session.showsInspector : .constant(false)) {
                InspectorView(session: session, isSheet: true)
            }
    }

    private func comparisonFileChosen(_ result: Result<URL, any Error>) {
        guard case .success(let url) = result else { return }
        let model = ComparisonModel(session: session, after: url)
        // On iPhone the comparison starts at its list rather than inside the schema.
        if isCompact { model.selection = nil }
        session.comparison = model
    }
}

/// The title and Close button of a database, where the system doesn't provide them.
private struct StandaloneBar: ViewModifier {
    var title: String?
    var close: (() -> Void)?

    func body(content: Content) -> some View {
        if let title {
            content
                .navigationTitle(title)
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    if let close {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark", action: close)
                        }
                    }
                }
        } else {
            content
        }
    }
}
#endif

/// The filter field for what the window shows. When a query's results are in a sheet, their field is
/// too, and the window has none. On iPhone the field belongs to a background view, because adding
/// and removing it around the content would rebuild the grid.
private struct WindowFilter: ViewModifier {
    var session: DatabaseSession
    var isCompact: Bool
    var isShown: Bool
    var isFocused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        if isCompact {
            content
                .background {
                    if isShown {
                        Color.clear.modifier(FilterField(model: session.filterBar, isFocused: isFocused, showsSuggestions: false))
                    }
                }
                .overlay(alignment: .bottom) {
                    if isShown { DescribedFilterButton(model: session.filterBar) }
                }
        } else {
            content.modifier(FilterField(model: session.filterBar, isFocused: isFocused))
        }
    }
}

/// Switches the detail between a table's rows, its structure and the database's diagram.
struct DetailModePicker: View {
    @Binding var selection: DetailMode

    var body: some View {
        Picker("Show", selection: $selection.playing(.selection)) {
            Label("Data", systemImage: "tablecells").tag(DetailMode.data)
            Label("Structure", systemImage: "list.bullet.rectangle").tag(DetailMode.structure)
            Label("Diagram", systemImage: "point.3.connected.trianglepath.dotted").tag(DetailMode.diagram)
        }
    }
}

extension Bool {
    /// Whether a sidebar shows, as a split view's columns.
    fileprivate var columnVisibility: NavigationSplitViewVisibility {
        get { self ? .all : .detailOnly }
        set { self = newValue != .detailOnly }
    }
}

/// Saves what the window shows with its scene, and shows it again when macOS restores the window.
private struct WindowStateKeeper: View {
    var session: DatabaseSession
    @SceneStorage("WindowState") private var saved: Data?

    var body: some View {
        Color.clear
            .onAppear {
                if let saved, let state = try? JSONDecoder().decode(WindowState.self, from: saved) {
                    session.restore(state)
                }
            }
            .onChange(of: session.windowState) { _, state in
                saved = try? JSONEncoder().encode(state)
            }
    }
}

/// The inspector beside the rows. Apple Vision Pro has no inspector column, so there it's a
/// panel at the trailing edge of the window. On iPhone it's a sheet, which ``SessionModals`` presents.
private struct InspectorPanel: ViewModifier {
    @Bindable var session: DatabaseSession
    var isSheet: Bool

    func body(content: Content) -> some View {
        #if os(visionOS)
        HStack(spacing: 0) {
            content
            if session.showsInspector {
                Divider()
                InspectorView(session: session)
                    .frame(width: 340)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.snappy, value: session.showsInspector)
        #elseif os(macOS)
        content
            .inspector(isPresented: $session.showsInspector) {
                InspectorView(session: session)
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
            }
            .background { InspectorDividerLock(isLocked: !session.showsInspector) }
        #else
        content
            .inspector(isPresented: isSheet ? .constant(false) : $session.showsInspector) {
                // Even while it's hidden, the sheet's title and Close button would join the window's bar.
                if !isSheet {
                    InspectorView(session: session)
                        .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
                }
            }
        #endif
    }
}

#if os(macOS)
/// Keeps a hidden inspector from being dragged open. Its divider then sits at the window's edge,
/// over the grid's scroll bar, so a drag meant to scroll could pull the inspector out. SwiftUI's
/// `interactiveDismissDisabled` has no effect while the inspector is hidden.
private struct InspectorDividerLock: NSViewRepresentable {
    var isLocked: Bool

    func makeNSView(context: Context) -> LockView { LockView() }

    func updateNSView(_ view: LockView, context: Context) {
        view.isLocked = isLocked
        view.apply()
    }

    final class LockView: NSView {
        var isLocked = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The split view is still being put together.
            Task { apply() }
        }

        func apply() {
            var ancestor = superview
            while let view = ancestor {
                if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController,
                    let item = controller.splitViewItems.last, item.behavior == .inspector
                {
                    item.canCollapse = !isLocked
                    return
                }
                ancestor = view.superview
            }
        }
    }
}
#endif
