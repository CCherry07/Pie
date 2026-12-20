//
//  DebugRenderBench.swift
//  PiCode
//
//  Debug builds only: `PICODE_RENDER_BENCH=/path/report.txt` loads the open
//  session's transcript and measures the live `TranscriptWebPayloadBuilder`
//  projection + JSON serialization pipeline (or `PICODE_STREAM_BENCH` for
//  sustained token-flush cost).
//

#if DEBUG
import AppKit

@MainActor
enum DebugRenderBench {
    static func runIfRequested(state: AppState) async {
        guard let output = ProcessInfo.processInfo.environment["PICODE_RENDER_BENCH"], !output.isEmpty else { return }
        func note(_ text: String) { FileHandle.standardError.write("RENDERBENCH \(text)\n".data(using: .utf8)!) }
        note("waiting")
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                             reason: "render bench")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        var controller: PiSessionController?
        for _ in 0..<120 {
            let wanted = ProcessInfo.processInfo.environment["PICODE_OPEN_SESSION"]
            if let active = state.activeController, !active.items.isEmpty, !active.isLoadingTranscriptHistory,
               wanted == nil || active.sessionFile?.hasSuffix(wanted!) == true || active.sessionId == wanted {
                controller = active
                break
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        note("controller \(controller != nil), active \(state.activeController?.items.count ?? -1) loading \(state.activeController?.isLoadingTranscriptHistory ?? false)")
        guard let controller else {
            try? "no session\n".write(toFile: output, atomically: true, encoding: .utf8)
            return
        }
        let wantedEntries = Int(ProcessInfo.processInfo.environment["PICODE_RENDER_BENCH_ROWS"] ?? "") ?? 60
        while controller.hasEarlierTranscript, controller.renderEntries.count < wantedEntries {
            controller.loadEarlierTranscript()
        }

        if let streamOutput = ProcessInfo.processInfo.environment["PICODE_STREAM_BENCH"] {
            await streamBench(controller: controller, output: streamOutput)
            return
        }

        let repeats = Int(ProcessInfo.processInfo.environment["PICODE_RENDER_BENCH_REPEATS"] ?? "") ?? 5
        let cache = TranscriptWebRowCache()
        let encoder = JSONEncoder()
        var coldTotalMs = 0.0
        var warmTotalMs = 0.0
        var lastRowCount = 0
        var lastBytes = 0

        for idx in 0..<repeats {
            if idx == 0 { cache.clear() }
            let start = CACurrentMediaTime()
            let webRows = TranscriptWebPayloadBuilder.buildRows(
                controller: controller,
                thinkingDisplayMode: state.preferences.thinkingDisplayMode,
                showTurnMetadata: state.preferences.showTurnMetadata,
                rowSpacing: state.preferences.transcriptDensity.rowSpacing,
                thinkingIndicatorStartedAt: nil,
                rowCache: idx == 0 ? nil : cache
            )
            let data = (try? encoder.encode(webRows)) ?? Data()
            let elapsedMs = (CACurrentMediaTime() - start) * 1000
            if idx == 0 {
                coldTotalMs = elapsedMs
            } else {
                warmTotalMs += elapsedMs
            }
            lastRowCount = webRows.count
            lastBytes = data.count
        }
        let warmMean = repeats > 1 ? warmTotalMs / Double(repeats - 1) : coldTotalMs
        let footprintMB = Double(PiPerfSignpost.currentFootprintBytes()) / (1024 * 1024)
        let report = String(
            format: "entries %d  webRows %d  payloadBytes %d  cold %.2fms  warmMean %.2fms  footprint %.1fMB\n",
            controller.renderEntries.count, lastRowCount, lastBytes, coldTotalMs, warmMean, footprintMB
        )
        try? report.write(toFile: output, atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    private static func streamBench(controller: PiSessionController, output: String) async {
        let delay = Double(ProcessInfo.processInfo.environment["PICODE_STREAM_BENCH_DELAY"] ?? "") ?? 1.5
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        FileHandle.standardError.write("RENDERBENCH stream start\n".data(using: .utf8)!)
        let pipeline = controller.debugTimeModelPipeline(
            repeats: Int(ProcessInfo.processInfo.environment["PICODE_PIPELINE_REPEATS"] ?? "") ?? 10)
        var samples: [Double] = []
        var workMs = 0.0
        var last = CACurrentMediaTime()
        let words = ["The ", "transcript ", "keeps ", "growing ", "while ", "**Pi** ", "writes ", "`code` ", "and ", "prose.\n\n"]
        for step in 0..<240 {
            let work = CACurrentMediaTime()
            if ProcessInfo.processInfo.environment["PICODE_STREAM_BENCH_NOOP"] == nil {
                controller.debugGrowLastAssistant(by: words[step % words.count])
            }
            workMs += (CACurrentMediaTime() - work) * 1000
            try? await Task.sleep(nanoseconds: 16_000_000)
            let now = CACurrentMediaTime()
            samples.append((now - last) * 1000 - 16)
            last = now
        }
        let sorted = samples.dropFirst().sorted()
        let mean = sorted.reduce(0, +) / Double(sorted.count)
        func percentile(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
        let footprintMB = Double(PiPerfSignpost.currentFootprintBytes()) / (1024 * 1024)
        let report = String(format: "entries %d  stream ticks %d  model work/tick %.2fms  extra per tick: mean %.2fms  p50 %.2fms  p90 %.2fms  p99 %.2fms  max %.2fms  footprint %.1fMB\n",
                            controller.renderEntries.count, sorted.count, workMs / Double(samples.count), mean, percentile(0.5), percentile(0.9), percentile(0.99), sorted.last ?? 0, footprintMB)
        try? (pipeline + "\n" + report).write(toFile: output, atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
}
#endif
