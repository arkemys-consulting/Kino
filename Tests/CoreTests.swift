import Foundation
import CryptoKit

@main struct CoreTests {
    static var checks = 0
    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw KinoError("FAIL: " + message) }
        checks += 1; print("PASS: " + message); fflush(stdout)
    }
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]), fm = FileManager.default
        let runner = ProcessRunner(), engine = try Engine.discover(chosen: nil)
        try expect(engine.version.contains("mkvmerge"), "Engine discovery and version")
        let catalog = try DiscCatalog.read(root.appendingPathComponent("Test Disc"), runner: runner)
        try expect(catalog.titles.count == 5, "Two unique playlists and three M2TS files")
        let main = catalog.titles.first { $0.url.lastPathComponent == "00000.mpls" }!
        try expect(main.clips == ["00000.m2ts", "00001.m2ts"], "Multi-clip playlist order")
        try expect(main.duration == 5 && main.aliases == ["00001.mpls"], "Duration and identical playlist deduplication")
        try expect(catalog.titles.filter { !$0.isPlaylist }.allSatisfy { $0.duration > 0 }, "PCR duration for every M2TS")
        let playlistInfo = try engine.identify(main.url, runner: runner)
        try expect(playlistInfo.tracks.filter { $0.type == "audio" }.count == 2, "Real MKVToolNix identifies both playlist audio tracks")
        try expect(playlistInfo.clips.count == 2, "Real MKVToolNix follows both playlist clips")
        var title = main
        title.tracks = playlistInfo.tracks; title.inspected = true; title.outputName = "@Main Feature"
        let output = root.appendingPathComponent("Main Feature.mkv")
        let progressFile = root.appendingPathComponent("progress.txt")
        let mux = try runner.run(engine.url, engine.arguments(for: title, output: output), onLine: { line in
            if line.hasPrefix("#GUI#progress") { try? Data(line.utf8).write(to: progressFile) }
        })
        try expect(mux.status <= 1, "Multi-clip playlist remux succeeds")
        let made = try engine.identify(output, runner: runner)
        let mainJSON = try JSONSerialization.jsonObject(with: runner.run(engine.url, ["-J", output.path]).out) as! [String: Any]
        let mainProperties = (mainJSON["container"] as? [String: Any])?["properties"] as? [String: Any]
        try expect(mainProperties?["title"] as? String == "@Main Feature", "Literal @ movie title is passed safely to MKVToolNix")
        try expect(made.duration > 4 && made.tracks.count == 3, "Complete multi-clip output with video and both audio tracks")
        try expect(fm.fileExists(atPath: progressFile.path), "Machine-readable GUI progress")
        let source = root.appendingPathComponent("Track Test.mkv")
        let sourceHash = SHA256.hash(data: try Data(contentsOf: source))
        let mkvCatalog = try DiscCatalog.read(source, runner: runner)
        try expect(mkvCatalog.titles.count == 1 && mkvCatalog.titles[0].isMatroska, "MKV opens as a standalone source")
        try expect(mkvCatalog.titles[0].outputName == "Track Test - edited", "MKV output defaults to a different file name")
        try expect(!mkvCatalog.titles[0].likelyMain && mkvCatalog.titles[0].clips == ["Track Test.mkv"], "MKV is not presented as a Blu-ray playlist")
        let trackInfo = try engine.identify(source, runner: runner)
        try expect(trackInfo.tracks.filter { $0.type == "subtitles" }.count == 2, "Subtitle identification")
        var chosen = MediaTitle(id: source.path, url: source, duration: 3, bytes: DiscCatalog.bytes(source), clips: [], isPlaylist: false, outputName: "@French Only")
        chosen.tracks = trackInfo.tracks
        for i in chosen.tracks.indices where chosen.tracks[i].type != "video" { chosen.tracks[i].included = chosen.tracks[i].language.hasPrefix("fr") }
        let selected = root.appendingPathComponent("French Only.mkv")
        let subset = try runner.run(engine.url, engine.arguments(for: chosen, output: selected))
        try expect(subset.status <= 1, "MKV track selection succeeds")
        let subsetInfo = try engine.identify(selected, runner: runner)
        try expect(subsetInfo.tracks.filter { $0.type == "audio" }.count == 1 && subsetInfo.tracks.filter { $0.type == "subtitles" }.count == 1, "Only the chosen audio and subtitle survive")
        try expect(subsetInfo.tracks.contains { $0.type == "subtitles" && $0.isForced && $0.isDefault }, "Forced and default subtitle flags are preserved")
        let extract = engine.url.deletingLastPathComponent().appendingPathComponent("mkvextract")
        for type in ["video", "audio", "subtitles"] {
            let original = chosen.tracks.first { $0.type == type && $0.included }!
            let kept = subsetInfo.tracks.first { $0.type == type }!
            let before = root.appendingPathComponent("before-\(type).raw")
            let after = root.appendingPathComponent("after-\(type).raw")
            let a = try runner.run(extract, [source.path, "tracks", "\(original.id):\(before.path)"])
            let b = try runner.run(extract, [selected.path, "tracks", "\(kept.id):\(after.path)"])
            try expect(a.status == 0 && b.status == 0 && SHA256.hash(data: try Data(contentsOf: before)) == SHA256.hash(data: try Data(contentsOf: after)), "MKV to MKV: \(type) payload is byte-identical (SHA-256)")
            try expect(original.codec == kept.codec && original.language == kept.language && original.isForced == kept.isForced, "MKV to MKV: \(type) codec and track flags preserved")
        }
        try expect(SHA256.hash(data: try Data(contentsOf: source)) == sourceHash, "MKV source remains byte-identical after filtering")
        try expect(subsetInfo.chapters == trackInfo.chapters && subsetInfo.chapters > 0, "MKV chapters are preserved by default")
        let subsetJSON = try JSONSerialization.jsonObject(with: runner.run(engine.url, ["-J", selected.path]).out) as! [String: Any]
        let attachments = subsetJSON["attachments"] as? [[String: Any]] ?? []
        try expect(attachments.count == 1 && attachments[0]["file_name"] as? String == "Kino attachment.txt", "MKV attachment is preserved while tracks are removed")
        let mkvProperties = (subsetJSON["container"] as? [String: Any])?["properties"] as? [String: Any]
        try expect(mkvProperties?["title"] as? String == "Original MKV title", "Renaming the MKV output preserves its internal movie title")
        for i in chosen.tracks.indices where chosen.tracks[i].type != "video" { chosen.tracks[i].included = false }
        let silent = root.appendingPathComponent("Video Only.mkv")
        let silentMux = try runner.run(engine.url, engine.arguments(for: chosen, output: silent))
        try expect(silentMux.status <= 1, "No-audio/no-subtitle options succeed")
        try expect(try engine.identify(silent, runner: runner).tracks.count == 1, "Video-only output contains exactly one track")
        let pgsSource = root.appendingPathComponent("PGS Test.m2ts")
        let pgsInfo = try engine.identify(pgsSource, runner: runner)
        try expect(pgsInfo.tracks.contains { $0.type == "subtitles" && $0.codec.contains("PGS") }, "Real M2TS PGS subtitle identification")
        var pgsTitle = MediaTitle(id: pgsSource.path, url: pgsSource, duration: 3, bytes: DiscCatalog.bytes(pgsSource), clips: [], isPlaylist: false, outputName: "PGS")
        pgsTitle.tracks = pgsInfo.tracks
        let pgsOutput = root.appendingPathComponent("PGS.mkv")
        let pgsMux = try runner.run(engine.url, engine.arguments(for: pgsTitle, output: pgsOutput))
        try expect(pgsMux.status <= 1 && (try engine.identify(pgsOutput, runner: runner)).tracks.contains { $0.codec.contains("PGS") }, "PGS subtitles survive remux into MKV")
        title.keepChapters = false
        let noChapters = root.appendingPathComponent("No Chapters.mkv")
        let chapterMux = try runner.run(engine.url, engine.arguments(for: title, output: noChapters))
        try expect(chapterMux.status <= 1 && (try engine.identify(noChapters, runner: runner)).chapters == 0, "Chapter selection is respected")
        let raw = try JSONSerialization.jsonObject(with: runner.run(engine.url, ["-J", source.path]).out) as! [String: Any]
        var future = raw; future["identification_format_version"] = 999; future["new_future_field"] = ["x": true]
        try expect(try Identification.decode(JSONSerialization.data(withJSONObject: future)).tracks.count == 5, "Tolerate future schema versions and unknown fields")
        var rejected = false
        do { _ = try PlaylistInfo.parse(Data("MPLS".utf8)) } catch { rejected = true }
        try expect(rejected, "Malformed playlist rejected")
        for name in ["../escape", "", ":", ".", "a/b"] {
            do { _ = try OutputFiles.safeName(name); throw NSError(domain: "test", code: 1) }
            catch is KinoError { checks += 1 }
        }
        print("PASS: Output names cannot escape destination")
        let existing = root.appendingPathComponent("Existing.mkv"), partial = root.appendingPathComponent("partial.mkv")
        try Data("original".utf8).write(to: existing); try Data("new".utf8).write(to: partial)
        do { try OutputFiles.commit(partial, to: existing); throw KinoError("Overwrote existing file") } catch let e as NSError where e.domain == NSPOSIXErrorDomain { }
        try expect(try Data(contentsOf: existing) == Data("original".utf8) && fm.fileExists(atPath: partial.path), "Atomic no-overwrite save preserves existing file")
        let fresh = root.appendingPathComponent("Fresh.mkv")
        try OutputFiles.commit(partial, to: fresh)
        try expect(fm.fileExists(atPath: fresh.path) && !fm.fileExists(atPath: partial.path), "Atomic successful save removes partial")
        let cancel = ProcessRunner()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { cancel.cancel() }
        let start = Date()
        do { _ = try cancel.run(URL(fileURLWithPath: "/bin/sleep"), ["30"]); throw KinoError("Cancellation did not cancel") }
        catch is CancellationError { }
        try expect(Date().timeIntervalSince(start) < 5, "Cancellation terminates active subprocess")
        if CommandLine.arguments.count > 2 {
            let iso = URL(fileURLWithPath: CommandLine.arguments[2])
            let mounted = try DiskImages.attach(iso, runner: runner)
            do {
                let isoCatalog = try DiscCatalog.read(mounted.volume, runner: runner)
                try expect(isoCatalog.titles.count == 5, "ISO read-only mount and BDMV discovery")
                var isoTitle = isoCatalog.titles.first { $0.isPlaylist && $0.duration == 5 }!
                isoTitle.tracks = try engine.identify(isoTitle.url, runner: runner).tracks
                let isoOutput = root.appendingPathComponent("From ISO.mkv")
                let r = try runner.run(engine.url, engine.arguments(for: isoTitle, output: isoOutput))
                try expect(r.status <= 1 && (try engine.identify(isoOutput, runner: runner).duration) > 4, "Remux directly from mounted ISO")
                try DiskImages.detach(mounted)
                try expect(!fm.fileExists(atPath: mounted.volume.path), "Only the app-owned image is detached")
            } catch { try? DiskImages.detach(mounted); throw error }
        }
        print("\(checks) checks passed · \(engine.version)")
    }
}
