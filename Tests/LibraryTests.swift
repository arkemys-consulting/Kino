import Foundation
import CryptoKit

@main @MainActor struct LibraryTests {
    static var count = 0
    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw KinoError("FAIL: " + message) }
        count += 1; print("PASS: " + message); fflush(stdout)
    }
    static func waitFor(_ message: String, timeout: Double = 20, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        guard condition() else { throw KinoError("Timed out: " + message) }
    }
    static func main() async throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath(), iso = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
        let library = Library(sessionURL: nil, restore: false, previews: false, notifications: false)
        var failure: Error?
        do {
            try await waitFor("engine detection") { library.engine != nil }
            let engine = library.engine!.url
            let destination = base.appendingPathComponent("Chosen output folder")
            library.destination = destination
            let file = base.appendingPathComponent("Track Test.mkv")
            let original = SHA256.hash(data: try Data(contentsOf: file))
            library.open(file)
            try await waitFor("MKV inspection") { library.canExport }
            try expect(library.canCloseSource && library.current != nil, "An imported MKV can be closed")
            library.search = "old search"; library.showRaw = true; library.notes = ["old note"]; library.showNotes = true
            library.jobs = [ExportJob(title: "Finished", output: base.appendingPathComponent("retained.mkv"))]
            library.showJobs = true; library.error = "old error"
            let output = base.appendingPathComponent("retained.mkv")
            try Data("completed output stays here".utf8).write(to: output)
            library.closeSource()
            try expect(library.sourceURL == nil && library.sourceName.isEmpty && library.titles.isEmpty && library.current == nil, "Close Source returns to the empty import state immediately")
            try expect(!library.canExport && !library.canCloseSource, "An empty library cannot export or close another source")
            try expect(library.search.isEmpty && !library.showRaw && library.notes.isEmpty && !library.showNotes && library.jobs.count == 1 && library.showJobs && library.error == nil, "Source-specific selections reset while independent batch history remains")
            try expect(library.engine?.url == engine && library.destination == destination, "Closing preserves the engine and output folder")
            try expect(SHA256.hash(data: Data(contentsOf: file)) == original && String(contentsOf: output, encoding: .utf8) == "completed output stays here", "Closing deletes neither original media nor completed MKVs")

            library.open(file)
            try await waitFor("reopening after close") { library.canExport }
            let second = base.appendingPathComponent("Second.mkv")
            try FileManager.default.copyItem(at: file, to: second)
            library.open(second) // Engine refresh is still pending when Close Source wins.
            library.closeSource()
            await library.refreshEngine()
            try await Task.sleep(nanoseconds: 300_000_000)
            try expect(library.sourceURL == nil && library.titles.isEmpty, "An older asynchronous Open cannot restore a closed source")

            library.open(base.appendingPathComponent("Test Disc"))
            try await waitFor("Blu-ray catalogue") { !library.scanning && !library.titles.isEmpty }
            library.closeSource()
            await library.cleanup()
            try expect(library.sourceURL == nil && library.titles.isEmpty && library.inspecting == nil, "Cancelled track inspections cannot repopulate the empty view")

            library.open(file)
            try await waitFor("source for busy-state checks") { library.canExport && library.sourceURL == file }
            library.exporting = true
            library.closeSource()
            try expect(!library.canCloseSource && library.sourceURL == file && !library.titles.isEmpty, "Close Source cannot discard a conversion in progress")
            library.exporting = false; library.scanning = true
            library.closeSource()
            try expect(!library.canCloseSource && library.sourceURL == file, "Close Source waits for source mounting/catalogue discovery")
            library.scanning = false
            library.closeSource()

            let isoHash = SHA256.hash(data: try Data(contentsOf: iso))
            library.open(iso)
            try await waitFor("read-only ISO inspection", timeout: 30) { library.canExport }
            let mountedFile = library.titles.first!.url
            try expect(FileManager.default.fileExists(atPath: mountedFile.path), "The ISO source is mounted and readable")
            library.closeSource()
            try expect(library.sourceURL == nil && library.titles.isEmpty, "Closing an ISO immediately returns to the empty view")
            try await waitFor("owned ISO ejection", timeout: 30) { !FileManager.default.fileExists(atPath: mountedFile.path) }
            try expect(library.error == nil, "Closing ejects the app-owned ISO after track reads finish")
            try expect(SHA256.hash(data: Data(contentsOf: iso)) == isoHash, "The original ISO remains byte-identical")
            library.open(file)
            try await waitFor("import after ISO removal") { library.canExport }
            try expect(library.sourceURL == file && library.destination == destination, "A fresh source opens normally after ISO release")
        } catch { failure = error }
        await library.cleanup()
        if let failure = failure { throw failure }
        print("\(count) source lifecycle checks passed")
    }
}
