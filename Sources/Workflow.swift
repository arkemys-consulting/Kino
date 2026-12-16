import Foundation

enum MediaPlayer: String, CaseIterable, Identifiable {
    case iina, vlc

    var id: String { rawValue }
    var name: String { self == .iina ? "IINA" : "VLC" }
    var bundleIdentifier: String { self == .iina ? "com.colliderli.iina" : "org.videolan.vlc" }
}

struct TrackPreferences: Codable, Equatable {
    var enabled = false
    var audioLanguages = "fr, en"
    var subtitleLanguages = "fr"
    var keepUnknown = true

    static func language(_ code: String) -> String {
        let base = code.lowercased().replacingOccurrences(of: "_", with: "-").split(separator: "-").first.map(String.init) ?? ""
        return ["fra":"fr", "fre":"fr", "eng":"en", "deu":"de", "ger":"de", "ita":"it", "spa":"es", "jpn":"ja", "zho":"zh", "chi":"zh", "nld":"nl", "dut":"nl", "por":"pt", "rus":"ru", "kor":"ko" ][base] ?? base
    }
    static func codes(_ text: String) -> Set<String> {
        Set(text.components(separatedBy: CharacterSet(charactersIn: ",; \n\t")).map(language).filter { !$0.isEmpty })
    }
    func applying(to tracks: [MediaTrack]) -> (tracks: [MediaTrack], notice: String?) {
        guard enabled else { return (tracks, nil) }
        var result = tracks
        for index in result.indices where ["audio", "subtitles"].contains(result[index].type) {
            let track = result[index], code = Self.language(track.language)
            let wanted = Self.codes(track.type == "audio" ? audioLanguages : subtitleLanguages)
            result[index].included = wanted.contains(code) || (!wanted.isEmpty && keepUnknown && ["", "und"].contains(code))
        }
        // A language preference must never silently produce a film with no audio.
        if tracks.contains(where: { $0.type == "audio" }), !result.contains(where: { $0.type == "audio" && $0.included }) {
            for i in result.indices where result[i].type == "audio" { result[i].included = tracks[i].included }
            return (result, "No preferred audio language found; original audio selection kept.")
        }
        return (result, nil)
    }
}

struct SavedTrack: Codable {
    let id: Int
    let type: String
    let streamID: Int?
    let language: String
    let codec: String
    let included: Bool
    init(_ t: MediaTrack) { id=t.id; type=t.type; streamID=t.streamID; language=t.language; codec=t.codec; included=t.included }
    func matches(_ t: MediaTrack) -> Bool { id == t.id && type == t.type && streamID == t.streamID && language == t.language && codec == t.codec }
}
struct SavedTitle: Codable {
    let key: String
    let included: Bool
    let outputName: String
    let keepChapters: Bool
    let tracks: [SavedTrack]
    let externalSubtitles: [ExternalSubtitle]
    let chapterRenames: [String: ChapterRename]
    private enum CodingKeys: String, CodingKey { case key, included, outputName, keepChapters, tracks, externalSubtitles, chapterRenames }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        included = try c.decode(Bool.self, forKey: .included)
        outputName = try c.decode(String.self, forKey: .outputName)
        keepChapters = try c.decode(Bool.self, forKey: .keepChapters)
        tracks = try c.decode([SavedTrack].self, forKey: .tracks)
        externalSubtitles = try c.decodeIfPresent([ExternalSubtitle].self, forKey: .externalSubtitles) ?? []
        chapterRenames = try c.decodeIfPresent([String: ChapterRename].self, forKey: .chapterRenames) ?? [:]
    }
    init(_ t: MediaTitle, previous: SavedTitle? = nil) {
        key=t.sessionKey; included=t.included; outputName=t.outputName; keepChapters=t.keepChapters
        tracks=t.inspected ? t.tracks.map(SavedTrack.init) : previous?.tracks ?? []
        externalSubtitles=t.externalSubtitles; chapterRenames=t.chapterRenames
    }
}
struct SavedSource: Codable {
    let url: URL
    let titles: [SavedTitle]
}
struct SavedSession: Codable {
    var schemaVersion = 1
    var sources: [SavedSource]
    var activeSource: String?
    var focusedKey: String?
    var destination: URL?
    var jobs: [ExportJob]
}
struct SessionStore {
    let url: URL
    func read() throws -> SavedSession {
        let value = try JSONDecoder().decode(SavedSession.self, from: Data(contentsOf: url))
        guard value.schemaVersion == 1 else { throw KinoError("This saved session uses an unsupported format.") }
        return value
    }
    func write(_ document: SavedSession) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(document).write(to: url, options: .atomic)
    }
    static var defaultURL: URL {
        let folder = Bundle.main.bundleIdentifier.map { $0 == "fr.arkemys.kino" ? "Kino" : $0 } ?? "Kino"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(folder + "/Session.json")
    }
}

