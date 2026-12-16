import Foundation

@main struct PreviewTests {
    static var count = 0
    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw KinoError("FAIL: " + message) }
        count += 1; print("PASS: " + message)
    }
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]), runner = ProcessRunner()
        let mkv = root.appendingPathComponent("Track Test.mkv")
        var file = try DiscCatalog.read(mkv, runner: runner).titles[0]
        file.outputName = "A renamed output"
        try expect(file.preferredPreview?.url == mkv && file.previewSources.count == 1, "MKV preview opens the original, independently of its output name")
        let m2ts = root.appendingPathComponent("PGS Test.m2ts")
        let stream = try DiscCatalog.read(m2ts, runner: runner).titles[0]
        try expect(stream.preferredPreview?.url == m2ts, "M2TS preview directly targets the selected source file")
        for label in ["Late Tracks Disc", "Multi Late Tracks Disc", "Late Subtitle Disc", "Trimmed Late Tracks Disc"] {
            let disc = try DiscCatalog.read(root.appendingPathComponent(label), runner: runner)
            let title = disc.titles.first { $0.isPlaylist }!
            try expect(title.previewSources.map { $0.url.lastPathComponent } == title.clips, "\(label): preview files retain play-item order and repeated clips")
            let expected = label == "Late Subtitle Disc" ? "00005.m2ts" : label == "Trimmed Late Tracks Disc" ? "00009.m2ts" : "00004.m2ts"
            try expect(title.preferredPreview?.url.lastPathComponent == expected, "\(label): longest played item is selected; equal durations retain original order")
            try expect(title.previewSources.allSatisfy { $0.url.pathExtension == "m2ts" && FileManager.default.fileExists(atPath: $0.url.path) }, "\(label): every per-file preview is an existing M2TS, never an MPLS")
            let standalone = try DiscCatalog.read(title.url, runner: runner).titles[0]
            try expect(standalone.previewSources.map(\.url) == title.previewSources.map(\.url), "\(label): directly opened MPLS gets the same source previews")
        }
        print("\(count) source preview checks passed")
    }
}
