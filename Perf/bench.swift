#!/usr/bin/env swift
import Darwin
import Foundation

// Tablet performance harness. Launches the app against a fixture, reads the `TABLET_*` lines it
// logs, and checks them against the budgets. Exits with status 1 when a budget is missed.
// No dependencies beyond Xcode's Swift. `Perf/check.sh` runs the whole regression check.
//
//   swift Perf/bench.swift open   <Tablet.app> <db> [--runs N] [--cold] [--table T] [--foreground]
//   swift Perf/bench.swift scroll <Tablet.app> <db> [--table T] [--speeds 6000,20000] [--seconds 6] [--jump S] [--repeat N]
//                                 [--sort "column [desc]"] [--filter text] [--foreground]
//   swift Perf/bench.swift evict  <file>...    drop a file's pages from the unified buffer cache
//   swift Perf/bench.swift resident <file>...  report how much of a file is in the page cache
//
// Launches are quiet unless you pass --foreground: the app gets no Dock icon or focus, and its
// window is nearly transparent and ignores the mouse, so you can keep using the Mac. The window
// stays on screen because the scroll timings are only meaningful for a window the system really
// renders; a scroll run whose window was occluded, or whose display link ran below the screen's
// refresh rate, is rejected. Your own work on the Mac still adds noise to the numbers.
//
// (Keep the imports directly under the shebang: swift-format joins a shebang with a comment on
// the next line.)

/// Budget 1: launch to first rows on screen, every run.
let budgetOpenMs = 1_000.0
/// Budget 2, "no scroll hitches": hitch time per second of scrolling must stay in the range Apple
/// calls good. A single dropped frame from system noise doesn't fail the check; sustained jank does.
let budgetHitchMsPerSecond = 5.0
let subsystem = "io.github.ajevans99.Tablet"

// MARK: - Page cache

/// Evicts a file from the page cache without root: map it, invalidate the mapping's pages
/// (`msync(MS_INVALIDATE)`, as vmtouch does on Darwin), and verify with `mincore`.
func withMapping<T>(_ path: String, _ body: (UnsafeMutableRawPointer, Int) -> T) -> T? {
    let fd = open(path, O_RDONLY)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_size > 0 else { return nil }
    let length = Int(info.st_size)
    guard let base = mmap(nil, length, PROT_READ, MAP_SHARED, fd, 0), base != MAP_FAILED else { return nil }
    defer { munmap(base, length) }
    return body(base, length)
}

func residentFraction(_ path: String) -> Double? {
    withMapping(path) { base, length in
        let pageSize = Int(getpagesize())
        let pages = (length + pageSize - 1) / pageSize
        var vector = [CChar](repeating: 0, count: pages)
        guard mincore(base, length, &vector) == 0 else { return -1 }
        let resident = vector.reduce(0) { $0 + (($1 & 1) != 0 ? 1 : 0) }
        return Double(resident) / Double(pages)
    }
}

func evict(_ path: String) -> Bool {
    withMapping(path) { base, length in msync(base, length, MS_INVALIDATE) == 0 } ?? false
}

func percent(_ fraction: Double?) -> String {
    guard let fraction, fraction >= 0 else { return "n/a" }
    return String(format: "%.2f%%", fraction * 100)
}

// MARK: - Launching and logs

struct Options {
    var positional: [String] = []
    var runs = 5
    var cold = false
    var table: String?
    var speeds: [Double] = [6_000, 20_000, 60_000]
    var seconds = 6.0
    var jump: Double?
    var repeats = 1
    var sort: String?
    var filter: String?
    var foreground = false

    init(_ arguments: ArraySlice<String>) {
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "--runs": runs = Int(iterator.next() ?? "") ?? runs
            case "--cold": cold = true
            case "--table": table = iterator.next()
            case "--speeds": speeds = (iterator.next() ?? "").split(separator: ",").compactMap { Double($0) }
            case "--seconds": seconds = Double(iterator.next() ?? "") ?? seconds
            case "--jump": jump = Double(iterator.next() ?? "")
            case "--repeat": repeats = max(1, Int(iterator.next() ?? "") ?? repeats)
            case "--sort": sort = iterator.next()
            case "--filter": filter = iterator.next()
            case "--foreground": foreground = true
            default: positional.append(argument)
            }
        }
    }
}

