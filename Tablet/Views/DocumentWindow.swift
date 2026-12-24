import AppIntents
import SQLiteCore
import SwiftUI

/// The document window: tables on the left, rows in the middle, details on the right.
struct DocumentWindow: View {
    var document: DatabaseDocument
    #if os(macOS)
    @Environment(\.openDocument) private var openDocument
    @Environment(\.dismissWindow) private var dismissWindow
    #endif

    var body: some View {
        Group {
            if let session = document.session {
                SessionView(session: session)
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
    /// Closes a database shown outside a document window, such as the sample. A document window
    /// has the system's Back button and title instead, so it leaves this `nil`.
    var close: (() -> Void)?
    #endif
    @SceneStorage("ShowsSidebar") private var showsSidebar = true
    @FocusState private var filterFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    #if os(macOS)
    private let isCompact = false
    #else
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var comparison: ComparisonModel?
    @State private var showsSettings = false
    private var isCompact: Bool { horizontalSizeClass == .compact }
    #endif

    var body: some View {
        NavigationSplitView(columnVisibility: columnVisibility) {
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
                    QueryDetailView(session: session, query: query)
                }
            }
            .modifier(FilterField(model: session.filterBar, isFocused: $filterFocused))
            .modifier(InspectorPanel(isPresented: $session.showsInspector, isSheet: isCompact) { InspectorView(session: session, isSheet: isCompact) })
            #if !os(macOS)
            // Presented from the detail column, where the More menu is: on iPhone the split view
            // collapses into a stack, and sheets attached to it don't appear. They come before
            // the editor role, which would otherwise give their bars the document's Back button.
            .alert(item: $session.alert) { alert in
                Alert(title: Text(alert.title), message: Text(alert.message))
            }
            .fileImporter(isPresented: $session.isChoosingComparisonFile, allowedContentTypes: DatabaseDocument.readableContentTypes) {
                result in
                guard case .success(let url) = result else { return }
                let model = ComparisonModel(session: session, after: url)
                // On iPhone the comparison starts at its list rather than inside the schema.
                if isCompact { model.selection = nil }
                comparison = model
            }
            .fileDialogMessage("Choose a database to compare with “\(session.database.url.lastPathComponent)”, such as a copy after a migration.")
            .fileDialogConfirmationLabel("Compare")
            .sheet(item: $comparison) { model in
                ComparisonSheet(model: model)
            }
            .sheet(isPresented: $showsSettings) {
                SettingsSheet()
            }
            // On iPad the detail column's bar holds the document's title and controls; items
            // attached to the whole split view don't appear there.
            .windowSubtitle(subtitle)
            .toolbar { toolbarContent }
            // Keeps the document's title at the leading edge, clear of the centered picker.
            .toolbarRole(.editor)
            .modifier(StandaloneBar(title: session.database.url.lastPathComponent, close: close, showsClose: false))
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
        .background { WindowStateKeeper(session: session) }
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
        SidebarView(session: session)
            .modifier(StandaloneBar(title: session.database.url.lastPathComponent, close: close, showsClose: showsClose))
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
        #if !os(macOS)
        ToolbarItem(placement: .primaryAction) {
            SessionMenu(session: session, showsSettings: $showsSettings, showsModePicker: isCompact)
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

    private var columnVisibility: Binding<NavigationSplitViewVisibility> {
        Binding {
            showsSidebar ? .all : .detailOnly
        } set: {
            showsSidebar = $0 != .detailOnly
        }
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

#if !os(macOS)
/// The title and Close button of a database shown outside a document window.
private struct StandaloneBar: ViewModifier {
    var title: String
    var close: (() -> Void)?
    var showsClose: Bool

    func body(content: Content) -> some View {
        if let close {
            content
                .navigationTitle(title)
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    if showsClose {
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
/// panel at the trailing edge of the window. On iPhone it's a sheet: the one `inspector` presents
/// there doesn't show a navigation bar.
private struct InspectorPanel<Inspector: View>: ViewModifier {
    @Binding var isPresented: Bool
    var isSheet: Bool
    @ViewBuilder var inspector: Inspector

    func body(content: Content) -> some View {
        #if os(visionOS)
        HStack(spacing: 0) {
            content
            if isPresented {
                Divider()
                inspector
                    .frame(width: 340)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.snappy, value: isPresented)
        #elseif os(macOS)
        content
            .inspector(isPresented: $isPresented) {
                inspector
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
            }
            .background { InspectorDividerLock(isLocked: !isPresented) }
        #else
        content
            .inspector(isPresented: isSheet ? .constant(false) : $isPresented) {
                // Even while it's hidden, the sheet's title and Close button would join the window's bar.
                if !isSheet {
                    inspector
                        .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
                }
            }
            .sheet(isPresented: isSheet ? $isPresented : .constant(false)) {
                inspector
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
