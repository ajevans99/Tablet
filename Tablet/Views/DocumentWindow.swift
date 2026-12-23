import SQLiteCore
import SwiftUI

/// The document window: tables on the left, rows in the middle, details on the right.
struct DocumentWindow: View {
    var document: DatabaseDocument
    @Environment(\.openDocument) private var openDocument
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            if let session = document.session {
                SessionView(session: session)
            } else if let failure = document.openFailure {
                ContentUnavailableView {
                    Label(failure.title, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure.message)
                } actions: {
                    Text(failure.detail)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            } else {
                ProgressView("Opening…")
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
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
    }
}

private struct SessionView: View {
    @Bindable var session: DatabaseSession
    @SceneStorage("ShowsSidebar") private var showsSidebar = true
    @FocusState private var filterFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        NavigationSplitView(columnVisibility: columnVisibility) {
            SidebarView(session: session)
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
            .inspector(isPresented: $session.showsInspector) {
                InspectorView(session: session)
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
            }
        }
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ControlGroup {
                    Button("Back", systemImage: "chevron.backward") { session.goBack() }
                        .disabled(!session.canGoBack)
                        .help("Go back to where you followed a foreign key or jumped from (⌘[)")
                    Button("Forward", systemImage: "chevron.forward") { session.goForward() }
                        .disabled(!session.canGoForward)
                        .help("Go forward again (⌘])")
                }
                .controlGroupStyle(.navigation)
            }
            ToolbarItem(placement: .principal) {
                if session.activeQuery == nil {
                    Picker("Show", selection: $session.detailMode) {
                        Label("Data", systemImage: "tablecells").tag(DetailMode.data)
                        Label("Structure", systemImage: "list.bullet.rectangle").tag(DetailMode.structure)
                        Label("Diagram", systemImage: "point.3.connected.trianglepath.dotted").tag(DetailMode.diagram)
                    }
                    .pickerStyle(.segmented)
                    .labelStyle(.titleOnly)
                    .help("Show the table’s rows, its structure, or a diagram of every table and the keys between them")
                }
            }
            // In a narrow window the toolbar drops low-priority items into its overflow menu
            // first; the inspector also has ⌃⌘I and a View menu item.
            .visibilityPriority(.high)
            ToolbarItem(placement: .primaryAction) {
                Button {
                    session.showsInspector.toggle()
                } label: {
                    Label("Inspector", systemImage: "info.circle")
                }
                .help("Show the selected row’s values and database details (⌃⌘I)")
            }
            .visibilityPriority(.low)
        }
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
        .background { WindowStateKeeper(session: session) }
        .background { WindowReader { MCPRegistry.shared.register(session, window: $0) } }
        .focusedSceneValue(\.session, session)
        .onChange(of: session.filterFocusRequests) { filterFocused = true }
        .onDisappear {
            MCPRegistry.shared.unregister(session)
            session.close()
        }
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
        parts.append(session.openMode == .immutable ? "Read-only snapshot" : "Read-only")
        if let size = session.opened.info.fileSize {
            parts.append(size.formatted(.byteCount(style: .file)))
        }
        return parts.joined(separator: " · ")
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