@discardableResult
func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 120) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return (-1, "") }
    let deadline = Date.now.addingTimeInterval(timeout)
    var data = Data()
    let reader = Thread {
        data = pipe.fileHandleForReading.readDataToEndOfFile()
    }
    reader.start()
    while process.isRunning, Date.now < deadline { usleep(20_000) }
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
    while reader.isExecuting { usleep(1_000) }
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// Launches a fresh instance, waits for it to quit (`-TabletQuitWhenDone`), and returns the
/// `TABLET_*` reports it logged, keyed by name. Quiet unless `foreground`: `open -g` doesn't
/// bring the app forward, and `-TabletQuiet` keeps its window out of the way (see QuietMode).
func launch(app: String, database: String, arguments: [String], foreground: Bool) -> [String: [[String: Any]]] {
    let start = Date.now.addingTimeInterval(-1)
    // `open -a` doesn't resolve relative paths such as `.build/…/Tablet.app`.
    let appPath = URL(filePath: app).standardizedFileURL.path(percentEncoded: false)
    let opened = run(
        "/usr/bin/open",
        (foreground ? [] : ["-g"])
            + [
                "-n", "-W", "-a", appPath, database, "--args",
                "-TabletQuitWhenDone", "YES",
                "-NSQuitAlwaysKeepsWindows", "NO",
                "-ApplePersistenceIgnoreState", "YES",
            ] + (foreground ? [] : ["-TabletQuiet", "YES"]) + arguments)
    if opened.status != 0 {
        print("  open -a \(appPath) failed with status \(opened.status)")
    }
    usleep(500_000)
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let output = run(
        "/usr/bin/log",
        [
            "show", "--style", "ndjson", "--start", formatter.string(from: start),
            "--predicate", "subsystem == \"\(subsystem)\"",
        ]
    ).output
    var reports: [String: [[String: Any]]] = [:]
    for line in output.split(separator: "\n") {
        guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
            let message = event["eventMessage"] as? String,
            message.hasPrefix("TABLET_"),
            let space = message.firstIndex(of: " "),
            let fields = try? JSONSerialization.jsonObject(with: Data(message[message.index(after: space)...].utf8)) as? [String: Any]
        else { continue }
        let name = String(message[message.index(message.startIndex, offsetBy: 7)..<space])
        reports[name, default: []].append(fields)
    }
    if reports["QUIET_WINDOW"]?.contains(where: { ($0["active"] as? Bool) == true }) == true {
        print("  note: the quiet launch became the active app")
    }
    return reports
}

func launchMode(_ options: Options) -> String {
    options.foreground ? "in the foreground" : "quietly (pass --foreground to show windows)"
}

func number(_ value: Any?) -> Double { (value as? NSNumber)?.doubleValue ?? .nan }

