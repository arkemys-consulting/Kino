import Foundation
import Darwin
import CryptoKit

struct KinoError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

struct MediaTrack: Identifiable, Hashable {
    let id: Int
    let type: String
    let codec: String
    let language: String
    let name: String
    let channels: Int?
    let dimensions: String?
    let isForced: Bool
    let isDefault: Bool
    var streamID: Int? = nil
    var included = true
    var languageName: String {
        if language == "und" || language.isEmpty { return "Unknown language" }
        return Locale(identifier: "en").localizedString(forLanguageCode: language) ?? language.uppercased()
    }
    var detail: String {
        [codec, channels.map { $0 == 1 ? "Mono" : $0 == 2 ? "Stereo" : "\($0) channels" }, dimensions, name.isEmpty ? nil : name,
         isForced ? "Forced" : nil, isDefault ? "Default" : nil].compactMap { $0 }.joined(separator: " · ")
    }
}

struct SourcePreview: Identifiable, Sendable {
    let id: Int
    let url: URL
    let duration: Double
}

struct MediaTitle: Identifiable {
    var id: String
    let url: URL
    var duration: Double
    var bytes: Int64
    var clips: [String]
    var aliases: [String] = []
    var isPlaylist: Bool
    var tracks: [MediaTrack] = []
    var inspected = false
    var issue: String?
    var included = false
    var outputName: String
    var externalSubtitles: [ExternalSubtitle] = []
    var chapterEntries: [ChapterEntry] = []
    var chapterRenames: [String: ChapterRename] = [:]
    var keepChapters = true
    var chapters = 0
    var likelyMain = false
    var playlistPlan: PlaylistTrackPlan? = nil
    var sourceID = ""
    var sessionKey = ""
    var preferenceNotice: String? = nil
    var previewSources: [SourcePreview] = []
    var preferredPreview: SourcePreview? {
        previewSources.max { a, b in a.duration == b.duration ? a.id > b.id : a.duration < b.duration }
    }
    var isMatroska: Bool { url.pathExtension.lowercased() == "mkv" }
    var durationLabel: String {
        guard duration > 0 else { return "Duration unavailable" }
        let s = Int(duration.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    var sizeLabel: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    var audioCount: Int { tracks.filter { $0.type == "audio" }.count }
    var subtitleCount: Int { tracks.filter { $0.type == "subtitles" }.count + externalSubtitles.count }
}

struct Identification {
    let tracks: [MediaTrack]
    let duration: Double
    let bytes: Int64
    let clips: [String]
    let chapters: Int
    var playlistPlan: PlaylistTrackPlan? = nil

    static func decode(_ data: Data, requireVideo: Bool = true) throws -> Identification {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let container = root["container"] as? [String: Any],
              container["recognized"] as? Bool != false,
              container["supported"] as? Bool != false,
              let rawTracks = root["tracks"] as? [[String: Any]] else {
            throw KinoError("MKVToolNix did not return a supported identification document. Update MKVToolNix or choose another source.")
        }
        if let errors = root["errors"] as? [String], !errors.isEmpty { throw KinoError(errors.joined(separator: "\n")) }
        let p = container["properties"] as? [String: Any] ?? [:]
        let tracks = rawTracks.compactMap { t -> MediaTrack? in
            guard let id = t["id"] as? Int, let type = t["type"] as? String else { return nil }
            let tp = t["properties"] as? [String: Any] ?? [:]
            return MediaTrack(id: id, type: type, codec: t["codec"] as? String ?? "Unknown codec",
                              language: tp["language_ietf"] as? String ?? tp["language"] as? String ?? "und",
                              name: tp["track_name"] as? String ?? "", channels: tp["audio_channels"] as? Int,
                              dimensions: tp["pixel_dimensions"] as? String,
                              isForced: tp["forced_track"] as? Bool ?? false,
                              isDefault: tp["default_track"] as? Bool ?? false,
                              streamID: tp["stream_id"] as? Int ?? tp["number"] as? Int)
        }
        guard !requireVideo || tracks.contains(where: { $0.type == "video" }) else {
            throw KinoError("No readable video track was found. The source may be encrypted, incomplete or unsupported.")
        }
        let duration = (p["playlist_duration"] as? NSNumber ?? p["duration"] as? NSNumber)?.doubleValue ?? 0
        return Identification(tracks: tracks, duration: duration / 1_000_000_000,
                              bytes: (p["playlist_size"] as? NSNumber)?.int64Value ?? 0,
                              clips: (p["playlist_file"] as? [String] ?? []).map { URL(fileURLWithPath: $0).lastPathComponent },
                              chapters: p["playlist_chapters"] as? Int ?? (root["chapters"] as? [[String: Any]] ?? []).reduce(0) { $0 + ($1["num_entries"] as? Int ?? 0) })
    }
}

struct ProcessOutput {
    let status: Int32
    let terminationSignal: Int32?
    let out: Data
    let err: Data
    var text: String { String(decoding: out + err, as: UTF8.self) }
}

/// Every invocation uses an argument array, never a shell. GUI and engine share no libraries.
final class ProcessRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [UUID: Process] = [:]
    private var cancelled = false

    func cancel() {
        lock.lock(); cancelled = true; let active = Array(processes.values); lock.unlock()
        for p in active where p.isRunning { p.terminate() }
    }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func check() throws { if isCancelled { throw CancellationError() } }

    func run(_ executable: URL, _ args: [String], timeout: Double? = nil, environment: [String: String] = [:], terminateDescendants: Bool = false,
             onLine: (@Sendable (String) -> Void)? = nil) throws -> ProcessOutput {
        try check()
        let p = Process(), stdout = Pipe(), stderr = Pipe(), id = UUID()
        p.executableURL = executable; p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        env.merge(environment) { _, new in new }
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = stdout; p.standardError = stderr
        lock.lock()
        if cancelled { lock.unlock(); throw CancellationError() }
        do { try p.run(); processes[id] = p; lock.unlock() }
        catch { lock.unlock(); throw KinoError("Could not launch \(executable.lastPathComponent): \(error.localizedDescription)") }
        let group = DispatchGroup(), outputLock = NSLock()
        var out = Data(), err = Data()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            var pending = ""
            while let chunk = try? stdout.fileHandleForReading.read(upToCount: 32768), !chunk.isEmpty {
                outputLock.lock(); if out.count < 8_000_000 { out.append(chunk) }; outputLock.unlock()
                if let onLine = onLine {
                    pending += String(decoding: chunk, as: UTF8.self)
                    let lines = pending.components(separatedBy: .newlines)
                    pending = lines.last ?? ""
                    for line in lines.dropLast() where !line.isEmpty { onLine(line) }
                }
            }
            if !pending.isEmpty { onLine?(pending) }
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            while let chunk = try? stderr.fileHandleForReading.read(upToCount: 32768), !chunk.isEmpty {
                outputLock.lock(); if err.count < 2_000_000 { err.append(chunk) }; outputLock.unlock()
            }
            group.leave()
        }
        let deadline = timeout.map { DispatchTime.now() + $0 }
        var stoppedAt: Date?
        var descendants = [pid_t: OwnedProcess]()
        while p.isRunning || (terminateDescendants && descendants.values.contains(where: \.running)) {
            if terminateDescendants && p.isRunning {
                for child in OwnedProcess.descendants(of: p.processIdentifier) { descendants[child.pid] = child }
            }
            if stoppedAt == nil && (isCancelled || !p.isRunning || (deadline != nil && DispatchTime.now() > deadline!)) {
                for child in descendants.values { child.signal(SIGTERM) }
                if p.isRunning { p.terminate() }; stoppedAt = Date()
            }
            if let stoppedAt = stoppedAt, Date().timeIntervalSince(stoppedAt) > 3 {
                for child in descendants.values { child.signal(SIGKILL) }
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        p.waitUntilExit(); group.wait()
        lock.lock(); processes[id] = nil; lock.unlock()
        try check()
        return ProcessOutput(status: p.terminationStatus, terminationSignal: p.terminationReason == .uncaughtSignal ? p.terminationStatus : nil, out: out, err: err)
    }
}

/// Only descendants observed while our subprocess was alive may be stopped.
/// Start times prevent a reused PID from targeting another application's process.
private struct OwnedProcess {
    let pid: pid_t
    let seconds: UInt64
    let microseconds: UInt64
    init?(_ pid: pid_t) {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) == MemoryLayout.size(ofValue: info) else { return nil }
        self.pid = pid; seconds = info.pbi_start_tvsec; microseconds = info.pbi_start_tvusec
    }
    var running: Bool {
        var info = proc_bsdinfo()
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) == MemoryLayout.size(ofValue: info) &&
            info.pbi_start_tvsec == seconds && info.pbi_start_tvusec == microseconds && info.pbi_status != 5
    }
    func signal(_ value: Int32) { if running { _ = Darwin.kill(pid, value) } }
    static func descendants(of root: pid_t) -> [OwnedProcess] {
        var queue = [root], seen: Set<pid_t> = [root], result = [OwnedProcess]()
        while !queue.isEmpty && result.count < 512 {
            let parent = queue.removeFirst()
            var pids = [pid_t](repeating: 0, count: 512)
            let count = proc_listchildpids(parent, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
            for pid in pids.prefix(max(0, min(Int(count), pids.count))) where pid > 0 && seen.insert(pid).inserted {
                if let child = OwnedProcess(pid) { result.append(child); queue.append(pid) }
            }
        }
        return result
    }
}

struct Engine: Sendable {
    let url: URL
    let version: String
    static let fm = FileManager.default

