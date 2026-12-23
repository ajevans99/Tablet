#if os(macOS)
import AppKit
import QuartzCore
import SQLiteCore
import os

/// Scrolls the grid at a constant speed, one step per display frame, and reports how late
/// frames were. Started with `-TabletScrollBenchmark <seconds>` for the performance harness.
///
/// It measures what the app controls: how long the main thread takes to lay out, recycle and
/// fill rows for each frame. A frame counts as a hitch when it arrives later than 1.5 times
/// the display's frame interval; the hitch time ratio is the total lateness in milliseconds
/// per second of scrolling (Apple: under 5 good, 5 to 10 warning, over 10 critical).
/// Render-server hitches are measured separately with Instruments' Animation Hitches.
/// With a jump interval it also jumps to random offsets, which exercises random-access paging.
final class ScrollBenchmark: NSObject {
    private weak var scrollView: NSScrollView?
    private let model: GridModel
    private let seconds: Double
    private let speed: Double
    private let jumpInterval: Double?
    private var lastJump: CFTimeInterval?
    private var jumps = 0
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval?
    private var lastTimestamp: CFTimeInterval?
    private var frameIntervals: [Double] = []
    private var hitchMilliseconds: Double = 0
    private var hitchCount = 0
    /// When the first hitches happened, in whole milliseconds from the start. Capped, because the
    /// unified log cuts a message at about 1 KB and the harness can't parse a cut report.
    private var hitchOffsets: [Int] = []
    private static let maxReportedHitchOffsets = 16
    private var expectedInterval: Double = 1.0 / 120
    private var loadingAtStart = 0
    private var pagesAtStart = 0
    private var startOffset: CGFloat = 0
    private var direction: CGFloat = 1
    private var signpostState: OSSignpostIntervalState?
    /// Frames the window wasn't visible for. The harness rejects runs with any: an occluded
    /// window's timings say nothing about scrolling.
    private var occludedFrames = 0
    private var wasActive = false

    init(scrollView: NSScrollView, model: GridModel, seconds: Double, speed: Double, jumpInterval: Double? = nil) {
        self.scrollView = scrollView
        self.model = model
        self.seconds = seconds
        self.speed = speed
        self.jumpInterval = jumpInterval
    }

    func start(after delay: Duration) {
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            begin()
        }
    }

    private func begin() {
        guard let scrollView else { return }
        loadingAtStart = model.loadingCellsServed
        pagesAtStart = model.pageLatencies.count
        startOffset = scrollView.contentView.bounds.origin.y
        wasActive = NSApp.isActive
        signpostState = Telemetry.signposter.beginInterval("ScrollBenchmark")
        let link = scrollView.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func cancel() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let scrollView, let documentView = scrollView.documentView else { return cancel() }
        let now = link.timestamp
        let duration = link.targetTimestamp - link.timestamp
        if duration > 0 { expectedInterval = duration }
        if scrollView.window?.occlusionState.contains(.visible) != true { occludedFrames += 1 }

        if let last = lastTimestamp {
            let delta = now - last
            frameIntervals.append(delta)
            if delta > expectedInterval * 1.5 {
                hitchCount += 1
                hitchMilliseconds += (delta - expectedInterval) * 1_000
                if hitchOffsets.count < Self.maxReportedHitchOffsets {
                    hitchOffsets.append(Int(((now - (startTime ?? now)) * 1_000).rounded()))
                }
            }
            // Distance follows wall-clock time, so a late frame jumps further, like a real fling.
            let clip = scrollView.contentView
            let maxY = max(0, documentView.frame.height - clip.bounds.height)
            var y = clip.bounds.origin.y + direction * CGFloat(speed * delta)
            if let jumpInterval, now - (lastJump ?? startTime ?? now) >= jumpInterval {
                y = CGFloat.random(in: 0...maxY).rounded()
                lastJump = now
                jumps += 1
            }
            if y >= maxY {
                y = maxY
                direction = -1
            } else if y <= 0 {
                y = 0
                direction = 1
            }
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            scrollView.reflectScrolledClipView(clip)
        } else {
            startTime = now
        }
        lastTimestamp = now

        if let startTime, now - startTime >= seconds {
            finish(elapsed: now - startTime)
        }
    }

    private func finish(elapsed: Double) {
        cancel()
        if let signpostState { Telemetry.signposter.endInterval("ScrollBenchmark", signpostState) }
        let sorted = frameIntervals.sorted()
        func percentile(_ p: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))] * 1_000
        }
        let latencies = model.pageLatencies.dropFirst(pagesAtStart).map(Telemetry.milliseconds).sorted()
        let fetches = model.pageFetchTimes.dropFirst(pagesAtStart).map(Telemetry.milliseconds).sorted()
        let formats = model.formatTimes.map(Telemetry.milliseconds).sorted()
        func percentile(_ values: [Double], _ p: Double) -> Double {
            values.isEmpty ? 0 : values[min(values.count - 1, Int(Double(values.count - 1) * p))]
        }
        let rowHeight = (scrollView?.documentView as? NSTableView)?.rowHeight ?? GridDensity.regular.rowHeight
        let rowsScrolled = Int(speed * elapsed / rowHeight)
        Telemetry.report(
            "SCROLL",
            [
                "seconds": elapsed.rounded(toPlaces: 3),
                "speedPointsPerSecond": speed,
                "jumps": jumps,
                "rowsScrolledApprox": rowsScrolled,
                "frames": frameIntervals.count,
                "refreshHz": (1 / expectedInterval).rounded(toPlaces: 1),
                "screenHz": scrollView?.window?.screen?.maximumFramesPerSecond ?? 0,
                "occludedFrames": occludedFrames,
                "quiet": LaunchOptions.isQuiet,
                "active": wasActive,
                "hitches": hitchCount,
                "hitchOffsetsMs": hitchOffsets,
                "hitchTimeRatioMsPerS": (hitchMilliseconds / elapsed).rounded(toPlaces: 2),
                "frameP50Ms": percentile(0.5).rounded(toPlaces: 2),
                "frameP99Ms": percentile(0.99).rounded(toPlaces: 2),
                "frameMaxMs": (sorted.last ?? 0) * 1_000,
                "placeholderCellsShown": model.loadingCellsServed - loadingAtStart,
                "pagesLoaded": latencies.count,
                "pageLatencyP50Ms": percentile(latencies, 0.5),
                "pageLatencyP95Ms": percentile(latencies, 0.95),
                "pageLatencyMaxMs": latencies.last ?? 0,
                "pageQueryP50Ms": percentile(fetches, 0.5),
                "pageQueryMaxMs": fetches.last ?? 0,
                "pageFormatP50Ms": percentile(formats, 0.5),
                "pageFormatMaxMs": formats.last ?? 0,
                "rowCount": model.rowCount.value ?? -1,
                "rowCountExact": model.rowCount.isExact,
            ])
        if LaunchOptions.quitsWhenDone {
            NSApp.terminate(nil)
        }
    }
}
#endif
