import AppKit
import CryptoKit

@main @MainActor struct MakeMKVTests {
    static var count = 0
    static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try value() else { throw KinoError("FAIL: " + message) }; count += 1; print("PASS: " + message); fflush(stdout)
    }
    static func rejects(_ message: String, _ action: () throws -> Void) throws {
        var failed = false
        do { try action() } catch { failed = true }
        try expect(failed, message)
    }
    static func waitFor(_ label: String, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(30)
        while !condition() && Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
        try expect(condition(), label)
    }
    static func main() async throws {
        let fm = FileManager.default
        let base = try MakeMKVInput.canonical(URL(fileURLWithPath: CommandLine.arguments[1]))
        let iso = try MakeMKVInput.canonical(URL(fileURLWithPath: CommandLine.arguments[2]))
        let standin = URL(fileURLWithPath: CommandLine.arguments[3])
        let area = base.appendingPathComponent("MakeMKV transport")
        try fm.createDirectory(at: area, withIntermediateDirectories: true)
        let executable = area.appendingPathComponent("makemkvcon")
        try fm.copyItem(at: standin, to: executable); try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let mode = area.appendingPathComponent("transport-mode"), marker = area.appendingPathComponent("transport-started")
        func setMode(_ value: String) throws { try value.write(to: mode, atomically: true, encoding: .utf8); try? fm.removeItem(at: marker) }
        let media = base.appendingPathComponent("Track Test.mkv"), original = SHA256.hash(data: try Data(contentsOf: media))
        let source = area.appendingPathComponent("Disc $(touch NEVER), é")
        let bdmv = source.appendingPathComponent("BDMV"), index = bdmv.appendingPathComponent("index.bdmv")
        try fm.createDirectory(at: bdmv, withIntermediateDirectories: true); try Data("index".utf8).write(to: index)
        let race = area.appendingPathComponent("Race result")
        let config = ["media": media.path, "index": index.path, "race": race.path]
        try JSONSerialization.data(withJSONObject: config).write(to: area.appendingPathComponent("transport.json"))
        try setMode("normal")
        let engine = try Engine.discover(chosen: nil), client = MakeMKVClient(url: executable)
        try expect(MakeMKVClient.discover(chosen: executable.path)?.url == executable, "Discover a user-managed CLI independently from MKVToolNix")
        try expect(MakeMKVClient.discover(chosen: area.path)?.url != area, "An ordinary searchable directory is not accepted as a MakeMKV executable")
        let bundle = area.appendingPathComponent("MakeMKV.app"), bundledCLI = bundle.appendingPathComponent("Contents/MacOS/makemkvcon")
        try fm.createDirectory(at: bundledCLI.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: executable, to: bundledCLI)
        try expect(MakeMKVClient.discover(chosen: bundle.path)?.url == bundledCLI, "A separately installed MakeMKV app resolves to its CLI")
        let cliLink = area.appendingPathComponent("linked-makemkvcon")
        try fm.createSymbolicLink(at: cliLink, withDestinationURL: executable)
        try expect(MakeMKVClient.discover(chosen: cliLink.path)?.url == cliLink, "A Homebrew-style CLI symlink keeps its stable executable path")

        let input = try MakeMKVInput.file(source), isoInput = try MakeMKVInput.file(iso)
        let signalOutput = ProcessOutput(status: 11, terminationSignal: 11, out: Data("MSG:3307,0,0,\"AACS directory not present, assuming unencrypted disc\"\n".utf8), err: Data("native diagnostic".utf8))
        let signalFailure = client.failure(signalOutput, fallback: "No titles")
        try expect(signalFailure.unexpectedStop && signalFailure.message.contains("signal 11") && signalFailure.message.contains("AACS directory") && signalFailure.message.contains("native diagnostic"), "Preserve signal, robot messages and stderr when MakeMKV stops unexpectedly")
        try expect(!signalFailure.message.contains("activation"), "A crash does not invent an activation problem")
        try setMode("signal")
        let signalled = try ProcessRunner().run(executable, client.arguments(for: input) + ["info", input.token])
        try expect(signalled.terminationSignal == 15 && signalled.status == 15, "ProcessRunner distinguishes a signal from a normal exit without crashing the test app")
        try setMode("crash")
        let exited = try ProcessRunner().run(executable, client.arguments(for: input) + ["info", input.token])
        try expect(exited.terminationSignal == nil && exited.status == 139 && client.failure(exited, fallback: "No titles").unexpectedStop, "Recognize exit 139 while retaining its actual normal-exit status")
        try setMode("normal")
        try expect(input.token == "file:" + index.path && (try MakeMKVInput.file(bdmv)).token == input.token && (try MakeMKVInput.file(index)).token == input.token, "Resolve folder, BDMV and index sources without shell interpretation")
        try expect(isoInput.token == "iso:" + iso.path, "Use the ISO source protocol without mounting or modifying it")
        try rejects("Reject unrelated MKV inputs in the Blu-ray preparation step") { _ = try MakeMKVInput.file(media) }
        let backup = source.appendingPathComponent("discatt.dat"); try Data("synthetic metadata".utf8).write(to: backup)
        try expect((try MakeMKVInput.file(source)).token == "file:" + backup.path, "Recognize a MakeMKV backup entry without reading or acquiring keys")
        try fm.removeItem(at: backup)
        try expect(MakeMKVProtocol.fields(#"0,"Film, \"sample\"","a\\b""#) == ["0", "Film, \"sample\"", "a\\b"], "Decode quoted commas, quotes and backslashes in robot records")
        try expect(MakeMKVProtocol.fields("\"unclosed") == nil && MakeMKVProtocol.progress("PRGV:50,25,100") == 0.25 && MakeMKVProtocol.progress("PRGV:0,nan,0") == nil, "Reject malformed records and use aggregate numeric progress")
        let drives = try client.drives(runner: ProcessRunner())
        try expect(drives.count == 1 && drives[0].id == 0 && drives[0].device == "/dev/synthetic", "Recognize documented and extended physical-drive records")
        let info = try client.inspect(input, runner: ProcessRunner()) { _ in }
        try expect(info.titles.map(\.id) == [0, 1] && info.titles.filter(\.included).map(\.id) == [0] && info.titles[0].name == "Film, \"sample\"", "List short extras and default only the longest title")
        let fingerprint = try input.fingerprint(), signature = try isoInput.fingerprint()
        let prepared = try client.extract(input, titles: info.titles, expected: fingerprint, output: area.appendingPathComponent("Film and bonus"), engine: engine, runner: ProcessRunner()) { _, _ in }
        try expect(prepared.count == 2 && prepared.allSatisfy { (try? Data(contentsOf: $0)).map { SHA256.hash(data: $0) == original } == true }, "Verify film and bonus MKVs independently, preserving synthetic stream payloads")
        let calls = try String(contentsOf: area.appendingPathComponent("transport-calls.jsonl"), encoding: .utf8).split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String] }
        try expect(calls.contains { $0.contains(input.token) && $0.contains("--noscan") } && calls.filter { $0.contains("mkv") }.allSatisfy { !$0.contains("all") && !$0.contains("--decrypt") }, "Pass literal source paths and explicit title IDs with no backup or shell command")
        try rejects("Never overwrite a previously prepared folder") { _ = try client.extract(input, titles: info.titles, expected: fingerprint, output: prepared[0].deletingLastPathComponent(), engine: engine, runner: ProcessRunner()) { _, _ in } }
        try rejects("Reject output inside the source folder") { _ = try client.extract(input, titles: info.titles, expected: fingerprint, output: source.appendingPathComponent("recursive"), engine: engine, runner: ProcessRunner()) { _, _ in } }
        var longTitle = info.titles[0]; longTitle.duration = 7200
        try rejects("Reject an MKV much shorter than the selected feature") { _ = try client.extract(input, titles: [longTitle], expected: fingerprint, output: area.appendingPathComponent("Truncated feature"), engine: engine, runner: ProcessRunner()) { _, _ in } }
        let fromISO = try client.extract(isoInput, titles: [info.titles[1]], expected: signature, output: area.appendingPathComponent("ISO bonus"), engine: engine, runner: ProcessRunner()) { _, _ in }
        try expect(fromISO.count == 1 && (try isoInput.fingerprint()) == signature, "Extract a single selected bonus from an unchanged ISO input")
        let physical = MakeMKVInput.physical(drives[0])
        let discOutput = try client.extract(physical, titles: [info.titles[0]], expected: [], output: area.appendingPathComponent("Disc film"), engine: engine, runner: ProcessRunner()) { _, _ in }
        try expect(discOutput.count == 1, "Revalidate the drive, disc and selected title before physical-disc extraction")
        try setMode("changed-disc")
        try rejects("Reject a disc changed after title selection") { _ = try client.extract(physical, titles: info.titles, expected: [], output: area.appendingPathComponent("Changed disc"), engine: engine, runner: ProcessRunner()) { _, _ in } }
        for value in ["error", "empty", "corrupt", "mutate", "race"] {
            try setMode(value)
            let output = value == "race" ? race : area.appendingPathComponent("Failed " + value)
            let signature = try input.fingerprint()
            try rejects("Reject \(value) and discard incomplete preparations") { _ = try client.extract(input, titles: info.titles, expected: signature, output: output, engine: engine, runner: ProcessRunner()) { _, _ in } }
            try expect(!fm.fileExists(atPath: output.path) || value == "race", "No failed batch is published for \(value)")
        }
        try expect((try fm.contentsOfDirectory(atPath: race.path)).isEmpty, "Atomic publication preserves a concurrently created destination")
        try expect(!(try fm.contentsOfDirectory(atPath: area.path)).contains { $0.hasPrefix(".kino-makemkv-") }, "Failed preparations clean only their own temporary workspaces")
        try setMode("normal")
        let suite = "Kino.MakeMKVTests." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defaults.set(executable.path, forKey: "makemkv")
        let library = Library(defaults: defaults, sessionURL: area.appendingPathComponent("Session.json"), restore: false, previews: false, notifications: false)
        defer { defaults.removePersistentDomain(forName: suite) }
        var failure: Error?
        do {
            try await waitFor("MKVToolNix ready") { library.engine != nil }
            for direct in [try MakeMKVInput.file(base.appendingPathComponent("Test Disc")), isoInput] {
                let before = try direct.fingerprint()
                try setMode("crash")
                library.inspectMakeMKV(direct)
                try await waitFor("MakeMKV crash reported") { library.makeMKVJob?.phase == .failed }
                try expect(library.makeMKVJob?.unexpectedStop == true && library.makeMKVJob?.details.contains("code 139") == true, "The failure sheet receives the crash status instead of an activation hint")
                let callsBefore = try Data(contentsOf: area.appendingPathComponent("transport-calls.jsonl"))
                library.openMakeMKVSourceInKino()
                try await waitFor("Original source opened directly") { !library.scanning && library.canExport }
                try expect(!library.showMakeMKV && library.sources.count == 1 && library.titles.contains { $0.audioCount > 0 } && library.makeMKVJob?.outputs.isEmpty == true, "Explicit direct opening restores original Blu-ray titles and tracks without claiming decryption")
                try expect(try Data(contentsOf: area.appendingPathComponent("transport-calls.jsonl")) == callsBefore && direct.fingerprint() == before, "Direct import bypasses MakeMKV and leaves the original source unchanged")
                library.closeAllSources()
            }
            try expect(MakeMKVJob(input: .physical(drives[0])).directSource == nil, "Physical-drive errors cannot offer an unsupported direct folder import")
            try setMode("normal")
            library.findMakeMKVDiscs()
            try await waitFor("Physical-drive selection ready") { !library.findingMakeMKVDrives }
            try expect(library.selectedMakeMKVDrive == 0, "Library exposes connected drive selection")
            library.inspectMakeMKV(input)
            try expect(library.usingMakeMKV && !library.canExport && !library.canCreateISO && !library.canCloseSource, "Source opening excludes competing MKV, ISO and close operations")
            try await waitFor("Title selection ready") { library.makeMKVJob?.phase == .ready }
            library.setMakeMKVTitle(1, included: true)
            library.makeMKVDestination = area; library.makeMKVFolderName = "Library prepared"
            library.prepareMakeMKVTitles()
            try await waitFor("Prepared MKVs created") { library.makeMKVJob?.phase == .created || library.makeMKVJob?.phase == .failed }
            try expect(library.makeMKVJob?.outputs.count == 2, "Library prepares the selected film and bonus")
            library.openPreparedMakeMKVs()
            try await waitFor("Prepared files imported into Kino") { !library.scanning && library.sources.count == 2 && library.canExport }
            try expect(library.titles.first?.tracks.contains { $0.type == "audio" } == true, "Prepared MKVs reopen with selectable audio and subtitles")
            for quit in [false, true] {
                try setMode("cancel")
                library.inspectMakeMKV(input)
                try await waitFor("Cancellation title selection") { library.makeMKVJob?.phase == .ready }
                library.makeMKVFolderName = quit ? "Quit result" : "Cancelled result"
                library.prepareMakeMKVTitles()
                try await waitFor("Synthetic extraction in progress") { fm.fileExists(atPath: marker.path) }
                if quit { await library.cleanup() } else { library.cancelMakeMKV() }
                try await waitFor("Cancelled preparation ended") { !library.usingMakeMKV }
                try expect(library.makeMKVJob?.phase == .cancelled && !fm.fileExists(atPath: area.appendingPathComponent(library.makeMKVFolderName).path), quit ? "Normal quit awaits MakeMKV and discards partial MKVs" : "Cancel waits for MakeMKV and discards partial MKVs")
                try expect(!(try fm.contentsOfDirectory(atPath: area.path)).contains { $0.hasPrefix(".kino-makemkv-") }, "No temporary extraction survives cancellation")
            }
        } catch { failure = error }
        await library.cleanup()
        if let failure = failure { throw failure }
        try expect(SHA256.hash(data: Data(contentsOf: media)) == original && (try isoInput.fingerprint()) == signature, "Original media and ISO remain unchanged")
        print("\(count) MakeMKV integration checks passed (synthetic transport; no decryption tested)")
    }
}
