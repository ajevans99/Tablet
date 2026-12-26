#if !os(macOS)
import SwiftUI

/// An export over the rows it came from: its progress if it takes a while, then the file to share.
/// On the Mac it's in the status bar, and the file is wherever it was saved.
struct ExportCard: View {
    var job: ExportJob
    var dismiss: () -> Void
    /// Most exports finish before there's any progress worth showing.
    @State private var isTakingLong = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// At the largest sizes, Share goes on a line of its own to leave room for the file's name.
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ZStack {
            if job.state != .running || isTakingLong {
                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        icon
                        switch job.state {
                        case .running: progress
                        case .finished(let rows): file(rows: rows)
                        }
                    }
                    if job.state != .running, typeSize.isAccessibilitySize {
                        shareButton
                            .padding(.trailing, 8)
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 8)
                .padding(.vertical, 10)
                .frame(maxWidth: 440)
                #if os(iOS)
                // The rows behind would otherwise show through the file's name.
                .background(Color(.secondarySystemBackground).opacity(0.94), in: .rect(cornerRadius: 26))
                #endif
                .panelGlass(in: .rect(cornerRadius: 26))
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.3), value: job.state)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.3), value: isTakingLong)
        .task {
            guard (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
            isTakingLong = true
        }
    }

    private var icon: some View {
        Image(systemName: job.state == .running ? "arrow.up.doc" : "checkmark.circle.fill")
            .font(.title2)
            .foregroundStyle(job.state == .running ? AnyShapeStyle(.secondary) : AnyShapeStyle(.green))
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }

    @ViewBuilder private var progress: some View {
        VStack(alignment: .leading, spacing: 5) {
            fileName
            if let expected = job.expectedRows, expected > 0 {
                ProgressView(value: min(Double(job.rowsWritten) / Double(expected), 1))
                detail(Text("\(job.rowsWritten.formatted()) of \(expected.formatted()) rows"))
            } else {
                detail(Text("\(job.rowsWritten.formatted()) rows so far"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        CloseButton(title: "Stop Export") { job.cancel() }
    }

    @ViewBuilder private func file(rows: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            fileName
            detail(
                Text(
                    [rows == 1 ? "1 row" : "\(rows.formatted()) rows", job.fileSize]
                        .compactMap(\.self).joined(separator: " · ")))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        if !typeSize.isAccessibilitySize {
            shareButton
                .fixedSize()
        }
        CloseButton(title: "Close", action: dismiss)
    }

    private var shareButton: some View {
        ShareLink(item: job.url) {
            Label("Share", systemImage: "square.and.arrow.up")
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 30)
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
    }

    private var fileName: some View {
        Text(job.url.lastPathComponent)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private func detail(_ text: Text) -> some View {
        text
            .font(.footnote)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

/// A plain X with a full-size target.
private struct CloseButton: View {
    var title: LocalizedStringKey
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "xmark")
                .labelStyle(.iconOnly)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
#endif
