import Foundation
import CryptoKit

@main @MainActor struct MediaInfoTests {
    static var count = 0
    static func expect(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try value() else { throw KinoError("FAIL: " + label) }; count += 1; print("PASS: " + label); fflush(stdout)
    }
    static func rejects(_ label: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch { try expect(true, label); return }; throw KinoError("FAIL (accepted): " + label)
    }
    static func waitFor(_ label: String, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(30)
        while !condition() && Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
        try expect(condition(), label)
    }
    static func main() async throws {
        let a=CommandLine.arguments, fm=FileManager.default
        let requestedArea=URL(fileURLWithPath:a[1]), fixture=try MakeMKVInput.canonical(URL(fileURLWithPath:a[2])), real=MediaInfoClient(url:URL(fileURLWithPath:a[3]))
        try fm.createDirectory(at:requestedArea,withIntermediateDirectories:true)
        let area=try MakeMKVInput.canonical(requestedArea)
        let mkv=fixture.appendingPathComponent("Track Test.mkv"), m2ts=fixture.appendingPathComponent("Test Disc/BDMV/STREAM/00000.m2ts")
        let before=SHA256.hash(data:try Data(contentsOf:mkv))
        let report=try real.report(mkv,runner:ProcessRunner())
        for field in ["General", "Unique ID", "Complete name", "Matroska", "Duration", "Video", "Audio", "Text", "Menu", "Writing application", "Language"] {
            try expect(report.text.contains(field), "Actual MediaInfo includes " + field)
        }
        let direct=try ProcessRunner().run(real.url,["--Output=TEXT","--Language=",mkv.path])
        try expect(report.text == String(data:direct.out,encoding:.utf8), "Keep the real MediaInfo report verbatim, including native labels and units")
        let transport=try real.report(m2ts,runner:ProcessRunner())
        try expect((transport.text.contains("BDAV") || transport.text.contains("MPEG-TS")) && transport.text.contains("Video"), "Actual MediaInfo reads original M2TS streams")
        let literal=area.appendingPathComponent("Film $(touch NEVER), é.mkv");try fm.copyItem(at:mkv,to:literal)
        try expect(try real.report(literal,runner:ProcessRunner()).text.contains(literal.path), "Read a literal Unicode filename without shell interpretation")
        try expect(!fm.fileExists(atPath:area.appendingPathComponent("NEVER").path), "No shell side effect")
        try expect(SHA256.hash(data:try Data(contentsOf:mkv)) == before, "Actual MediaInfo does not modify the source")
        let cli=area.appendingPathComponent("mediainfo"), mode=area.appendingPathComponent("mode"), marker=area.appendingPathComponent("started")
        try fm.copyItem(at:URL(fileURLWithPath:a[4]),to:cli);try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:cli.path)
        let synthetic=MediaInfoClient(url:cli)
        func setMode(_ value:String) throws { try value.write(to:mode,atomically:true,encoding:.utf8);try? fm.removeItem(at:marker) }
        for value in ["wrong-version", "error", "invalid", "oversized", "changed"] {
            try setMode(value)
            let file=area.appendingPathComponent(value+".mkv");try fm.copyItem(at:mkv,to:file)
            try rejects("Reject synthetic \(value) without displaying a partial or stale report") { _=try synthetic.report(file,runner:ProcessRunner()) }
        }
        try rejects("Reject missing source files") { _=try real.report(area.appendingPathComponent("missing.mkv"),runner:ProcessRunner()) }
        try rejects("Reject remote URLs") { _=try real.report(URL(string:"https://example.invalid/film.mkv")!,runner:ProcessRunner()) }
        let suite="Kino.MediaInfoTests."+UUID().uuidString, prefs=UserDefaults(suiteName:suite)!
        let model=Library(defaults:prefs,sessionURL:nil,restore:false,previews:false,notifications:false,mediaInfoClient:synthetic)
        defer { prefs.removePersistentDomain(forName:suite) }
        // Imports resolve file aliases; Foundation also normalizes /private/var
        // differently across macOS versions. Assert actual file identity.
        let importAlias=area.appendingPathComponent("Original movie.mkv")
        try fm.createSymbolicLink(at:importAlias,withDestinationURL:mkv)
        model.addSources([importAlias])
        try await waitFor("MKV source available for the native information action") { !model.scanning && model.canOpenMediaInfo }
        try setMode("normal");model.openMediaInfo()
        try await waitFor("Library receives the information report") { !model.analysingMediaInfo }
        guard let received=model.mediaInfoReport else {
            throw KinoError("No information report: \(model.mediaInfoIssue ?? "no error"); selected=\(model.mediaInfoFileID); files=\(model.mediaInfoFiles.map(\.id))")
        }
        try expect(model.showMediaInfo && MakeMKVInput.canonical(received.source).path == mkv.path, "Information is associated with the selected original file")
        model.showMediaInfo=false
        for quit in [false,true] {
            try setMode("slow");model.openMediaInfo()
            try await waitFor("MediaInfo read started") { fm.fileExists(atPath:marker.path) }
            try expect(!model.canExport && !model.canCloseSource && !model.canCreateISO, "An active report protects its source from competing jobs and removal")
            if quit { await model.cleanup() } else { model.cancelMediaInfo() }
            try await waitFor("Read cancellation finishes") { !model.analysingMediaInfo }
            try expect(model.mediaInfoReport == nil && model.mediaInfoIssue == "Reading cancelled.", "\(quit ? "Normal quit" : "Cancel") discards the incomplete report")
            model.showMediaInfo=false
        }
        var title=MediaTitle(id:"playlist",url:fixture.appendingPathComponent("Test Disc/BDMV/PLAYLIST/00000.mpls"),duration:4,bytes:0,clips:["00000.m2ts","00001.m2ts","00000.m2ts"],isPlaylist:true,outputName:"Film")
        title.previewSources=[.init(id:0,url:m2ts,duration:2),.init(id:1,url:m2ts.deletingLastPathComponent().appendingPathComponent("00001.m2ts"),duration:1),.init(id:2,url:m2ts,duration:1)]
        let files=MediaInfoSource.files(for:title)
        try expect(files.count==2 && files[0].url==m2ts, "Playlist information offers distinct original streams, without inventing a concatenated file")
        try expect(SHA256.hash(data:try Data(contentsOf:mkv)) == before, "Original MKV remains unchanged after success, errors and cancellation")
        print("\(count) MediaInfo checks passed (real included CLI plus synthetic error/lifecycle cases).")
    }
}