enum JobPhase: String, Codable {
    case waiting, running, created, warning, failed, cancelled
    var label: String {
        switch self { case .waiting: return "Waiting"; case .running: return "Creating…"; case .created: return "Created"; case .warning: return "Created · Check Warnings"; case .failed: return "Failed"; case .cancelled: return "Cancelled" }
    }
    var completed: Bool { self == .created || self == .warning }
    var clearable: Bool { completed || self == .cancelled || self == .failed }
}
struct ExportJob: Identifiable, Codable {
    var id = UUID()
    let title: String
    let output: URL
    var progress = 0.0
    var phase: JobPhase = .waiting
    var details = ""
    var startedAt: Date?
    var updatedAt: Date?
    var estimatedFinish: Date?
    var completed: Bool { phase.completed }
    var warning: Bool { phase == .warning }
    var state: String { phase.label }
    mutating func recordProgress(_ fraction: Double, at now: Date = Date()) {
        guard phase == .running, fraction.isFinite else { return }
        progress = min(0.99, max(progress, fraction))
        updatedAt = now
        if let start = startedAt, progress >= 0.02, now.timeIntervalSince(start) >= 2 {
            estimatedFinish = now.addingTimeInterval(now.timeIntervalSince(start) * (1 - progress) / progress)
        }
    }
    func remaining(at now: Date) -> String? {
        guard phase == .running else { return nil }
        guard let finish = estimatedFinish else { return "Estimating time remaining…" }
        if progress >= 0.99 || finish <= now { return "Finishing…" }
        return "About \(Self.time(finish.timeIntervalSince(now))) remaining"
    }
    static func time(_ interval: Double) -> String {
        let seconds = max(1, Int(interval.rounded(.up)))
        if seconds < 60 { return "\(seconds) sec" }
        if seconds < 3600 { return "\(Int(ceil(Double(seconds) / 60))) min" }
        return "\(seconds / 3600) hr \((seconds % 3600) / 60) min"
    }
    mutating func restoreAfterLaunch() {
        if phase == .waiting || phase == .running {
            phase = .cancelled; estimatedFinish = nil
            details = "Stopped when Kino closed. Review the source and create a new batch to retry."
        }
    }
}
struct BatchSummary {
    let jobs: [ExportJob]
    var body: String {
        let created = jobs.filter(\.completed).count, failed = jobs.filter { $0.phase == .failed }.count, cancelled = jobs.filter { $0.phase == .cancelled }.count
        return (["\(created) MKV\(created == 1 ? "" : "s") created", failed > 0 ? "\(failed) failed" : nil, cancelled > 0 ? "\(cancelled) cancelled" : nil].compactMap { $0 }).joined(separator: " · ")
    }
}

struct PreviewFrame: Identifiable {
    let id: Int
    let seconds: Double
    let data: Data
    var timeLabel: String { String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60) }
}
struct ThumbnailGenerator {
    static func discover(chosen: String?) -> URL? {
        for path in [chosen, "/opt/homebrew/bin/ffmpeg"].compactMap({ $0 }) where FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        return nil
    }
    static func frames(source: URL, duration: Double, executable: URL, runner: ProcessRunner) throws -> [PreviewFrame] {
        guard duration.isFinite, duration > 0, source.isFileURL else { throw KinoError("Preview duration is unavailable.") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Kino-previews-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var frames: [PreviewFrame] = []
        for (index, fraction) in [0.15, 0.5, 0.85].enumerated() {
            try runner.check()
            let seconds = duration * fraction, output = folder.appendingPathComponent("\(index).jpg")
            // Seek before the target, then decode forward. Some M2TS files have no
            // later keyframe for a direct seek (notably short extras and intros).
            let coarse = max(0, seconds - 10)
            func time(_ value: Double) -> String { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value) }
            var args = ["-nostdin", "-hide_banner", "-loglevel", "error"]
            if coarse > 0 { args += ["-ss", time(coarse)] }
            args += ["-i", source.path, "-ss", time(seconds - coarse), "-map", "0:v:0", "-frames:v", "1", "-vf", "scale=480:-2,format=yuvj420p", "-an", "-sn", "-threads", "1", "-f", "image2", "-update", "1", output.path]
            let result = try runner.run(executable, args, timeout: 15)
            if result.status == 0, let data = try? Data(contentsOf: output), !data.isEmpty { frames.append(PreviewFrame(id: index, seconds: seconds, data: data)) }
        }
        guard !frames.isEmpty else { throw KinoError("No preview image could be read from this source.") }
        return frames
    }
}
