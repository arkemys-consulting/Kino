import Foundation

struct HomebrewInstaller: Sendable {
    let url: URL
    static func discover() -> URL? {
        let path = "/opt/homebrew/bin/brew"
        return FileManager.default.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
    }
    static let environment = ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_ENV_HINTS": "1", "NONINTERACTIVE": "1"]
    func install(runner: ProcessRunner, onLine: @escaping @Sendable (String) -> Void = { _ in }) throws -> (Engine, String) {
        let identity = try runner.run(url, ["--version"], timeout: 15, environment: Self.environment)
        guard identity.status == 0, identity.text.hasPrefix("Homebrew ") else { throw KinoError("This executable is not a working Homebrew installation.") }
        let result = try runner.run(url, ["install", "--formula", "mkvtoolnix"], environment: Self.environment, onLine: onLine)
        guard result.status == 0, result.terminationSignal == nil else { throw KinoError("Homebrew could not install MKVToolNix. \(String(result.text.suffix(12000)))") }
        let prefix = try runner.run(url, ["--prefix", "mkvtoolnix"], timeout: 15, environment: Self.environment)
        let path = String(decoding: prefix.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard prefix.status == 0, path.hasPrefix("/"), !path.contains("\n"), !path.contains("\r") else { throw KinoError("Homebrew did not return the MKVToolNix installation folder. \(prefix.text)") }
        let bin = URL(fileURLWithPath: path).appendingPathComponent("bin")
        var version = ""
        for name in ["mkvmerge", "mkvextract"] {
            let tool = bin.appendingPathComponent(name)
            guard FileManager.default.isExecutableFile(atPath: tool.path) else { throw KinoError("Homebrew finished, but \(name) is missing. \(String(result.text.suffix(6000)))") }
            let checked = try runner.run(tool, ["--version"], timeout: 15)
            guard checked.status == 0, checked.terminationSignal == nil, checked.text.hasPrefix(name + " v") else { throw KinoError("The installed \(name) could not be verified. \(checked.text)") }
            if name == "mkvmerge" { version = checked.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return (Engine(url: bin.appendingPathComponent("mkvmerge"), version: version), String(result.text.suffix(12000)))
    }
}
