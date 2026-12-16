import AppKit

@main @MainActor struct DependencyInstallerTests {
    static var count = 0
    static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try value() else { throw KinoError("FAIL: " + message) }
        count += 1; print("PASS: " + message); fflush(stdout)
    }
    static func reject(_ message: String, _ body: () throws -> Void) throws {
        do { try body() } catch { count += 1; print("PASS: " + message); return }
        throw KinoError("FAIL (accepted): " + message)
    }
    static func main() async {
        do { try await run() } catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
    }
    static func run() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL, fixture = URL(fileURLWithPath: CommandLine.arguments[2]), fm = FileManager.default
        let tools = root.appendingPathComponent("tools")
        try fm.createDirectory(at: tools, withIntermediateDirectories: true)
        func brew(_ mode: String) throws -> URL {
            let file = tools.appendingPathComponent(mode)
            if !fm.fileExists(atPath: file.path) { try fm.copyItem(at: fixture, to: file) }
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            return file
        }
        let installed = try HomebrewInstaller(url: brew("success")).install(runner: ProcessRunner())
        try expect(installed.0.version.hasPrefix("mkvmerge v104.0"), "Install verifies the newly installed mkvmerge")
        try expect(installed.0.url.path.contains("Package é ' $()"), "A literal installation prefix is never interpreted by a shell")
        try expect(installed.1.contains("Synthetic MKVToolNix"), "Installation output remains available")
        let records = try String(contentsOf: root.appendingPathComponent("calls.jsonl"), encoding: .utf8).split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        try expect(records.compactMap { $0["args"] as? [String] } == [["--version"], ["install", "--formula", "mkvtoolnix"], ["--prefix", "mkvtoolnix"]], "Only the fixed formula installation and verification commands run")
        try expect(records.allSatisfy { ($0["env"] as? [String: String])?.values.allSatisfy { $0 == "1" } == true }, "Homebrew auto-update, analytics, cleanup and interactive prompts are disabled")
        for mode in ["incompatible", "fail", "missing", "invalid", "bad-prefix"] {
            try reject(mode + " cannot report a successful installation") { _ = try HomebrewInstaller(url: brew(mode)).install(runner: ProcessRunner()) }
        }
        let suite = "fr.arkemys.kino.install-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = Library(defaults: defaults, sessionURL: nil, restore: false, previews: false, notifications: false, homebrew: try brew("slow"))
        for _ in 0..<300 where library.checkingEngine || library.engine == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        library.engine = nil
        try expect(library.canInstallMKVToolNix, "Missing MKVToolNix exposes an explicit installation action")
        library.installMKVToolNix(); library.installMKVToolNix()
        try expect(library.installingMKVToolNix && !library.canInstallMKVToolNix && !library.canCreateISO && !library.canExport, "A running installation prevents duplicate starts and media jobs")
        await library.cleanup()
        try expect(!library.installingMKVToolNix && library.engine != nil && library.installIssue == nil, "Normal cleanup waits for Homebrew to finish and verifies its installation")
        try expect(defaults.string(forKey: "engine") == library.engine?.url.path, "The verified installation is selected and persisted")
        library.homebrew = try brew("fail"); library.engine = nil
        library.installMKVToolNix(); await library.cleanup()
        try expect(!library.installingMKVToolNix && library.engine == nil && library.installIssue?.contains("Synthetic permission error") == true, "Failed Homebrew installation remains a visible failure")
        library.homebrew = nil; library.engine = nil
        library.installMKVToolNix()
        try expect(!library.canInstallMKVToolNix && !library.installingMKVToolNix, "Missing Homebrew cannot trigger an installation")
        print("\(count) dependency installation checks passed (synthetic Homebrew; no system package installation)")
    }
}
