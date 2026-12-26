import SQLiteCore
import SwiftUI
import UniformTypeIdentifiers

/// Says what's missing when Tablet can't read all of a database: its file went away, or it was
/// opened without its write-ahead log.
struct FileBanner: View {
    var session: DatabaseSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if !os(macOS)
    @State private var isChoosingFolder = false
    #endif

    private enum Problem: Equatable {
        case missing(DatabaseSession.MissingFile)
        /// SQLite's reason for not opening the write-ahead log.
        case snapshot(String)
    }

    private var problem: Problem? {
        session.missingFile.map(Problem.missing) ?? session.opened.fallbackReason.map(Problem.snapshot)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let problem {
                banner(problem)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.3), value: problem)
    }

    private func banner(_ problem: Problem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isWarning(problem) ? "exclamationmark.triangle.fill" : "camera.metering.center.weighted")
                .foregroundStyle(isWarning(problem) ? AnyShapeStyle(.yellow) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title(problem))
                    .font(.callout.weight(.semibold))
                Text(detail(problem))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #if !os(macOS)
                if case .snapshot = problem, offersFolderAccess {
                    Button("Allow Folder Access…") { isChoosingFolder = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .padding(.top, 4)
                }
                #endif
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .help(reason(problem))
        #if !os(macOS)
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            grant(folder)
        }
        .fileDialogDefaultDirectory(session.database.url.deletingLastPathComponent())
        .fileDialogMessage("Choose the folder that contains “\(name)”.")
        .fileDialogConfirmationLabel("Allow")
        #endif
    }

    private var name: String { session.database.url.lastPathComponent }

    private func reason(_ problem: Problem) -> String {
        if case .snapshot(let reason) = problem { reason } else { "" }
    }

    /// Whether what's on screen may not be what's in the database.
    private func isWarning(_ problem: Problem) -> Bool {
        #if os(macOS)
        if case .snapshot = problem { return session.opened.hadWALContent }
        #endif
        // On iPhone and iPad, Tablet can't see whether there's a log beside the database.
        return true
    }

    private func title(_ problem: Problem) -> String {
        switch problem {
        case .missing(.gone): String(localized: "“\(name)” Can’t Be Found")
        case .missing(.inTrash): String(localized: "“\(name)” Is in the Trash")
        case .snapshot: isWarning(problem) ? String(localized: "Recent Changes May Be Missing") : String(localized: "Showing a Snapshot")
        }
    }

    private func detail(_ problem: Problem) -> String {
        switch problem {
        case .missing(.gone):
            return String(
                localized: "It was moved or deleted while it was open, so Tablet can’t read any more of it. What’s on screen stays until you leave it.")
        case .missing(.inTrash):
            return String(localized: "Tablet can’t read any more of it. To keep using it, put it back.")
        case .snapshot:
            #if os(macOS)
            guard isWarning(problem) else {
                return String(
                    localized:
                        "There’s no “\(name)-wal” beside this database. If you moved or copied it without that file, its newest changes are missing. Changes other apps make won’t appear until you reopen it."
                )
            }
            #else
            if offersFolderAccess {
                return String(
                    localized: "The newest changes can be in “\(name)-wal”, a file beside this one. To include them, allow Tablet to read the folder.")
            }
            #endif
            return String(localized: "Tablet couldn’t read “\(name)-wal”, which has changes that aren’t in “\(name)” yet.")
        }
    }

    #if !os(macOS)
    private var offersFolderAccess: Bool { !FolderAccess.shared.covers(session.database.url) }

    private func grant(_ folder: URL) {
        let database = session.database.url
        guard FolderAccess.folder(folder, contains: database) else {
            session.presentAlert(
                String(localized: "Choose the Database’s Folder"),
                message: String(localized: "“\(folder.lastPathComponent)” doesn’t contain “\(database.lastPathComponent)”.")
            )
            return
        }
        do {
            try FolderAccess.shared.grant(folder)
        } catch {
            session.presentAlert(String(localized: "Couldn’t Allow Access to the Folder"), message: error.localizedDescription)
            return
        }
        Task { await session.reopenFromFile() }
    }
    #endif
}
