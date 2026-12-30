import Foundation
import SQLiteCore
import UniformTypeIdentifiers

#if os(macOS)
import QuickLookUI
#else
import QuickLook
#endif

/// Previews SQLite databases in Finder, Files and Quick Look as an HTML page: a summary of the file, its
/// tables with their row counts and the first rows of a few. A file that isn't a database throws,
/// and Quick Look falls back to its generic preview. See `docs/decisions/0014-quick-look.md`.
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let html = Data(try await DatabasePreview.read(request.fileURL).html(localize: PreviewLocalization.text).utf8)
        return QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(width: 900, height: 700)) { _ in html }
    }
}