    static func candidates(chosen: String?) -> [URL] {
        var paths = [String]()
        if let chosen = chosen, !chosen.isEmpty { paths += expanded(URL(fileURLWithPath: chosen)) }
        paths += ["/opt/homebrew/bin/mkvmerge", "/opt/local/bin/mkvmerge",
                  "/Applications/MKVToolNix.app/Contents/MacOS/mkvmerge"]
        let userApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        for dir in ["/Applications", userApps] {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.lowercased().contains("mkvtoolnix") {
                paths += expanded(URL(fileURLWithPath: dir).appendingPathComponent(name))
            }
        }
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted && fm.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }
    static func expanded(_ url: URL) -> [String] {
        if url.pathExtension.lowercased() == "app" {
            return ["Contents/MacOS/mkvmerge", "Contents/Resources/mkvmerge", "Contents/Resources/bin/mkvmerge"].map { url.appendingPathComponent($0).path }
        }
        return [url.path]
    }
    static func discover(chosen: String?) throws -> Engine {
        var failure = "Install MKVToolNix, then choose its app or mkvmerge executable."
        for url in candidates(chosen: chosen) {
            do {
                let result = try ProcessRunner().run(url, ["--version"], timeout: 12)
                let version = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if result.status == 0 && version.lowercased().contains("mkvmerge") {
                    return Engine(url: url, version: version)
                }
                failure = String(result.text.prefix(1800))
            } catch { failure = error.localizedDescription }
        }
        throw KinoError(failure)
    }
    func identify(_ url: URL, runner: ProcessRunner) throws -> Identification {
        let primary = try identifyRaw(url, runner: runner)
        guard url.pathExtension.lowercased() == "mpls" else { return primary }
        let data = try Data(contentsOf: url)
        let playlist = try PlaylistInfo.parse(data)
        guard playlist.items.count > 1 else { return primary }
        let stream = try PlaylistTrackWorkspace.streamFolder(for: url)
        var tracks = primary.tracks
        var bindings = primary.tracks.map { PlaylistTrackBinding(logicalID: $0.id, firstItem: 0, engineID: $0.id, track: $0) }
        var nextID = (tracks.map(\.id).max() ?? -1) + 1
        var discoveries: [(Int, MediaTrack)] = []
        for (index, item) in playlist.items.enumerated() {
            try runner.check()
            let clip = try identifyRaw(stream.appendingPathComponent(item.clip), runner: runner, requireVideo: false)
            for track in clip.tracks where ["audio", "subtitles"].contains(track.type) {
                guard track.streamID != nil else { throw KinoError("MKVToolNix did not return transport-stream IDs. Open the M2TS files separately to inspect their tracks.") }
                if !bindings.contains(where: { $0.matches(track) }) {
                    bindings.append(PlaylistTrackBinding(logicalID: nextID, firstItem: index, engineID: track.id, track: track))
                    discoveries.append((nextID, track)); nextID += 1
                }
            }
        }
        guard !discoveries.isEmpty else { return primary }
        let workspace = try PlaylistTrackWorkspace(source: url, data: data)
        defer { workspace.cleanup() }
        for first in Set(bindings.filter { $0.logicalID >= (primary.tracks.map(\.id).max() ?? -1) + 1 }.map(\.firstItem)).sorted() {
            let suffix = try identifyRaw(workspace.suffix(startingAt: first), runner: runner, requireVideo: false)
            for discovery in discoveries {
                guard let binding = bindings.first(where: { $0.logicalID == discovery.0 }), binding.firstItem == first else { continue }
                guard var exact = suffix.tracks.first(where: { binding.matches($0) }) else {
                    throw KinoError("A later Blu-ray track could not be verified. Open its M2TS file directly.")
                }
                exact = MediaTrack(id: binding.logicalID, type: exact.type, codec: exact.codec, language: exact.language, name: exact.name,
                                   channels: exact.channels, dimensions: exact.dimensions, isForced: exact.isForced, isDefault: exact.isDefault, streamID: exact.streamID)
                tracks.append(exact)
            }
        }
        var result = Identification(tracks: tracks, duration: primary.duration, bytes: primary.bytes, clips: primary.clips, chapters: primary.chapters)
        result.playlistPlan = PlaylistTrackPlan(sourceData: data, bindings: bindings)
        return result
    }
    func identifyRaw(_ url: URL, runner: ProcessRunner, requireVideo: Bool = true) throws -> Identification {
        let result = try runner.run(self.url, ["-J", url.path], timeout: 90)
        guard result.status <= 1 else { throw KinoError(String(result.text.prefix(4000))) }
        return try Identification.decode(result.out, requireVideo: requireVideo)
    }
    func remux(_ title: MediaTitle, output: URL, runner: ProcessRunner, onLine: (@Sendable (String) -> Void)? = nil) throws -> ProcessOutput {
        try validateExternalSubtitles(title, runner: runner)
        let editing = try EditingWorkspace(); defer { editing.cleanup() }
        let chapterFile = try prepareChapterFile(title, workspace: editing, runner: runner)
        guard let plan = title.playlistPlan else {
            let result = try runner.run(url, arguments(for: title, output: output, chapterFile: chapterFile), onLine: onLine)
            if result.status <= 1 { try verifyChapterNames(title, output: output, runner: runner) }
            return result
        }
        guard try Data(contentsOf: title.url) == plan.sourceData else { throw KinoError("The playlist changed after inspection. Reopen the source before creating the MKV.") }
        let workspace = try PlaylistTrackWorkspace(source: title.url, data: plan.sourceData)
        defer { workspace.cleanup() }
        var args = ["--gui-mode", "--output", output.path, "--title", title.outputName.hasPrefix("@") ? "@" + title.outputName : title.outputName]
        if let chapterFile = chapterFile { args += ["--chapters", chapterFile.path] }
        let selected = plan.bindings.filter { binding in title.tracks.contains { $0.id == binding.logicalID && $0.included } }
        for first in Set([0] + selected.map(\.firstItem)).sorted() {
            try runner.check()
            let input = first == 0 ? title.url : try workspace.suffix(startingAt: first)
            let exact = try identifyRaw(input, runner: runner, requireVideo: first == 0)
            let desired = selected.filter { $0.firstItem == first }
            var selectedIDs: [String: [Int]] = [:]
            for binding in desired {
                let matches = exact.tracks.filter { binding.matches($0) }
                let preferred = matches.first { $0.id == binding.engineID }
                guard let track = preferred ?? (matches.count == 1 ? matches.first : nil) else {
                    throw KinoError("The engine’s track IDs changed. Reopen the source to refresh the track selection.")
                }
                selectedIDs[track.type, default: []].append(track.id)
            }
            for (type, option, none) in [("video", "--video-tracks", "--no-video"), ("audio", "--audio-tracks", "--no-audio"), ("subtitles", "--subtitle-tracks", "--no-subtitles")] {
                let ids = selectedIDs[type, default: []]
                if ids.isEmpty { args += [none] }
                else if Set(ids) != Set(exact.tracks.filter { $0.type == type }.map(\.id)) {
                    args += [option, ids.map(String.init).joined(separator: ",")]
                }
            }
            if first > 0 {
                let milliseconds = workspace.playlist.items.prefix(first).reduce(0.0) { $0 + $1.duration } * 1000
                // mkvmerge requires an integer millisecond delay (Blu-ray clocks use 45 kHz).
                let shift = String(Int64(milliseconds.rounded()))
                // Apply the same delay to all selected helper streams, including clips
                // in the suffix where an individual PID is absent.
                args += ["--sync", "-1:\(shift)"]
                args += ["--no-chapters", "--no-global-tags", "--no-track-tags"]
            } else if !title.keepChapters || chapterFile != nil { args += ["--no-chapters"] }
            args.append(input.path)
        }
        args += externalSubtitleArguments(title)
        let result = try runner.run(url, args, onLine: onLine)
        if result.status <= 1 { try verifyChapterNames(title, output: output, runner: runner) }
        return result
    }
    func arguments(for title: MediaTitle, output: URL, chapterFile: URL? = nil) -> [String] {
        let titleName = title.outputName.hasPrefix("@") ? "@" + title.outputName : title.outputName
        var args = ["--gui-mode", "--output", output.path]
        // A filename edit must not replace an existing MKV's internal movie title.
        if !title.isMatroska { args += ["--title", titleName] }
        if let chapterFile = chapterFile { args += ["--chapters", chapterFile.path] }
        for (type, option, none) in [("audio", "--audio-tracks", "--no-audio"), ("subtitles", "--subtitle-tracks", "--no-subtitles")] {
            let ids = title.tracks.filter { $0.type == type && $0.included }.map { String($0.id) }
            args += ids.isEmpty ? [none] : [option, ids.joined(separator: ",")]
        }
        if !title.keepChapters || chapterFile != nil { args += ["--no-chapters"] }
        args += [title.url.path]
        return args + externalSubtitleArguments(title)
    }
}

struct PlaylistInfo {
    struct Item {
        let clip: String
        let input: UInt64
        let output: UInt64
        let encoded: Data
        var duration: Double { Double(output - input) / 45000 }
    }
    let duration: Double
    let clips: [String]
    let signature: String
    let items: [Item]
    let prefix: Data
    static func parse(_ data: Data) throws -> PlaylistInfo {
        let b = [UInt8](data)
        func number(_ at: Int, _ length: Int) throws -> UInt64 {
            guard at >= 0, length > 0, at + length <= b.count else { throw KinoError("Incomplete Blu-ray playlist.") }
            return b[at ..< at + length].reduce(0) { ($0 << 8) | UInt64($1) }
        }
        guard b.count >= 20, String(decoding: b[0..<4], as: UTF8.self) == "MPLS" else { throw KinoError("Invalid Blu-ray playlist.") }
        let start = Int(try number(8, 4))
        guard start >= 20 && start + 10 <= b.count else { throw KinoError("Invalid Blu-ray playlist section.") }
        let count = Int(try number(start + 6, 2))
        guard count > 0, count < 10000 else { throw KinoError("Empty Blu-ray playlist.") }
        var cursor = start + 10, seconds = 0.0, clips = [String](), items = [Item]()
        for _ in 0..<count {
            let length = Int(try number(cursor, 2)), item = cursor + 2
            guard length >= 20, item + length <= b.count else { throw KinoError("Incomplete Blu-ray playlist item.") }
            let clip = String(decoding: b[item ..< item + 5], as: UTF8.self)
            guard clip.utf8.allSatisfy({ (48...57).contains($0) }) else { throw KinoError("Invalid Blu-ray clip name.") }
            let input = try number(item + 12, 4), output = try number(item + 16, 4)
            guard output >= input else { throw KinoError("Invalid Blu-ray playlist timestamps.") }
            clips.append(clip + ".m2ts")
            items.append(Item(clip: clip + ".m2ts", input: input, output: output, encoded: data.subdata(in: cursor..<item+length)))
            seconds += Double(output - input) / 45000
            cursor = item + length
        }
        // Only byte-identical playlists collapse: editions with different chapter marks remain distinct.
        return PlaylistInfo(duration: seconds, clips: clips, signature: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), items: items, prefix: data.prefix(start))
    }
}

