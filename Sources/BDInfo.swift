import Foundation

/// Adapter for Kino's included bdinfo-rs, with an optional user-chosen executable.
/// Reports are kept verbatim; no shell, runtime downloads or source writes.
struct BDInfoInput: Sendable {
    let url: URL
    static func resolve(_ source: URL) throws -> Self {
        let fm = FileManager.default, value = source.standardizedFileURL
        guard value.isFileURL, fm.isReadableFile(atPath: value.path) else { throw KinoError("This Blu-ray source is unavailable. Reconnect it and try again.") }
        let isDirectory = (try? value.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        if !isDirectory, value.pathExtension.lowercased() == "iso" { return .init(url: value) }
        if !isDirectory, !["mpls", "m2ts", "mts"].contains(value.pathExtension.lowercased()) {
            throw KinoError("BDInfo analyses Blu-ray ISO images and BDMV folders. Existing MKVs use Kino’s track details.")
        }
        var folder = isDirectory ? value : value.deletingLastPathComponent()
        for _ in 0..<4 {
            if folder.lastPathComponent.uppercased() == "BDMV" { folder.deleteLastPathComponent() }
            if let bdmv = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]).first(where: {
                $0.lastPathComponent.uppercased() == "BDMV" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }), fm.isReadableFile(atPath: bdmv.path) { return .init(url: folder) }
            if isDirectory { break }
            folder.deleteLastPathComponent()
        }
        throw KinoError("No BDMV folder was found for this source. Open its Blu-ray folder or ISO in Kino first.")
    }
    static func playlist(_ name: String) throws -> String {
        let value = name.uppercased()
        guard value.range(of: #"^[0-9]{5}\.MPLS$"#, options: .regularExpression) != nil else { throw KinoError("Select a Blu-ray playlist to analyse this title.") }
        return value
    }
}

struct BDInfoReport: Sendable {
    let text: String
    let log: String
    let version: String
    var hasWarnings: Bool { text.uppercased().contains("WARNING:") || log.lowercased().contains("warning") || log.lowercased().contains("short stream") }
}

struct BDInfoClient: Sendable {
    let url: URL
    static let projectURL = URL(string: "https://www.videohelp.com/software/bdinfo-rs")!
    static var bundledExecutable: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/bdinfo-rs") }
    static var includedVersion: String {
        guard let file = Bundle.main.resourceURL?.appendingPathComponent("ThirdParty/BDInfo.json"),
              let data = try? Data(contentsOf: file), let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return info["version"] as? String ?? ""
    }
    static func discover(chosen: String?, bundled: URL = bundledExecutable, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self? {
        let paths = [chosen, bundled.path].compactMap { $0 } + ["/opt/homebrew/bin/bdinfo-rs", home.appendingPathComponent(".local/bin/bdinfo-rs").path]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) && (try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }) else { return nil }
        return .init(url: URL(fileURLWithPath: path))
    }
    func validate(runner: ProcessRunner) throws -> String {
        let version = try runner.run(url, ["--version"], timeout: 10)
        let text = version.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard version.status == 0, version.terminationSignal == nil, text.hasPrefix("bdinfo-rs "), text.utf8.count <= 200 else {
            throw KinoError("Choose the native macOS bdinfo-rs executable for your processor. \(String(version.text.suffix(1500)))")
        }
        let help = try runner.run(url, ["--help"], timeout: 10)
        guard help.status == 0, help.terminationSignal == nil, help.text.contains("Usage: bdinfo-rs"), help.text.contains("--mpls"), help.text.contains("--whole"),
              help.text.contains("--show-short-playlists"), help.text.contains("--show-looping-playlists") else {
            throw KinoError("This bdinfo-rs executable does not support the required playlist options. Choose a current native macOS build.")
        }
        return text
    }
    func scan(_ input: BDInfoInput, playlist: String?, runner: ProcessRunner,
              temporaryParent: URL = FileManager.default.temporaryDirectory,
              onLine: @escaping @Sendable (String) -> Void = { _ in }) throws -> BDInfoReport {
        let version = try validate(runner: runner), fm = FileManager.default
        let folder = temporaryParent.appendingPathComponent("kino-bdinfo-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        var options = try playlist.map { ["--mpls", try BDInfoInput.playlist($0)] } ?? ["--whole"]
        // Rust's default list filters can hide short extras or looping titles.
        // A requested playlist or Whole Disc must include them explicitly.
        options += ["--show-short-playlists", "--show-looping-playlists"]
        let result = try runner.run(url, options + [input.url.path, folder.path], onLine: onLine)
        try runner.check()
        // bdinfo-rs uses 3 for a completed report with unreadable-file warnings.
        guard [0, 3].contains(result.status), result.terminationSignal == nil else {
            let reason = result.terminationSignal.map { "signal \($0)" } ?? "exit code \(result.status)"
            throw KinoError("BDInfo stopped (\(reason)). \(String(result.text.suffix(6000)))")
        }
        let reports = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            .filter { $0.pathExtension.lowercased() == "txt" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !reports.isEmpty, reports.count <= 32 else { throw KinoError("BDInfo did not produce a readable report. \(String(result.text.suffix(6000)))") }
        var texts: [String] = [], total = 0
        for file in reports {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            total += values.fileSize ?? 8_000_001
            guard values.isRegularFile == true, values.isSymbolicLink != true, total <= 8_000_000 else { throw KinoError("BDInfo produced an unsupported report file or more than 8 MB of text.") }
            let data = try Data(contentsOf: file)
            guard data.count <= 8_000_000, let text = String(data: data, encoding: .utf8), text.contains("Disc Size:"), text.contains("PLAYLIST REPORT:") else {
                throw KinoError("BDInfo did not produce a complete playlist report. \(String(result.text.suffix(3000)))")
            }
            texts.append(text)
        }
        let warning = result.status == 3 ? "\nWarning: bdinfo-rs completed with unreadable files (exit code 3)." : ""
        return .init(text: texts.joined(separator: "\n\n"), log: String(result.text.suffix(12000)) + warning, version: version)
    }
}
