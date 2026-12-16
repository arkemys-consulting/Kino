import AppKit
import CryptoKit

@main @MainActor struct WorkflowTests {
    static var count = 0
    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw KinoError("FAIL: " + message) }
        count += 1; print("PASS: " + message); fflush(stdout)
    }
    static func waitFor(_ message: String, timeout: Double = 60, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        guard condition() else { throw KinoError("Timed out: " + message) }
    }
    static func main() async throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath(), iso = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
        let file = base.appendingPathComponent("Track Test.mkv"), disc = base.appendingPathComponent("Test Disc")
        let original = SHA256.hash(data: try Data(contentsOf: file)), isoHash = SHA256.hash(data: try Data(contentsOf: iso))
        let identified = try Engine.discover(chosen: nil).identify(file, runner: ProcessRunner())
        var preferences = TrackPreferences()
        try expect(preferences.applying(to: identified.tracks).tracks == identified.tracks, "Disabled preferences preserve every original track choice")
        preferences.enabled = true; preferences.audioLanguages = "eng"; preferences.subtitleLanguages = "fr-FR"; preferences.keepUnknown = false
        let preferred = preferences.applying(to: identified.tracks)
        try expect(preferred.tracks.filter { $0.type == "audio" && $0.included }.map { TrackPreferences.language($0.language) } == ["en"], "Audio language profile matches two- and three-letter language codes")
        try expect(preferred.tracks.filter { $0.type == "subtitles" && $0.included }.map { TrackPreferences.language($0.language) } == ["fr"], "Regional language preferences select the corresponding subtitle language")
        try expect(preferred.tracks.first { $0.type == "subtitles" && $0.included }?.isForced == true && preferred.tracks.filter { $0.type == "video" }.allSatisfy(\.included), "Profiles preserve forced flags and always retain video")
        preferences.audioLanguages = "ja"
        let absent = preferences.applying(to: identified.tracks)
        try expect(absent.notice != nil && absent.tracks.filter { $0.type == "audio" }.allSatisfy(\.included), "An absent preferred language keeps the original audio and reports the fallback")
        let unknown = MediaTrack(id: 99, type: "subtitles", codec: "SRT", language: "und", name: "", channels: nil, dimensions: nil, isForced: false, isDefault: false)
        preferences.keepUnknown = true
        try expect(preferences.applying(to: [unknown]).tracks[0].included, "Unknown languages can be kept without inventing their identity")
        preferences.subtitleLanguages = ""
        try expect(!preferences.applying(to: [unknown]).tracks[0].included, "An empty subtitle preference selects no subtitles, including unknown ones")

        var progressJob = ExportJob(title: "ETA", output: base.appendingPathComponent("eta.mkv"))
        let start = Date(timeIntervalSince1970: 1000)
        progressJob.phase = .running; progressJob.startedAt = start
        progressJob.recordProgress(0.25, at: start.addingTimeInterval(25))
        try expect(progressJob.estimatedFinish == start.addingTimeInterval(100) && progressJob.remaining(at: start.addingTimeInterval(40)) == "About 1 min remaining", "Remaining time uses measured progress and elapsed time")
        progressJob.recordProgress(.nan)
        try expect(progressJob.progress == 0.25, "Invalid progress cannot corrupt the estimate")
        progressJob.restoreAfterLaunch()
        try expect(progressJob.phase == .cancelled && progressJob.remaining(at: start) == nil, "Interrupted work restores as cancelled, without a false running timer")

        let suite = "Kino.WorkflowTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let storeURL = base.appendingPathComponent("session/Session.json")
        let library = Library(defaults: defaults, sessionURL: storeURL, restore: false, previews: false, notifications: false)
        var restored: Library?, unavailable: Library?
        var failure: Error?
        do {
            try await waitFor("engine") { library.engine != nil }
            try expect(library.defaultPlayer == .iina, "Existing installations keep IINA when no player preference is saved")
            library.defaultPlayer = .vlc
            var automatic = TrackPreferences(); automatic.enabled = true; automatic.audioLanguages = "fr"; automatic.subtitleLanguages = "fr"; automatic.keepUnknown = false
            library.preferences = automatic
            library.addSources([file, disc, iso, file])
            try await waitFor("three sources") { !library.scanning && library.sources.count == 3 && library.titles.allSatisfy(\.inspected) }
            try expect(library.sources.count == 3 && library.selected.count == 3, "A multi-drop imports MKV, BDMV and ISO once and selects each main title")
            try expect(Set(library.titles.map(\.id)).count == library.titles.count, "Title identities stay distinct across a disc folder and its ISO")
            let imageOutput = base.appendingPathComponent("Library ISO.iso"), ignoredOutput = base.appendingPathComponent("Ignored ISO.iso")
            library.createISO(from: disc, to: imageOutput)
            let imageID = library.isoJob?.id
            try expect(library.creatingISO && !library.canExport && !library.canCloseSource, "ISO creation blocks remuxing and source removal while its source files are in use")
            library.createISO(from: disc, to: ignoredOutput)
            try expect(library.isoJob?.id == imageID, "A second ISO request cannot replace the running image operation")
            library.cancelISO()
            try await waitFor("ISO cancellation") { !library.creatingISO }
            try expect(library.isoJob?.phase == .cancelled && !FileManager.default.fileExists(atPath: imageOutput.path) && !FileManager.default.fileExists(atPath: ignoredOutput.path), "The Library cancellation waits for cleanup and publishes no ISO")
            try expect(library.canExport && library.canCloseSource, "Cancelling ISO creation restores the existing MKV preparation")
            try expect(library.titles.allSatisfy { !$0.tracks.contains { $0.type == "audio" && TrackPreferences.language($0.language) == "en" && $0.included } }, "Automatic preferences reach later-inspected bonus titles after intermediate session saves")
            library.selectSource(file.path)
            let selectedID = library.current!.id
            let sourceTrack = library.current!.tracks.first { $0.type == "audio" }!
            library.update(selectedID) { t in t.outputName = "My Film"; t.keepChapters = false; for i in t.tracks.indices where t.tracks[i].id == sourceTrack.id { t.tracks[i].included = false } }
            for (i, title) in library.selected.enumerated() where title.id != selectedID { library.update(title.id) { $0.outputName = "Bonus \(i)" } }
            library.persistNow()
            let saved = try SessionStore(url: storeURL).read()
            try expect(saved.sources.map(\.url).contains(iso) && saved.sources.flatMap(\.titles).allSatisfy { !$0.key.hasPrefix("/Volumes/") }, "Saved ISO selections use the original image and stable relative title keys")
            try expect(saved.sources.first { $0.url == file }?.titles.first?.outputName == "My Film", "Output names and per-title preparation are written atomically")
            library.selectSource(iso.path)
            let mounted = library.current!.url
            library.closeSource()
            try await waitFor("one ISO release") { !FileManager.default.fileExists(atPath: mounted.path) }
            try expect(library.sources.count == 2 && library.titles.contains { $0.sourceID == file.path }, "Removing one source ejects only its owned ISO and retains the other imports")
            let quitOutput = base.appendingPathComponent("Quit ISO.iso")
            library.createISO(from: disc, to: quitOutput)
            await library.cleanup()
            try expect(library.isoJob?.phase == .cancelled && !FileManager.default.fileExists(atPath: quitOutput.path), "Normal app cleanup waits for ISO cancellation before releasing imported sources")
            // Keep the earlier three-source snapshot for an actual fresh Library restore.
            try SessionStore(url: storeURL).write(saved)
            let next = Library(defaults: defaults, sessionURL: storeURL, restore: true, previews: false, notifications: false); restored = next
            try expect(next.defaultPlayer == .vlc, "A fresh Library restores the chosen VLC player independently of the preparation")
            try await waitFor("session restore") { !next.scanning && next.sources.count == 3 && !next.titles.isEmpty && next.titles.allSatisfy(\.inspected) }
            next.selectSource(file.path)
            try expect(next.current?.outputName == "My Film" && next.current?.keepChapters == false && next.current?.tracks.first { $0.id == sourceTrack.id }?.included == false, "A fresh launch restores name, chapter choice and individual track selections")
            try expect(next.selected.count == 3 && next.sources.first { $0.url == iso }?.issue == nil, "Restoration remounts an ISO and retains selections across all sources")

            let missingURL = base.appendingPathComponent("Reconnected/Track Test.mkv")
            let missingSaved = SavedSession(sources: [SavedSource(url: missingURL, titles: saved.sources.first { $0.url == file }!.titles)], destination: nil, jobs: [])
            defaults.set("unavailable-player", forKey: "defaultPlayer")
            let missing = Library(defaults: defaults, sessionURL: nil, restore: false, previews: false, notifications: false); unavailable = missing
            try expect(missing.defaultPlayer == .iina, "An unrecognized saved player recovers to IINA without blocking launch")
            try await waitFor("missing source engine") { missing.engine != nil }
            missing.restoreSession(missingSaved)
            try await waitFor("missing source state") { !missing.scanning && missing.sources.first?.issue != nil && missing.scanStatus.isEmpty }
            try expect(missing.sources.count == 1 && missing.titles.isEmpty && !missing.canExport, "An unavailable source stays visible and cannot create a misleading export")
            missing.addSources([file])
            try await waitFor("available companion source") { !missing.scanning && missing.titles.allSatisfy(\.inspected) && !missing.titles.isEmpty }
            try expect(!missing.canExport, "A saved selected title on a missing disk cannot be silently skipped by a multi-source batch")
            missing.selectSource(missingURL.path)
            try FileManager.default.createDirectory(at: missingURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: missingURL)
            missing.retrySource()
            try await waitFor("reconnected source") { missing.canExport }
            try expect(missing.current?.outputName == "My Film", "Retry Source restores the saved preparation after reconnection")

            let retained = base.appendingPathComponent("retained.mkv")
            try Data("keep output".utf8).write(to: retained)
            var history: [ExportJob] = []
            for phase: JobPhase in [.created, .warning, .cancelled, .failed, .running, .waiting] { var job = ExportJob(title: phase.rawValue, output: retained); job.phase = phase; history.append(job) }
            next.jobs = [history[3]]
            try expect(next.canClearJobs, "Clear is enabled for a batch containing only a failed task")
            next.clearJobs()
            try expect(next.jobs.isEmpty && !next.canClearJobs && SessionStore(url: storeURL).read().jobs.isEmpty, "Clearing a failed-only batch persists the empty result across relaunch")
            next.jobs = history; next.exporting = true; next.clearJobs(); next.exporting = false
            try expect(next.jobs.map(\.phase) == [.running, .waiting], "Clear removes finished, failed and cancelled tasks while keeping active and waiting tasks")
            try expect(String(contentsOf: retained, encoding: .utf8) == "keep output", "Clear never removes an output file")
            next.jobs = [history[0]]
            let destination = base.appendingPathComponent("Workflow output")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true); next.destination = destination
            next.startExport(); next.clearJobs()
            try await waitFor("multi-source export") { !next.exporting }
            try expect(next.jobs.count == 3 && next.jobs.allSatisfy(\.completed), "A real multi-source batch succeeds after old history is cleared during export")
            try expect(next.jobs.allSatisfy { FileManager.default.fileExists(atPath: $0.output.path) }, "Each selected source creates its own verified MKV")
            let summary = BatchSummary(jobs: next.jobs).body
            try expect(summary == "3 MKVs created", "The completion notification describes the actual batch result")
            next.persistNow()
            let savedResults = try SessionStore(url: storeURL).read()
            try expect(savedResults.jobs.count == 3 && savedResults.jobs.allSatisfy(\.completed), "Completed results persist for playback after relaunch")
            next.clearJobs(); try expect(next.jobs.isEmpty && !next.canClearJobs, "Clear leaves a clean empty batch panel")
            try expect(SHA256.hash(data: Data(contentsOf: file)) == original && SHA256.hash(data: Data(contentsOf: iso)) == isoHash, "Profiles, restore, previews and remuxing leave original MKV and ISO byte-identical")

            if let ffmpeg = ThumbnailGenerator.discover(chosen: nil) {
                for source in [file, disc.appendingPathComponent("BDMV/STREAM/00000.m2ts")] {
                    let frames = try ThumbnailGenerator.frames(source: source, duration: 3, executable: ffmpeg, runner: ProcessRunner())
                    try expect(frames.count == 3 && frames.allSatisfy { NSImage(data: $0.data) != nil }, "Three actual JPEG previews decode for \(source.pathExtension.uppercased())")
                    try expect(zip(frames.map(\.seconds), [0.45, 1.5, 2.55]).allSatisfy { abs($0 - $1) < 0.001 }, "Preview images sample different positions in the original file")
                }
                let cancelled = ProcessRunner(); cancelled.cancel()
                do { _ = try ThumbnailGenerator.frames(source: file, duration: 3, executable: ffmpeg, runner: cancelled); throw KinoError("Cancelled preview continued") }
                catch is CancellationError { try expect(true, "Preview cancellation stops file reads safely") }
            } else { throw KinoError("FFmpeg is required for these thumbnail regression checks") }
            next.restorePreparation = false; next.persistNow()
            try expect(SessionStore(url: storeURL).read().sources.isEmpty, "Disabling preparation restoration clears saved source paths")
        } catch { failure = error }
        await library.cleanup(); await restored?.cleanup(); await unavailable?.cleanup()
        defaults.removePersistentDomain(forName: suite)
        if let failure = failure { throw failure }
        print("\(count) workflow checks passed")
    }
}