struct PlaylistTrackBinding {
    let logicalID: Int
    let firstItem: Int
    let engineID: Int
    let track: MediaTrack
    func matches(_ other: MediaTrack) -> Bool {
        track.type == other.type && track.codec == other.codec && track.streamID == other.streamID
    }
}
struct PlaylistTrackPlan {
    let sourceData: Data
    let bindings: [PlaylistTrackBinding]
}

/// Small helper playlists reference original media read-only. Their play items retain the
/// original in/out points; the main original playlist remains the video/chapter source.
final class PlaylistTrackWorkspace {
    let root: URL
    let playlist: PlaylistInfo
    init(source: URL, data: Data) throws {
        playlist = try PlaylistInfo.parse(data)
        let temporary = ProcessInfo.processInfo.environment["TMPDIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        root = temporary.appendingPathComponent("kino-playlist-\(UUID().uuidString)")
        let fm = FileManager.default
        do {
            let bdmv = root.appendingPathComponent("BDMV")
            try fm.createDirectory(at: bdmv.appendingPathComponent("PLAYLIST"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: bdmv.appendingPathComponent("STREAM"), withDestinationURL: Self.streamFolder(for: source))
            let original = source.deletingLastPathComponent().deletingLastPathComponent()
            let folders = try fm.contentsOfDirectory(at: original, includingPropertiesForKeys: nil)
            if let clpi = folders.first(where: { $0.lastPathComponent.uppercased() == "CLIPINF" }) {
                try fm.createSymbolicLink(at: bdmv.appendingPathComponent("CLIPINF"), withDestinationURL: clpi)
            }
            try Data("INDX0200".utf8).write(to: bdmv.appendingPathComponent("index.bdmv"))
        } catch { try? fm.removeItem(at: root); throw error }
    }
    static func streamFolder(for source: URL) throws -> URL {
        let root = source.deletingLastPathComponent().deletingLastPathComponent()
        guard let folder = (try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)).first(where: { $0.lastPathComponent.uppercased() == "STREAM" }) else {
            throw KinoError("The playlist’s STREAM folder could not be located.")
        }
        return folder
    }
    func suffix(startingAt index: Int) throws -> URL {
        guard playlist.items.indices.contains(index) else { throw KinoError("Invalid Blu-ray play item.") }
        func word(_ n: Int, _ width: Int) -> Data { Data((0..<width).reversed().map { UInt8((n >> ($0 * 8)) & 255) }) }
        var body = Data([0, 0]); body += word(playlist.items.count - index, 2); body += Data([0, 0])
        for item in playlist.items.dropFirst(index) { body += item.encoded }
        var prefix = playlist.prefix
        prefix.replaceSubrange(12..<16, with: word(prefix.count + body.count + 4, 4))
        prefix.replaceSubrange(16..<20, with: Data(repeating: 0, count: 4))
        let file = root.appendingPathComponent("BDMV/PLAYLIST/\(String(format: "%05d", index)).mpls")
        try (prefix + word(body.count, 4) + body + Data([0, 0, 0, 2, 0, 0])).write(to: file)
        return file
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
    deinit { cleanup() }
}

struct DiscCatalog {
    let name: String
    let root: URL
    let titles: [MediaTitle]
    let notes: [String]
    static func bytes(_ url: URL) -> Int64 { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0 }

    static func read(_ source: URL, runner: ProcessRunner) throws -> DiscCatalog {
        try runner.check()
        let fm = FileManager.default
        let root: URL
        let ext = source.pathExtension.lowercased()
        if ["mkv", "m2ts", "mts", "mpls"].contains(ext) {
            let stem = source.deletingPathExtension().lastPathComponent
            var t = MediaTitle(id: source.path, url: source, duration: ext == "mkv" ? 0 : TransportDuration.read(source), bytes: bytes(source), clips: [source.lastPathComponent], isPlaylist: ext == "mpls", outputName: ext == "mkv" ? stem + " - edited" : stem)
            if ext == "mpls" {
                if let info = try? PlaylistInfo.parse(Data(contentsOf: source)), let stream = try? PlaylistTrackWorkspace.streamFolder(for: source) {
                    t.clips = info.clips; t.duration = info.duration
                    let files = (try? fm.contentsOfDirectory(at: stream, includingPropertiesForKeys: nil)) ?? []
                    t.previewSources = info.items.enumerated().map { i, item in
                        SourcePreview(id: i, url: files.first { $0.lastPathComponent.lowercased() == item.clip.lowercased() } ?? stream.appendingPathComponent(item.clip), duration: item.duration)
                    }
                }
            } else { t.previewSources = [SourcePreview(id: 0, url: source, duration: t.duration)] }
            return DiscCatalog(name: source.deletingPathExtension().lastPathComponent, root: source.deletingLastPathComponent(), titles: [t], notes: [])
        }
        if source.lastPathComponent.uppercased() == "BDMV" { root = source }
        else if let item = (try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil))?.first(where: { $0.lastPathComponent.uppercased() == "BDMV" }) { root = item }
        else { throw KinoError("No BDMV folder found. Drop an ISO, a BDMV folder, or the folder containing it.") }
        let children = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        guard let stream = children.first(where: { $0.lastPathComponent.uppercased() == "STREAM" }) else { throw KinoError("This BDMV folder has no STREAM folder.") }
        let streams = ((try? fm.contentsOfDirectory(at: stream, includingPropertiesForKeys: [.fileSizeKey])) ?? []).filter { ["m2ts", "mts"].contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let lookup = Dictionary(uniqueKeysWithValues: streams.map { ($0.lastPathComponent.lowercased(), $0) })
        var titles = [MediaTitle](), signatures = [String: Int](), notes = [String]()
        if let playlists = children.first(where: { $0.lastPathComponent.uppercased() == "PLAYLIST" }) {
            for url in ((try? fm.contentsOfDirectory(at: playlists, includingPropertiesForKeys: nil)) ?? []).filter({ $0.pathExtension.lowercased() == "mpls" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                try runner.check()
                do {
                    let info = try PlaylistInfo.parse(Data(contentsOf: url))
                    guard info.clips.allSatisfy({ lookup[$0.lowercased()] != nil }) else { throw KinoError("Missing M2TS file.") }
                    if let index = signatures[info.signature] { titles[index].aliases.append(url.lastPathComponent); continue }
                    signatures[info.signature] = titles.count
                    let size = Set(info.clips).reduce(Int64(0)) { $0 + bytes(lookup[$1.lowercased()]!) }
                    var title = MediaTitle(id: url.path, url: url, duration: info.duration, bytes: size, clips: info.clips, isPlaylist: true, outputName: url.deletingPathExtension().lastPathComponent)
                    title.previewSources = info.items.enumerated().map { i, item in SourcePreview(id: i, url: lookup[item.clip.lowercased()]!, duration: item.duration) }
                    titles.append(title)
                } catch { notes.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
        }
        for url in streams {
            try runner.check()
            var title = MediaTitle(id: url.path, url: url, duration: TransportDuration.read(url), bytes: bytes(url), clips: [url.lastPathComponent], isPlaylist: false, outputName: url.deletingPathExtension().lastPathComponent)
            title.previewSources = [SourcePreview(id: 0, url: url, duration: title.duration)]
            titles.append(title)
        }
        guard !titles.isEmpty else { throw KinoError("No M2TS files were found in this source.") }
        titles.sort { if $0.duration == $1.duration { return $0.bytes > $1.bytes }; return $0.duration > $1.duration }
        return DiscCatalog(name: root.deletingLastPathComponent().lastPathComponent, root: root, titles: titles, notes: notes)
    }
}

/// Estimate transport-stream length from PCR timestamps, without decoding or another dependency.
enum TransportDuration {
    static func read(_ url: URL) -> Double {
        guard let h = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd(), size > 384 else { return 0 }
        let sample = UInt64(2 * 1024 * 1024)
        try? h.seek(toOffset: 0)
        let first = (try? h.read(upToCount: Int(min(sample, size)))) ?? Data()
        let tailOffset = size > sample ? (size - sample) / 192 * 192 : 0
        try? h.seek(toOffset: tailOffset)
        let last = (try? h.read(upToCount: Int(size - tailOffset))) ?? Data()
        let start = pcr(first), end = pcr(last)
        for (pid, values) in start {
            if let a = values.first, let z = end[pid]?.last {
                let ticks = (z - a + (Int64(1) << 33)) % (Int64(1) << 33)
                if ticks > 0 { return Double(ticks) / 90000 }
            }
        }
        return 0
    }
    static func pcr(_ data: Data) -> [Int: [Int64]] {
        let b = [UInt8](data)
        guard b.count >= 384 else { return [:] }
        var stride = 192, offset = 4
        if !(b[4] == 0x47 && b[196] == 0x47) {
            guard let found = (0..<min(192, b.count - 188)).first(where: { b[$0] == 0x47 && b[$0 + 188] == 0x47 }) else { return [:] }
            stride = 188; offset = found
        }
        var result = [Int: [Int64]]()
        while offset + 188 <= b.count {
            let p = offset
            if b[p] == 0x47 && (b[p+3] & 0x20) != 0 && b[p+4] >= 7 && (b[p+5] & 0x10) != 0 {
                let pid = Int(b[p+1] & 0x1f) << 8 | Int(b[p+2])
                let value = Int64(b[p+6]) << 25 | Int64(b[p+7]) << 17 | Int64(b[p+8]) << 9 | Int64(b[p+9]) << 1 | Int64(b[p+10] >> 7)
                if result[pid] == nil { result[pid] = [value] } else if result[pid]!.count == 1 { result[pid]!.append(value) } else { result[pid]![1] = value }
            }
            offset += stride
        }
        return result
    }
}

struct MountedImage { let device: String; let volume: URL }
enum DiskImages {
    static func attach(_ iso: URL, runner: ProcessRunner) throws -> MountedImage {
        try runner.check()
        // Complete the mount handshake even if cancelled, so its device can be cleaned up.
        let result = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/hdiutil"), ["attach", "-readonly", "-nobrowse", "-noautoopen", "-plist", iso.path], timeout: 120)
        guard result.status == 0,
              let plist = try PropertyListSerialization.propertyList(from: result.out, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else {
            throw KinoError("macOS could not mount this ISO. \(String(result.text.prefix(2000)))")
        }
        let volumes = entities.compactMap { e -> (String, URL)? in
            guard let mount = e["mount-point"] as? String, let device = e["dev-entry"] as? String else { return nil }
            return (device, URL(fileURLWithPath: mount))
        }
        if let match = volumes.first(where: { pair in
            ((try? FileManager.default.contentsOfDirectory(atPath: pair.1.path)) ?? []).contains { $0.uppercased() == "BDMV" }
        }) {
            let mounted = MountedImage(device: match.0, volume: match.1)
            if runner.isCancelled { try? detach(mounted); throw CancellationError() }
            return mounted
        }
        for (device, _) in volumes { try? detach(MountedImage(device: device, volume: iso)) }
        throw KinoError("This ISO has no readable Blu-ray BDMV folder.")
    }
    static func detach(_ mount: MountedImage) throws {
        let result = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/hdiutil"), ["detach", mount.device], timeout: 20)
        guard result.status == 0 else { throw KinoError("Could not eject \(mount.volume.lastPathComponent). Eject it from Finder when it is no longer in use.") }
    }
}

enum OutputFiles {
    struct PublicationOperations {
        var renameExclusive: (URL, URL) -> Int32 = { source, destination in
            let result = source.withUnsafeFileSystemRepresentation { src in
                destination.withUnsafeFileSystemRepresentation { dst in renamex_np(src!, dst!, UInt32(RENAME_EXCL)) }
            }
            return result == 0 ? 0 : errno
        }
        var hardLink: (URL, URL) -> Int32 = { source, destination in
            let result = source.withUnsafeFileSystemRepresentation { src in
                destination.withUnsafeFileSystemRepresentation { dst in Darwin.link(src!, dst!) }
            }
            return result == 0 ? 0 : errno
        }
        var write: (Int32, UnsafeRawPointer, Int) -> Int = { Darwin.write($0, $1, $2) }
    }
    static func safeName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.contains("\0"), name.utf8.count <= 220 else {
            throw KinoError("Use a file name of 1–220 bytes without slashes or colons.")
        }
        return name.lowercased().hasSuffix(".mkv") ? name : name + ".mkv"
    }
    private static func saveError(_ code: Int32, _ destination: URL) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSLocalizedDescriptionKey: "Could not save \(destination.lastPathComponent): \(String(cString: strerror(code)))"])
    }
    /// Prefer atomic publication. MKV exports may opt into an exclusive copy on
    /// volumes without exclusive rename or hard links. Never use a replacing rename.
    static func commit(_ temporary: URL, to destination: URL, runner: ProcessRunner? = nil,
                       allowCopyFallback: Bool = false, progress: (Double) -> Void = { _ in },
                       operations: PublicationOperations = .init()) throws {
        try runner?.check()
        let failure = operations.renameExclusive(temporary, destination)
        if failure == 0 { return }
        guard failure == ENOTSUP || failure == ENOSYS else { throw saveError(failure, destination) }
        var source = stat()
        guard temporary.withUnsafeFileSystemRepresentation({ lstat($0!, &source) }) == 0 else { throw saveError(errno, destination) }
        guard source.st_mode & S_IFMT == S_IFREG else { throw saveError(failure, destination) }
        try runner?.check()
        let linkFailure = operations.hardLink(temporary, destination)
        if linkFailure == 0 {
            // The complete file is already published. A failed unlink must not turn
            // it into a failed export; the caller also cleans its owned temporary.
            _ = temporary.withUnsafeFileSystemRepresentation { unlink($0!) }
            return
        }
        guard allowCopyFallback, [ENOTSUP, ENOSYS, EPERM].contains(linkFailure) else { throw saveError(linkFailure, destination) }
        try copyExclusively(temporary, to: destination, runner: runner, progress: progress, operations: operations)
    }
    /// O_EXCL reserves the actual destination, including on SMB. The final name
    /// can be visible during this copy, so completion is reported only after flush
    /// and close. Failure/cancellation removes only the inode created by this copy.
    private static func copyExclusively(_ temporary: URL, to destination: URL, runner: ProcessRunner?,
                                        progress: (Double) -> Void, operations: PublicationOperations) throws {
        try runner?.check()
        let input = temporary.withUnsafeFileSystemRepresentation { Darwin.open($0!, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) }
        guard input >= 0 else { throw saveError(errno, destination) }
        defer { close(input) }
        var before = stat()
        guard fstat(input, &before) == 0 else { throw saveError(errno, destination) }
        guard before.st_mode & S_IFMT == S_IFREG else { throw saveError(EINVAL, destination) }
        var output = destination.withUnsafeFileSystemRepresentation { Darwin.open($0!, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o666) }
        guard output >= 0 else { throw saveError(errno, destination) }
        var owned = stat(), published = false
        let hasIdentity = fstat(output, &owned) == 0
        defer {
            if output >= 0 { close(output) }
            if !published, hasIdentity, owned.st_ino != 0 {
                var current = stat()
                destination.withUnsafeFileSystemRepresentation { path in
                    if lstat(path!, &current) == 0 && current.st_dev == owned.st_dev && current.st_ino == owned.st_ino {
                        _ = unlink(path!)
                    }
                }
            }
        }
        guard hasIdentity else { throw saveError(errno, destination) }
        var buffer = [UInt8](repeating: 0, count: 1024 * 1024), copied: Int64 = 0
        while true {
            try runner?.check()
            let amount = buffer.withUnsafeMutableBytes { Darwin.read(input, $0.baseAddress!, $0.count) }
            if amount < 0 {
                if errno == EINTR { continue }
                throw saveError(errno, destination)
            }
            if amount == 0 { break }
            try buffer.withUnsafeBytes { bytes in
                var offset = 0
                while offset < amount {
                    try runner?.check()
                    let written = operations.write(output, bytes.baseAddress!.advanced(by: offset), amount - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw saveError(errno, destination)
                    }
                    guard written > 0 else { throw saveError(EIO, destination) }
                    offset += written
                }
            }
            copied += Int64(amount)
            progress(before.st_size > 0 ? min(1, Double(copied) / Double(before.st_size)) : 1)
        }
        try runner?.check()
        var after = stat(), saved = stat()
        guard fstat(input, &after) == 0, fstat(output, &saved) == 0 else { throw saveError(errno, destination) }
        guard copied == before.st_size, saved.st_size == before.st_size,
              after.st_size == before.st_size, after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
            throw KinoError("The prepared MKV changed while saving. No completed output was published.")
        }
        while fsync(output) != 0 {
            if errno != EINTR { throw saveError(errno, destination) }
            try runner?.check()
        }
        try runner?.check()
        let closed = close(output), closeError = errno
        output = -1
        guard closed == 0 else { throw saveError(closeError, destination) }
        var current = stat()
        guard destination.withUnsafeFileSystemRepresentation({ lstat($0!, &current) }) == 0,
              current.st_dev == owned.st_dev, current.st_ino == owned.st_ino else {
            throw KinoError("The destination changed while saving. The replacement file was left untouched.")
        }
        published = true
        _ = temporary.withUnsafeFileSystemRepresentation { unlink($0!) }
    }
}
