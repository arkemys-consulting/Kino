import Foundation
import Darwin

struct MediaInfoSource: Identifiable, Equatable, Sendable {
    let id: String
    let url: URL
    var label: String { url.lastPathComponent }
    static func files(for title: MediaTitle) -> [Self] {
        if title.isPlaylist {
            return title.previewSources.map { Self(id: $0.url.path, url: $0.url) }.reduce(into: [Self]()) { list, item in
                if !list.contains(where: { $0.id == item.id }) { list.append(item) }
            }
        }
        return [.init(id: title.url.path, url: title.url)]
    }
}

struct MediaInfoReport: Sendable {
    let source: URL
    let text: String
}

struct MediaInfoClient: Sendable {
    let url: URL
    static var bundled: Self { .init(url: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/mediainfo")) }
    static var includedVersion: String {
        guard let file = Bundle.main.resourceURL?.appendingPathComponent("ThirdParty/MediaInfo.json"),
              let data = try? Data(contentsOf: file), let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return info["version"] as? String ?? ""
    }
    func report(_ source: URL, runner: ProcessRunner) throws -> MediaInfoReport {
        guard source.isFileURL, source.path.hasPrefix("/"), FileManager.default.isReadableFile(atPath: source.path),
              (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { throw KinoError("This media file is unavailable. Reconnect its source and try again.") }
        guard FileManager.default.isExecutableFile(atPath: url.path) else { throw KinoError("Kino's included MediaInfo is missing. Reinstall Kino.") }
        func signature() throws -> String {
            var value = stat()
            guard stat(source.path, &value) == 0 else { throw KinoError("The source file is no longer available.") }
            return "\(value.st_dev)|\(value.st_ino)|\(value.st_size)|\(value.st_mtimespec.tv_sec)|\(value.st_mtimespec.tv_nsec)"
        }
        let before = try signature()
        let version = try runner.run(url, ["--Version"], timeout: 10)
        guard version.status == 0, version.terminationSignal == nil, version.text.contains("MediaInfoLib - v") else { throw KinoError("The included MediaInfo engine could not start.") }
        // Empty language selects MediaInfo's built-in English labels. Preserve
        // its standard text report, including absent fields and native units.
        let result = try runner.run(url, ["--Output=TEXT", "--Language=", source.path])
        try runner.check()
        guard result.status == 0, result.terminationSignal == nil else {
            throw KinoError("MediaInfo could not read this file. " + String(String(decoding: result.err, as: UTF8.self).suffix(2500)))
        }
        guard result.out.count < 8_000_000, let text = String(data: result.out, encoding: .utf8),
              text.hasPrefix("General"), text.contains("Format"), text.contains(" : ") else { throw KinoError("MediaInfo did not return a readable media report.") }
        guard try signature() == before else { throw KinoError("The media file changed while MediaInfo was reading it. Try again when it is no longer being modified.") }
        return .init(source: source, text: text)
    }
}