func median(_ values: [Double]) -> Double {
    let sorted = values.filter { !$0.isNaN }.sorted()
    guard !sorted.isEmpty else { return .nan }
    return sorted.count.isMultiple(of: 2)
        ? (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        : sorted[sorted.count / 2]
}

func ms(_ value: Double) -> String { value.isNaN ? "–" : String(format: "%.1f ms", value) }

func sidecars(of path: String) -> [String] {
    ["", "-wal", "-shm", "-journal"].map { path + $0 }.filter { FileManager.default.fileExists(atPath: $0) }
}

// MARK: - Commands

/// Returns whether every run met the open budget.
func openBenchmark(_ options: Options) -> Bool {
    guard options.positional.count == 2 else { usage() }
    let (app, database) = (options.positional[0], options.positional[1])
    let size = (try? FileManager.default.attributesOfItem(atPath: database)[.size] as? Int) ?? 0
    print(
        "Opening \((database as NSString).lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))), \(options.runs) runs, \(options.cold ? "cold" : "warm") page cache, \(launchMode(options))"
    )
    var launchToRows: [Double] = []
    var documentToRows: [Double] = []
    var readerTotals: [Double] = []
    var failedRuns = 0
    for index in 1...options.runs {
        var residency = ""
        if options.cold {
            for file in sidecars(of: database) { _ = evict(file) }
            residency = " resident before=\(percent(residentFraction(database)))"
        }
        var arguments: [String] = []
        if let table = options.table { arguments += ["-TabletSelectTable", table] }
        let reports = launch(app: app, database: database, arguments: arguments, foreground: options.foreground)
        guard let first = reports["FIRST_ROWS"]?.last else {
            print("  run \(index): no TABLET_FIRST_ROWS (failed: \(reports["OPEN_FAILED"]?.last ?? [:]))")
            failedRuns += 1
            continue
        }
        let steps = first["openStepsMs"] as? [String: Any] ?? [:]
        let readerTotal = steps.values.map(number).reduce(0, +)
        launchToRows.append(number(first["sinceProcessStartMs"]))
        documentToRows.append(number(first["sinceDocumentCreatedMs"]))
        readerTotals.append(readerTotal)
        let stepText = steps.sorted { $0.key < $1.key }.map { "\($0.key)=\(String(format: "%.1f", number($0.value)))" }.joined(separator: " ")
        print(
            "  run \(index): launch→rows \(ms(launchToRows.last!))  document→rows \(ms(documentToRows.last!))  reader \(ms(readerTotal)) [\(stepText)] table=\(first["table"] ?? "?")\(residency)"
        )
    }
    let worst = launchToRows.max() ?? .nan
    print("  median: launch→rows \(ms(median(launchToRows)))  document→rows \(ms(median(documentToRows)))  reader \(ms(median(readerTotals)))")
    let passed = failedRuns == 0 && worst <= budgetOpenMs
    let failures = failedRuns == 0 ? "" : ", \(failedRuns) run(s) reported no rows"
    print("  budget \(ms(budgetOpenMs)) launch→rows: \(passed ? "PASS" : "FAIL") (worst \(ms(worst))\(failures))")
    return passed
}

/// Returns whether every speed met the hitch budget. With `--repeat N`, each speed runs N times
/// and the budget applies to the median, so one noisy run (an isolated dropped frame from the
/// rest of the system) doesn't fail the check, but a regression that hitches every run does.
func scrollBenchmark(_ options: Options) -> Bool {
    guard options.positional.count == 2 else { usage() }
    let (app, database) = (options.positional[0], options.positional[1])
    print(
        "Scrolling \((database as NSString).lastPathComponent) for \(options.seconds) s per run, \(options.repeats) run(s) per speed, \(launchMode(options))"
    )
    var passed = true
    for speed in options.speeds {
        var arguments = [
            "-TabletScrollBenchmark", String(options.seconds),
            "-TabletScrollSpeed", String(speed),
        ]
        if let table = options.table { arguments += ["-TabletSelectTable", table] }
        if let jump = options.jump { arguments += ["-TabletScrollJumpInterval", String(jump)] }
        if let sort = options.sort { arguments += ["-TabletSort", sort] }
        if let filter = options.filter { arguments += ["-TabletFilter", filter] }
        var ratios: [Double] = []
        for _ in 1...options.repeats {
            let reports = launch(app: app, database: database, arguments: arguments, foreground: options.foreground)
            guard let scroll = reports["SCROLL"]?.last else {
                print("  \(Int(speed)) pt/s: no TABLET_SCROLL report")
                passed = false
                continue
            }
            print(
                String(
                    format:
                        "  %6d pt/s @ %.0f Hz: hitches %d, hitch time %.2f ms/s, frames p50 %.2f / p99 %.2f / max %.2f ms, pages %d (latency p50 %.1f / p95 %.1f / max %.1f ms), placeholders %d, jumps %d",
                    Int(speed), number(scroll["refreshHz"]), Int(number(scroll["hitches"])), number(scroll["hitchTimeRatioMsPerS"]),
                    number(scroll["frameP50Ms"]), number(scroll["frameP99Ms"]), number(scroll["frameMaxMs"]),
                    Int(number(scroll["pagesLoaded"])), number(scroll["pageLatencyP50Ms"]), number(scroll["pageLatencyP95Ms"]),
                    number(scroll["pageLatencyMaxMs"]), Int(number(scroll["placeholderCellsShown"])), Int(number(scroll["jumps"]))
                ))
            // Timings only count when the window was on screen for every frame and the display
            // link kept the screen's pace; otherwise the run measured a throttled window.
            // Builds from before this check don't report these fields; they're accepted as before.
            let occluded = (scroll["occludedFrames"] as? NSNumber)?.intValue ?? 0
            let refresh = number(scroll["refreshHz"])
            let screen = number(scroll["screenHz"])
            if occluded > 0 || refresh < screen * 0.9 {
                print(
                    String(
                        format: "  %6d pt/s: rejected, the window was occluded for %d frames or ran at %.0f of %.0f Hz; retry, or use --foreground",
                        Int(speed), occluded, refresh, screen))
                passed = false
                continue
            }
            ratios.append(number(scroll["hitchTimeRatioMsPerS"]))
        }
        let typical = median(ratios)
        if !(typical < budgetHitchMsPerSecond) {
            passed = false
        }
        if options.repeats > 1 {
            print(String(format: "  %6d pt/s median hitch time %.2f ms/s", Int(speed), typical))
        }
    }
    print("  Apple's guidance: < 5 ms/s is good, 5–10 ms/s is noticeable, > 10 ms/s is critical.")
    print("  budget < \(budgetHitchMsPerSecond) ms/s median hitch time at every speed: \(passed ? "PASS" : "FAIL")")
    return passed
}

func usage() -> Never {
    print(
        """
        usage:
          swift Perf/bench.swift open   <Tablet.app> <db> [--runs N] [--cold] [--table T] [--foreground]
          swift Perf/bench.swift scroll <Tablet.app> <db> [--table T] [--speeds 6000,20000,60000] [--seconds 6] [--jump S] [--repeat N]
                                        [--sort "column [desc]"] [--filter text] [--foreground]
          swift Perf/bench.swift evict  <file>...
          swift Perf/bench.swift resident <file>...
        """)
    exit(2)
}

let arguments = CommandLine.arguments.dropFirst()
guard let command = arguments.first else { usage() }
let options = Options(arguments.dropFirst())
switch command {
case "open": exit(openBenchmark(options) ? 0 : 1)
case "scroll": exit(scrollBenchmark(options) ? 0 : 1)
case "evict":
    for file in options.positional {
        let ok = evict(file)
        print("\(file): \(ok ? "evicted" : "failed"), resident \(percent(residentFraction(file)))")
    }
case "resident":
    for file in options.positional { print("\(file): resident \(percent(residentFraction(file)))") }
default: usage()
}
