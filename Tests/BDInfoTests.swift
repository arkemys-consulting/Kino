import AppKit
import CryptoKit

@main @MainActor struct BDInfoTests {
    static var count = 0
    static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try value() else { throw KinoError("FAIL: " + message) }
        count += 1; print("PASS: " + message); fflush(stdout)
    }
    static func reject(_ message: String, _ body: () throws -> Void) throws {
        do { try body() } catch { count += 1; print("PASS: " + message); return }
        throw KinoError("FAIL (accepted): " + message)
    }
    static func wait(_ message: String, _ condition: () -> Bool) async throws {
        let until = Date().addingTimeInterval(12)
        while !condition() && Date() < until { try await Task.sleep(nanoseconds: 20_000_000) }
        guard condition() else { throw KinoError("Timed out: " + message) }
    }
    static func main() async {
        do { try await run() }
        catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
    }
    static func run() async throws {
        let fm = FileManager.default, root = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL, standin = URL(fileURLWithPath: CommandLine.arguments[2])
        let source = root.appendingPathComponent("Disc é ' $()"), bdmv = source.appendingPathComponent("BDMV"), playlists = bdmv.appendingPathComponent("PLAYLIST")
        try fm.createDirectory(at: playlists, withIntermediateDirectories: true)
        try fm.createDirectory(at: bdmv.appendingPathComponent("STREAM"), withIntermediateDirectories: false)
        let playlist = playlists.appendingPathComponent("00004.mpls"), stream = bdmv.appendingPathComponent("STREAM/00009.m2ts")
        try Data("synthetic playlist".utf8).write(to: playlist); try Data("synthetic stream".utf8).write(to: stream)
        try Data("Original source sentinel".utf8).write(to: source.appendingPathComponent("sentinel.txt"))
        func fingerprint() throws -> [String: Data] {
            var files: [String: Data] = [:]
            for case let file as URL in fm.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey])! where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { files[file.path] = Data(SHA256.hash(data: try Data(contentsOf: file))) }
            return files
        }
        let original = try fingerprint()
        try expect(try BDInfoInput.resolve(source).url.path == source.path, "Disc root resolves without changing its literal name")
        try expect(try BDInfoInput.resolve(bdmv).url.path == source.path, "BDMV selection resolves to the disc root")
        try expect(try BDInfoInput.resolve(playlist).url.path == source.path && BDInfoInput.resolve(stream).url.path == source.path, "Playlist and raw stream selections resolve to their Blu-ray")
        let iso = root.appendingPathComponent("Image é.iso"); try Data("fixture".utf8).write(to: iso)
        try expect(try BDInfoInput.resolve(iso).url == iso, "ISO is passed directly without mounting or extracting it")
        let mkv = root.appendingPathComponent("Movie.mkv"); try Data().write(to: mkv)
        try reject("Existing MKVs cannot be misrepresented as Blu-ray analyses") { _ = try BDInfoInput.resolve(mkv) }
        try reject("Unavailable sources fail before analysis") { _ = try BDInfoInput.resolve(root.appendingPathComponent("missing.iso")) }
        for name in ["../00004.mpls", "00004.mpls,00005.mpls", "--whole", "0004.mpls"] {
            try reject("Invalid playlist names are rejected: \(name)") { _ = try BDInfoInput.playlist(name) }
        }
        let tools = root.appendingPathComponent("tools"), temporary = root.appendingPathComponent("temporary")
        try fm.createDirectory(at: tools, withIntermediateDirectories: false); try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
        func client(_ mode: String = "bdinfo-rs") throws -> BDInfoClient {
            let url = tools.appendingPathComponent(mode)
            if !fm.fileExists(atPath: url.path) { try fm.copyItem(at: standin, to: url); try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
            return .init(url: url)
        }
        let tool = try client(), input = try BDInfoInput.resolve(source)
        try expect(BDInfoClient.discover(chosen: tool.url.path)?.url == tool.url, "Configured executable is discovered independently")
        try expect(BDInfoClient.discover(chosen: nil, bundled: tool.url)?.url == tool.url, "The included executable is used without a separate installation")
        let override = try client("override")
        try expect(BDInfoClient.discover(chosen: override.url.path, bundled: tool.url)?.url == override.url, "An explicit custom executable can override the included version")
        try expect(BDInfoClient.discover(chosen: root.appendingPathComponent("missing").path, bundled: tool.url)?.url == tool.url, "A removed override falls back to the included executable")
        try expect(try tool.validate(runner: ProcessRunner()) == "bdinfo-rs 5.0.0", "bdinfo-rs identity and required capabilities are verified")
        let one = try tool.scan(input, playlist: "00004.mpls", runner: ProcessRunner(), temporaryParent: temporary)
        try expect(one.text.contains("--mpls") && one.text.contains("00004.MPLS") && one.text.contains("Disc é ' $()"), "Single playlist and literal source path travel in separate process arguments")
        let whole = try tool.scan(input, playlist: nil, runner: ProcessRunner(), temporaryParent: temporary)
        try expect(whole.text.contains("--whole") && !whole.text.contains("--mpls"), "Whole-disc mode is noninteractive")
        let image = try tool.scan(.init(url: iso), playlist: nil, runner: ProcessRunner(), temporaryParent: temporary)
        try expect(image.text.contains("Image é.iso"), "ISO scanning always supplies a separate temporary report folder")
        let warning = try client("warning").scan(input, playlist: nil, runner: ProcessRunner(), temporaryParent: temporary)
        try expect(warning.hasWarnings && !whole.hasWarnings, "BDInfo warnings remain visible in the unmodified report")
        let rust = try client("bdinfo-rs").scan(input, playlist: "00004.mpls", runner: ProcessRunner(), temporaryParent: temporary)
        try expect(rust.version == "bdinfo-rs 5.0.0" && rust.text.contains("--show-short-playlists") && rust.text.contains("--show-looping-playlists"), "bdinfo-rs capabilities are verified and filters cannot hide selected short extras")
        try expect(BDInfoReport(text: whole.text, log: "warning: short stream detected", version: "bdinfo-rs 5.0.0").hasWarnings, "Rust stderr/log warnings cannot be lost when the report body has no warning")
        for mode in ["classic", "bad-help", "incompatible", "fail", "empty", "invalid", "oversize", "symlink"] {
            try reject("\(mode) CLI/report cannot appear as a successful analysis") { _ = try client(mode).scan(input, playlist: nil, runner: ProcessRunner(), temporaryParent: temporary) }
        }
        try expect(try fm.contentsOfDirectory(atPath: temporary.path).isEmpty, "Every successful and failed scan removes its owned report workspace")
        let cancel = ProcessRunner(), slow = try client("slow")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { cancel.cancel() }
        let task = Task.detached { try slow.scan(input, playlist: nil, runner: cancel, temporaryParent: temporary) }
        do { _ = try await task.value; throw KinoError("Cancellation unexpectedly succeeded") }
        catch is CancellationError { count += 1; print("PASS: Cancelling terminates the scan process") }
        try expect(try fm.contentsOfDirectory(atPath: temporary.path).isEmpty && fingerprint() == original, "Cancellation removes reports without changing source files")

        let suite = "fr.arkemys.kino.bdinfo-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(slow.url.path, forKey: "bdinfo")
        let library = Library(defaults: defaults, sessionURL: nil, restore: false, previews: false, notifications: false)
        try await wait("engine discovery") { !library.checkingEngine && library.engine != nil }
        library.sources = [.init(id: source.path, url: source, name: "Test Disc", root: bdmv)]
        library.activeSourceID = source.path; library.sourceURL = source
        var title = MediaTitle(id: playlist.path, url: playlist, duration: 3, bytes: 15, clips: [], isPlaylist: true, outputName: "Film")
        title.sourceID = source.path; library.titles = [title]; library.focused = title.id
        library.openBDInfo()
        try expect(library.showBDInfo && library.bdInfoPlaylist == "00004.mpls" && !library.bdInfoWholeDisc, "Report opens with the focused title selected")
        library.startBDInfo()
        try await wait("scan started") { library.analysingBDInfo }
        try expect(!library.canCloseSource && !library.canCreateISO && !library.canPrepareMakeMKV && !library.canExport, "An active analysis protects source removal and incompatible operations")
        library.closeAllSources(); library.addSources([iso])
        try expect(library.sources.count == 1 && library.sources[0].url == source, "Close/import commands cannot remove or replace a scanned source")
        library.cancelBDInfo()
        try await wait("cancel completed") { !library.analysingBDInfo }
        try expect(library.bdInfoReport == nil && library.bdInfoIssue == nil && library.bdInfoStatus == "Analysis cancelled", "Cancellation is shown separately from failure and produces no report")
        library.startBDInfo(); await library.cleanup()
        try expect(!library.analysingBDInfo && !library.cancellingBDInfo, "Normal application cleanup waits for the analysis before releasing its source")
        try expect(try fingerprint() == original, "Library analysis lifecycle leaves every source unchanged")

        if CommandLine.arguments.count > 4 {
            let real = BDInfoClient(url: URL(fileURLWithPath: CommandLine.arguments[3])), disc = URL(fileURLWithPath: CommandLine.arguments[4])
            func realFingerprint() throws -> [String: Data] {
                var hashes: [String: Data] = [:]
                for case let file as URL in fm.enumerator(at: disc, includingPropertiesForKeys: [.isRegularFileKey])! where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { hashes[file.path] = Data(SHA256.hash(data: try Data(contentsOf: file))) }
                if CommandLine.arguments.count > 5 { let path = CommandLine.arguments[5]; hashes[path] = Data(SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: path)))) }
                return hashes
            }
            let realOriginal = try realFingerprint()
            let analysed = try await Task.detached { try real.scan(BDInfoInput.resolve(disc), playlist: "00000.MPLS", runner: ProcessRunner(), temporaryParent: temporary) }.value
            try expect(["00000.MPLS", "VIDEO:", "AUDIO:", "French", "English", "MPEG-4 AVC"].allSatisfy(analysed.text.contains), "Real bdinfo-rs produces a selected-playlist video/audio report")
            let all = try await Task.detached { try real.scan(BDInfoInput.resolve(disc), playlist: nil, runner: ProcessRunner(), temporaryParent: temporary) }.value
            try expect(all.text.contains("00002.MPLS") && all.text.contains("PLAYLIST REPORT:") && !all.hasWarnings, "Real bdinfo-rs whole-disc scanning includes the one-second bonus without warnings")
            if CommandLine.arguments.count > 5 {
                let imageURL = URL(fileURLWithPath: CommandLine.arguments[5])
                let imageReport = try await Task.detached { try real.scan(BDInfoInput.resolve(imageURL), playlist: "00000.MPLS", runner: ProcessRunner(), temporaryParent: temporary) }.value
                try expect(imageReport.text.contains("00000.MPLS") && imageReport.text.contains("VIDEO:") && imageReport.text.contains("AUDIO:") && !imageReport.hasWarnings, "Real bdinfo-rs reads a generated UDF ISO without mounting it")
            }
            try expect(try realFingerprint() == realOriginal, "Real bdinfo-rs leaves all Blu-ray and ISO source payloads unchanged")
        }
        print("\(count) BDInfo checks passed (CLI stand-in explicitly synthetic; optional real native CLI checks identified above)")
    }
}
