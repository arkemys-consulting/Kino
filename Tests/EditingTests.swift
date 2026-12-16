import Foundation
import CryptoKit

@main @MainActor struct EditingTests {
    static var checks = 0
    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw KinoError("FAIL: " + message) }; checks += 1; print("PASS: " + message); fflush(stdout)
    }
    static func waitFor(_ message: String, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(40)
        while !condition() && Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
        guard condition() else { throw KinoError("Timed out: " + message) }
    }
    static func hash(_ url: URL) throws -> SHA256.Digest { SHA256.hash(data: try Data(contentsOf: url)) }
    static func skeleton(_ data: Data) throws -> String {
        let xml = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        for node in try xml.nodes(forXPath: "//ChapterString") { node.stringValue = "NAME" }
        return xml.canonicalXMLStringPreservingComments(false)
    }
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let engine = try Engine.discover(chosen: nil), runner = ProcessRunner(), fm = FileManager.default
        let original = root.appendingPathComponent("Track Test.mkv"), originalHash = try hash(original)
        let xml = root.appendingPathComponent("Rich chapters.xml")
        try Data("""
        <?xml version="1.0"?><Chapters>
        <EditionEntry><EditionUID>100</EditionUID><EditionFlagDefault>1</EditionFlagDefault><EditionFlagHidden>0</EditionFlagHidden><EditionFlagOrdered>0</EditionFlagOrdered>
        <ChapterAtom><ChapterUID>101</ChapterUID><ChapterTimeStart>00:00:00.000000000</ChapterTimeStart><ChapterTimeEnd>00:00:02.000000000</ChapterTimeEnd><ChapterFlagHidden>0</ChapterFlagHidden><ChapterFlagEnabled>1</ChapterFlagEnabled>
        <ChapterDisplay><ChapterString>Début</ChapterString><ChapterLanguage>fre</ChapterLanguage></ChapterDisplay>
        <ChapterDisplay><ChapterString>Opening</ChapterString><ChapterLanguage>eng</ChapterLanguage></ChapterDisplay>
        <ChapterAtom><ChapterUID>102</ChapterUID><ChapterTimeStart>00:00:01.000000000</ChapterTimeStart><ChapterTimeEnd>00:00:01.800000000</ChapterTimeEnd><ChapterFlagHidden>1</ChapterFlagHidden><ChapterFlagEnabled>1</ChapterFlagEnabled><ChapterDisplay><ChapterString>Nested</ChapterString><ChapterLanguage>eng</ChapterLanguage></ChapterDisplay></ChapterAtom>
        </ChapterAtom></EditionEntry>
        <EditionEntry><EditionUID>200</EditionUID><EditionFlagDefault>0</EditionFlagDefault><EditionFlagHidden>1</EditionFlagHidden><EditionFlagOrdered>0</EditionFlagOrdered><ChapterAtom><ChapterUID>201</ChapterUID><ChapterTimeStart>00:00:00.000000000</ChapterTimeStart><ChapterTimeEnd>00:00:03.000000000</ChapterTimeEnd><ChapterFlagEnabled>1</ChapterFlagEnabled><ChapterDisplay><ChapterString>Alternate</ChapterString><ChapterLanguage>eng</ChapterLanguage></ChapterDisplay></ChapterAtom></EditionEntry>
        </Chapters>
        """.utf8).write(to: xml)
        let rich = root.appendingPathComponent("Rich Chapters.mkv")
        let made = try runner.run(engine.url, ["-q", "-o", rich.path, "--chapters", xml.path, "--no-chapters", original.path])
        try expect(made.status <= 1, "Generated original nested and multilingual chapter fixture")
        let richHash = try hash(rich)
        let before = try engine.readChapters(rich, runner: runner)
        try expect(before.count == 3 && before.entries.count == 4 && Set(before.entries.map(\.edition)).count == 2 && before.entries.contains { $0.depth == 1 }, "Chapter reader preserves editions, nested chapters and multiple display languages")
        var title = try DiscCatalog.read(rich, runner: runner).titles[0]
        title.tracks = try engine.identify(rich, runner: runner).tracks; title.inspected = true
        for i in title.tracks.indices where title.tracks[i].type == "subtitles" { title.tracks[i].included = false }
        let names = ["Entrée & <Prologue> — été", "A nested scene", "Other edition"]
        for (entry, name) in zip([before.entries[0], before.entries[2], before.entries[3]], names) { title.chapterRenames[entry.id] = ChapterRename(name: name, start: entry.start, originalName: entry.name) }
        let ass = root.appendingPathComponent("External.ass")
        try Data("""
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 320
        PlayResY: 180
        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,0,2,10,10,10,1
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:00.00,0:00:01.50,Default,,0,0,0,,External styled subtitle
        """.utf8).write(to: ass)
        let vtt = root.appendingPathComponent("External.vtt")
        try Data("WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nExternal VTT subtitle\n".utf8).write(to: vtt)
        let sources = [root.appendingPathComponent("French.srt"), ass, root.appendingPathComponent("Test.sup"), vtt]
        let sourceHashes = try sources.map(hash)
        for source in sources {
            let found = try engine.subtitleTracks(source, runner: runner)
            try expect(found.count == 1 && !found[0].codec.isEmpty, "Identifies external \(source.pathExtension.uppercased()) without a video requirement")
            title.externalSubtitles += found
        }
        title.externalSubtitles[0].language = "fr-FR"; title.externalSubtitles[0].name = "@Français & forcés"; title.externalSubtitles[0].isForced = true
        let out = root.appendingPathComponent("Added subtitles and names.mkv")
        let r = try engine.remux(title, output: out, runner: runner)
        try expect(r.status <= 1, "MKV remux adds external subtitles and renames chapters together")
        let info = try engine.identify(out, runner: runner)
        try expect(info.tracks.filter { $0.type == "subtitles" }.count == 4, "All four selected external subtitle formats reach the output")
        try expect(info.tracks.contains { $0.type == "subtitles" && $0.name == "@Français & forcés" && $0.isForced && $0.language == "fr-FR" }, "External subtitle language, literal name and forced flag survive muxing")
        let after = try engine.readChapters(out, runner: runner)
        try expect(after.entries[0].name == names[0] && after.entries[2].name == names[1] && after.entries[3].name == names[2] && after.entries[1].name == "Opening", "Accented/XML-sensitive names and separate chapter display languages survive exactly")
        try expect(try skeleton(before.data) == skeleton(after.data), "Renaming preserves every other chapter XML field, UID, time, edition and flag")
        let extract = try engine.companion("mkvextract")
        for track in title.tracks where ["video", "audio"].contains(track.type) {
            let a = root.appendingPathComponent("before-\(track.id).bin"), b = root.appendingPathComponent("after-\(track.id).bin")
            let first = try runner.run(extract, [rich.path, "tracks", "\(track.id):\(a.path)"]), second = try runner.run(extract, [out.path, "tracks", "\(track.id):\(b.path)"])
            try expect(first.status <= 1 && second.status <= 1 && (try hash(a)) == (try hash(b)), "Original \(track.type) track \(track.id) payload remains byte-identical")
        }
        try expect(try sources.map(hash) == sourceHashes && hash(original) == originalHash && hash(rich) == richHash, "External subtitle files and the original MKV are never rewritten")
        var noChapters = title; noChapters.keepChapters = false
        let noChapterFile = root.appendingPathComponent("No named chapters.mkv")
        let noChapterResult = try engine.remux(noChapters, output: noChapterFile, runner: runner)
        try expect(noChapterResult.status <= 1 && (try engine.identify(noChapterFile, runner: runner)).chapters == 0, "Keep Chapters off suppresses saved renames without reintroducing chapters")
        var disabled = title.externalSubtitles[0]; disabled.included = false
        disabled = ExternalSubtitle(url: root.appendingPathComponent("missing.srt"), trackID: 0, codec: disabled.codec, language: "und", name: "Missing", included: false)
        var deselected = title; deselected.externalSubtitles = [disabled]; deselected.chapterRenames = [:]
        let disabledFile = root.appendingPathComponent("Deselected external.mkv")
        try expect(try engine.remux(deselected, output: disabledFile, runner: runner).status <= 1 && engine.identify(disabledFile, runner: runner).subtitleCountForTest == 0, "An unchecked external file is neither read nor included")
        let multi = root.appendingPathComponent("Multiple external.mks")
        let multiResult = try runner.run(engine.url, ["-q", "-o", multi.path, sources[0].path, root.appendingPathComponent("English.srt").path])
        var multiple = deselected; multiple.externalSubtitles = try engine.subtitleTracks(multi, runner: runner)
        let multiOutput = root.appendingPathComponent("Multiple external result.mkv")
        try expect(multiResult.status <= 1 && multiple.externalSubtitles.count == 2 && (try engine.remux(multiple, output: multiOutput, runner: runner)).status <= 1 && engine.identify(multiOutput, runner: runner).subtitleCountForTest == 2, "Multiple subtitle tracks from one external container are muxed once without duplication")
        var missing = deselected; missing.externalSubtitles[0].included = true
        let missingOutput = root.appendingPathComponent("Rejected missing external.mkv")
        do { _ = try engine.remux(missing, output: missingOutput, runner: runner); throw NSError(domain: "accepted-missing-subtitle", code: 1) }
        catch is KinoError { try expect(!fm.fileExists(atPath: missingOutput.path), "A selected missing external subtitle is rejected before creating output") }
        do { _ = try engine.subtitleTracks(original, runner: runner); throw NSError(domain: "accepted-movie-as-subtitle", code: 1) }
        catch is KinoError { try expect(true, "A video/audio file cannot be added as an external subtitle") }
        var changed = title
        changed.chapterRenames[before.entries[0].id] = ChapterRename(name: "Wrong", start: "00:00:09.000000000", originalName: before.entries[0].name)
        let rejected = root.appendingPathComponent("Rejected changed chapters.mkv")
        do { _ = try engine.remux(changed, output: rejected, runner: runner); throw NSError(domain: "accepted-changed-chapter", code: 1) }
        catch is KinoError { try expect(!fm.fileExists(atPath: rejected.path), "Changed source chapter positions are rejected before creating an output") }
        for name in ["Late Tracks Disc", "Multi Late Tracks Disc", "Trimmed Late Tracks Disc"] {
            var playlist = try DiscCatalog.read(root.appendingPathComponent(name), runner: runner).titles.first { $0.isPlaylist }!
            let pi = try engine.identify(playlist.url, runner: runner); playlist.tracks = pi.tracks; playlist.playlistPlan = pi.playlistPlan; playlist.inspected = true
            let chapter = try engine.readChapters(playlist.url, runner: runner)
            try expect(chapter.count == pi.chapters && chapter.count > 0, "\(name): chapter-only inspection matches the engine's real playlist chapters")
            let entry = chapter.entries[0]; playlist.chapterRenames[entry.id] = ChapterRename(name: "Ouverture & film", start: entry.start, originalName: entry.name)
            playlist.externalSubtitles = [title.externalSubtitles[0]]
            let output = root.appendingPathComponent(name + " edited.mkv")
            let result = try engine.remux(playlist, output: output, runner: runner)
            let verified = try engine.identify(output, runner: runner), chapters = try engine.readChapters(output, runner: runner)
            try expect(result.status <= 1 && verified.tracks.filter { $0.type == "subtitles" }.count == playlist.tracks.filter { $0.type == "subtitles" }.count + 1 && chapters.entries[0].name == "Ouverture & film", "\(name): late-stream remux accepts external subtitles and edited chapter names")
            try expect(chapters.entries.map(\.start) == chapter.entries.map(\.start), "\(name): original chapter positions remain unchanged")
        }

        let suite = "Kino.EditingTests." + UUID().uuidString, defaults: UserDefaults
        defaults = UserDefaults(suiteName: suite)!
        let session = root.appendingPathComponent("Editing session.json")
        let library = Library(defaults: defaults, sessionURL: session, restore: false, previews: false, notifications: false)
        var restored: Library?, failure: Error?
        do {
            try await waitFor("engine") { library.engine != nil }
            library.open(rich); try await waitFor("source") { library.canExport }
            let id = library.current!.id
            library.addSubtitles([sources[0], sources[0]], to: id)
            try await waitFor("subtitle add") { library.addingSubtitlesTo == nil }
            try expect(library.current!.externalSubtitles.count == 1 && library.current!.subtitleCount == 3, "Adding the same subtitle twice keeps one extra track and a consistent title count")
            library.openChapterEditor(id); try await waitFor("chapters") { !library.loadingChapters }
            try expect(!library.canExport && library.current!.chapterEntries.count == 4, "Chapter editor loads metadata and prevents a conflicting export")
            library.renameChapter(library.current!.chapterEntries[0], in: id, to: "Persisted opening")
            library.closeChapterEditor(); library.persistNow()
            let saved = try SessionStore(url: session).read()
            try expect(saved.sources[0].titles[0].externalSubtitles.count == 1 && saved.sources[0].titles[0].chapterRenames.count == 1, "Session persistence includes external files and chapter renames")
            var legacy = try JSONSerialization.jsonObject(with: Data(contentsOf: session)) as! [String: Any]
            var oldSources = legacy["sources"] as! [[String: Any]], oldTitles = oldSources[0]["titles"] as! [[String: Any]]
            for i in oldTitles.indices { oldTitles[i].removeValue(forKey: "externalSubtitles"); oldTitles[i].removeValue(forKey: "chapterRenames") }
            oldSources[0]["titles"] = oldTitles; legacy["sources"] = oldSources
            let old = try JSONDecoder().decode(SavedSession.self, from: JSONSerialization.data(withJSONObject: legacy))
            try expect(old.sources[0].titles[0].externalSubtitles.isEmpty && old.sources[0].titles[0].chapterRenames.isEmpty, "Pre-1.7 sessions restore with empty new fields instead of being discarded")
            await library.cleanup()
            let next = Library(defaults: defaults, sessionURL: session, restore: true, previews: false, notifications: false); restored = next
            try await waitFor("restored source") { next.canExport }
            try expect(next.current!.externalSubtitles.count == 1 && next.current!.chapterRenames.values.first?.name == "Persisted opening", "A fresh Library restores added subtitles and edited chapter names")
            let destination = root.appendingPathComponent("Editing Library Output"); try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            next.destination = destination; next.update(next.current!.id) { $0.outputName = "Session edited" }
            next.startExport(); try await waitFor("verified export") { !next.exporting }
            try expect(next.jobs.count == 1 && next.jobs[0].completed && next.error == nil, "The app's output verification counts external subtitles in a real export")
            let resultChapters = try engine.readChapters(next.jobs[0].output, runner: runner)
            try expect(resultChapters.entries[0].name == "Persisted opening", "Restored chapter names are written to the actual MKV")
            next.addSubtitles([sources[1]], to: next.current!.id); next.closeSource(); await next.cleanup()
            try expect(next.titles.isEmpty && next.addingSubtitlesTo == nil && next.editingChapterID == nil, "Closing a source cancels pending metadata imports without repopulating it")
        } catch { failure = error }
        await library.cleanup(); await restored?.cleanup(); defaults.removePersistentDomain(forName: suite)
        if let failure = failure { throw failure }
        print("\(checks) editing checks passed")
    }
}
extension Identification { var subtitleCountForTest: Int { tracks.filter { $0.type == "subtitles" }.count } }
