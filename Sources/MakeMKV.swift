import Foundation
import Darwin

struct MakeMKVTitle: Identifiable, Equatable {
    let id: Int
    var name = ""
    var sourceFile = ""
    var duration = 0.0
    var bytes: Int64 = 0
    var included = false
    var label: String { name.isEmpty ? (sourceFile.isEmpty ? "Title \(id + 1)" : sourceFile) : name }
    var detail: String {
        var parts = [String]()
        if duration > 0 { let value = Int(duration); parts.append(String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)) }
        if bytes > 0 { parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
        if !sourceFile.isEmpty && sourceFile != label { parts.append(sourceFile) }
        return parts.joined(separator: " · ")
    }
}
struct MakeMKVDrive: Identifiable, Equatable {
    let id: Int
    let name: String
    let disc: String
    let device: String
    var label: String { disc.isEmpty ? name : "\(disc) · \(name)" }
}
struct MakeMKVInput {
    let token: String
    let name: String
    let url: URL?
    let root: URL?
    let drive: MakeMKVDrive?

    static func physical(_ drive: MakeMKVDrive) -> MakeMKVInput {
        MakeMKVInput(token: "disc:\(drive.id)", name: drive.disc.isEmpty ? drive.name : drive.disc, url: nil, root: nil, drive: drive)
    }
    static func canonical(_ url: URL) throws -> URL {
        guard url.isFileURL, let path = realpath(url.path, nil) else { throw KinoError("The selected file or folder is no longer available.") }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path))
    }
    static func file(_ url: URL) throws -> MakeMKVInput {
        var source = try canonical(url)
        let fm = FileManager.default, isDirectory = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        if !isDirectory && source.pathExtension.lowercased() == "iso" {
            guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true, fm.isReadableFile(atPath: source.path) else { throw KinoError("The ISO is not readable.") }
            return MakeMKVInput(token: "iso:" + source.path, name: source.deletingPathExtension().lastPathComponent, url: source, root: nil, drive: nil)
        }
        if !isDirectory && ["index.bdmv", "discatt.dat"].contains(source.lastPathComponent.lowercased()) {
            source = source.deletingLastPathComponent()
        } else if !isDirectory { throw KinoError("Choose a Blu-ray ISO, its folder, index.bdmv or discatt.dat.") }
        if source.lastPathComponent.uppercased() == "BDMV" { source.deleteLastPathComponent() }
        let children = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        let discatt = children.first { $0.lastPathComponent.lowercased() == "discatt.dat" }
        let bdmv = children.first { $0.lastPathComponent.uppercased() == "BDMV" }
        let index = try bdmv.flatMap { folder in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first { $0.lastPathComponent.lowercased() == "index.bdmv" } }
        guard let entry = discatt ?? index, fm.isReadableFile(atPath: entry.path) else { throw KinoError("This folder has no readable Blu-ray index or MakeMKV backup metadata.") }
        return MakeMKVInput(token: "file:" + entry.path, name: source.lastPathComponent, url: entry, root: source, drive: nil)
    }
    func fingerprint(runner: ProcessRunner = ProcessRunner()) throws -> [String] {
        try runner.check()
        if let root = root {
            return try FolderISO.snapshot(root, runner: runner).map { "\($0.path)|\($0.device)|\($0.inode)|\($0.size)|\($0.modified)|\($0.nanoseconds)" }
        }
        guard let url = url else { return [] }
        var value = stat()
        guard stat(url.path, &value) == 0 else { throw KinoError("The source file is no longer available.") }
        return ["\(value.st_dev)|\(value.st_ino)|\(value.st_size)|\(value.st_mtimespec.tv_sec)|\(value.st_mtimespec.tv_nsec)"]
    }
}

/// MakeMKV's documented robot protocol uses CSV fields with backslash-escaped strings.
enum MakeMKVProtocol {
    static func fields(_ text: String) -> [String]? {
        var result: [String] = [], value = "", quoted = false, escaped = false
        for character in text {
            if escaped {
                switch character { case "n": value.append("\n"); case "r": value.append("\r"); case "t": value.append("\t"); default: value.append(character) }
                escaped = false
            } else if quoted && character == "\\" { escaped = true }
            else if character == "\"" { quoted.toggle() }
            else if character == "," && !quoted { result.append(value); value = "" }
            else { value.append(character) }
        }
        guard !quoted && !escaped else { return nil }
        result.append(value); return result
    }
    static func progress(_ line: String) -> Double? {
        guard line.hasPrefix("PRGV:"), let fields = fields(String(line.dropFirst(5))), fields.count == 3,
              let total = Double(fields[1]), let maximum = Double(fields[2]), total.isFinite, maximum.isFinite, total >= 0, maximum > 0 else { return nil }
        return min(1, total / maximum)
    }
}
struct MakeMKVInfo {
    var titles: [MakeMKVTitle] = []
    var drives: [MakeMKVDrive] = []
    var messages: [String] = []
    static func parse(_ text: String) -> MakeMKVInfo {
        var result = MakeMKVInfo(), titles: [Int: MakeMKVTitle] = [:], drives: [Int: MakeMKVDrive] = [:]
        for line in text.components(separatedBy: .newlines) {
            guard let colon = line.firstIndex(of: ":"), let values = MakeMKVProtocol.fields(String(line[line.index(after: colon)...])) else { continue }
            switch String(line[..<colon]) {
            case "TINFO":
                guard values.count >= 4, let id = Int(values[0]), (0..<Int(Int32.max)).contains(id), let attribute = Int(values[1]) else { continue }
                var title = titles[id] ?? MakeMKVTitle(id: id)
                switch attribute {
                case 2: title.name = values[3]
                case 9:
                    let parts = values[3].split(separator: ":").compactMap { Double($0) }
                    if parts.count == 3 && parts.allSatisfy({ $0.isFinite && $0 >= 0 }) {
                        let seconds = parts[0] * 3600 + parts[1] * 60 + parts[2]
                        if seconds.isFinite && seconds < Double(Int.max) { title.duration = seconds }
                    }
                case 11: title.bytes = max(0, Int64(values[3]) ?? 0)
                case 16: title.sourceFile = values[3]
                default: break
                }
                titles[id] = title
            case "DRV":
                guard values.count >= 6, let id = Int(values[0]), (0..<9999).contains(id), let visible = Int(values[1]), visible != 0, !values[4].isEmpty else { continue }
                drives[id] = MakeMKVDrive(id: id, name: values[4], disc: values[5], device: values.count > 6 ? values[6] : "")
            case "MSG": if values.count >= 4 { result.messages.append(String(values[3].prefix(1500))); result.messages = Array(result.messages.suffix(20)) }
            default: break
            }
        }
        result.titles = titles.values.sorted { a, b in a.duration == b.duration ? (a.bytes == b.bytes ? a.id < b.id : a.bytes > b.bytes) : a.duration > b.duration }
        if !result.titles.isEmpty { result.titles[0].included = true }
        result.drives = drives.values.sorted { $0.id < $1.id }
        return result
    }
}

struct MakeMKVFailure: LocalizedError {
    let unexpectedStop: Bool
    let message: String
    var errorDescription: String? { message }
}

struct MakeMKVClient {
    let url: URL
    static func discover(chosen: String?) -> MakeMKVClient? {
        let fm = FileManager.default
        let paths = [chosen].compactMap { $0 } + ["/opt/homebrew/bin/makemkvcon", "/Applications/MakeMKV.app", "/Applications/Apps/MakeMKV.app", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/MakeMKV.app").path]
        for path in paths {
            var file = URL(fileURLWithPath: path)
            if file.pathExtension.lowercased() == "app" { file.appendPathComponent("Contents/MacOS/makemkvcon") }
            if fm.isExecutableFile(atPath: file.path),
               (try? fm.attributesOfItem(atPath: file.resolvingSymlinksInPath().path)[.type] as? FileAttributeType) == .typeRegular { return MakeMKVClient(url: file) }
        }
        return nil
    }
    var app: URL? {
        var path = url.resolvingSymlinksInPath()
        while path.path != "/" { if path.pathExtension.lowercased() == "app" { return path }; path.deleteLastPathComponent() }
        return nil
    }
    /// Public LibMMBD API supplied by the user's MakeMKV installation, never bundled.
    var decryptionLibrary: URL? {
        var candidates = [URL]()
        if let app = app {
            candidates += ["Contents/lib/libmmbd_new.dylib", "Contents/lib/libmmbd.dylib"].map { app.appendingPathComponent($0) }
        }
        let executable = url.resolvingSymlinksInPath()
        candidates += [executable.deletingLastPathComponent().appendingPathComponent("../lib/libmmbd.dylib"),
                       executable.deletingLastPathComponent().appendingPathComponent("libmmbd.dylib")]
        return candidates.first { FileManager.default.isReadableFile(atPath: $0.path) &&
            (try? FileManager.default.attributesOfItem(atPath: $0.resolvingSymlinksInPath().path)[.type] as? FileAttributeType) == .typeRegular }
    }
    func arguments(for input: MakeMKVInput? = nil) -> [String] {
        var args = ["--robot", "--cache=128", "--messages=-stdout", "--progress=-same"]
        if input?.drive == nil && input != nil { args.append("--noscan") }
        return args
    }
    func drives(runner: ProcessRunner) throws -> [MakeMKVDrive] {
        let result = try runner.run(url, arguments() + ["info", "disc:9999"], timeout: 120)
        let info = MakeMKVInfo.parse(String(decoding: result.out, as: UTF8.self))
        if info.drives.isEmpty && result.status != 0 { throw failure(result, fallback: "MakeMKV could not find a readable disc drive.") }
        return info.drives
    }
    func inspect(_ input: MakeMKVInput, runner: ProcessRunner, progress: @escaping @Sendable (Double) -> Void) throws -> MakeMKVInfo {
        let result = try runner.run(url, arguments(for: input) + ["--minlength=0", "info", input.token]) { line in
            if let value = MakeMKVProtocol.progress(line) { progress(value) }
        }
        let info = MakeMKVInfo.parse(String(decoding: result.out, as: UTF8.self))
        guard result.status == 0, !info.titles.isEmpty else { throw failure(result, fallback: "MakeMKV could not read titles from this source.") }
        return info
    }
    func failure(_ result: ProcessOutput, fallback: String) -> MakeMKVFailure {
        let stopped = result.terminationSignal != nil || result.status == 139 || result.status == 134
        let outcome = result.terminationSignal.map { "MakeMKV was stopped by signal \($0)." } ?? "MakeMKV exited with code \(result.status)."
        let messages = MakeMKVInfo.parse(String(decoding: result.out, as: UTF8.self)).messages
        let stderr = String(String(decoding: result.err, as: UTF8.self).suffix(3000)).trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = (Array(messages.suffix(8)) + (stderr.isEmpty ? [] : [stderr])).joined(separator: "\n")
        let message = (stopped ? "MakeMKV stopped unexpectedly while processing this source." : fallback) + "\n" + outcome
        return MakeMKVFailure(unexpectedStop: stopped, message: message + (detail.isEmpty ? "" : "\n\n" + detail))
    }
    static func folderName(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value != ".", value != "..", !value.contains("/"), !value.contains(":"), !value.contains("\0"), value.utf8.count <= 200 else { throw KinoError("Use an output folder name of 1–200 bytes, without slashes or colons.") }
        return value
    }
    func extract(_ input: MakeMKVInput, titles: [MakeMKVTitle], expected: [String], output: URL, engine: Engine,
                 runner: ProcessRunner, progress: @escaping @Sendable (Double, String) -> Void) throws -> [URL] {
        let fm = FileManager.default
        guard !titles.isEmpty, Set(titles.map(\.id)).count == titles.count else { throw KinoError("Choose at least one distinct MakeMKV title.") }
        let parent = try MakeMKVInput.canonical(output.deletingLastPathComponent()), target = parent.appendingPathComponent(try Self.folderName(output.lastPathComponent))
        if let root = input.root, target.path == root.path || target.path.hasPrefix(root.path + "/") { throw KinoError("Choose an output folder outside the source Blu-ray.") }
        guard !fm.fileExists(atPath: target.path) else { throw KinoError("\(target.lastPathComponent) already exists. Choose another folder name.") }
        guard try input.fingerprint(runner: runner) == expected else { throw KinoError("The source changed after MakeMKV opened it. Open it again before preparing the titles.") }
        if let drive = input.drive {
            let current = try inspect(input, runner: runner) { _ in }
            guard current.drives.contains(where: { $0.id == drive.id && $0.name == drive.name && $0.device == drive.device && $0.disc == drive.disc }), titles.allSatisfy({ selected in current.titles.contains { $0.id == selected.id && $0.duration == selected.duration && $0.bytes == selected.bytes && $0.sourceFile == selected.sourceFile } }) else {
                throw KinoError("The selected drive or disc changed. Find discs and open the disc again.")
            }
        }
        let required = titles.reduce(Int64(0)) { total, title in let (next, overflow) = total.addingReportingOverflow(title.bytes); return overflow ? Int64.max : next }
        let attributes = try fm.attributesOfFileSystem(forPath: parent.path)
        if let free = attributes[.systemFreeSize] as? NSNumber, free.int64Value < required || free.int64Value - required < 64 * 1024 * 1024 { throw KinoError("There is not enough free space for the selected MakeMKV titles.") }
        let workspace = parent.appendingPathComponent(".kino-makemkv-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: workspace) }
        let collection = workspace.appendingPathComponent("Prepared", isDirectory: true)
        try fm.createDirectory(at: collection, withIntermediateDirectories: false)
        var files = [String]()
        for (index, title) in titles.enumerated() {
            try runner.check()
            let stage = workspace.appendingPathComponent("Title-\(title.id)", isDirectory: true)
            try fm.createDirectory(at: stage, withIntermediateDirectories: false)
            progress(Double(index) / Double(titles.count), "Preparing \(title.label)")
            let result = try runner.run(url, arguments(for: input) + ["--minlength=0", "mkv", input.token, String(title.id), stage.path]) { line in
                if let value = MakeMKVProtocol.progress(line) { progress((Double(index) + value * 0.9) / Double(titles.count), "Preparing \(title.label)") }
            }
            guard result.status == 0 else { throw failure(result, fallback: "MakeMKV could not prepare \(title.label).") }
            try runner.check()
            let children = try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            let videos = try children.filter { file in
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else { throw KinoError("MakeMKV returned an unexpected symbolic link.") }
                return file.pathExtension.lowercased() == "mkv" && values.isRegularFile == true
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !videos.isEmpty else { throw failure(result, fallback: "MakeMKV did not create a complete MKV for \(title.label). Check its setup, activation and source support.") }
            var verifiedDuration = 0.0
            for (part, file) in videos.enumerated() {
                progress((Double(index) + 0.92) / Double(titles.count), "Verifying \(title.label)")
                let info = try engine.identify(file, runner: runner)
                guard info.duration > 0, info.tracks.contains(where: { $0.type == "video" }), (try fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0 > 0 else { throw KinoError("MakeMKV output verification failed for \(title.label).") }
                verifiedDuration += info.duration
                var stem = file.deletingPathExtension().lastPathComponent
                while stem.utf8.count > 180 { stem.removeLast() }
                let name = try OutputFiles.safeName(String(format: "%03d-%02d - ", title.id + 1, part + 1) + stem)
                try OutputFiles.commit(file, to: collection.appendingPathComponent(name)); files.append(name)
            }
            guard verifiedDuration >= title.duration - max(2, title.duration * 0.01) else { throw KinoError("The prepared MKV is shorter than the selected title. No output folder was saved.") }
        }
        try runner.check()
        guard try input.fingerprint(runner: runner) == expected else { throw KinoError("The source changed during MakeMKV preparation. No output folder was saved.") }
        progress(0.99, "Saving prepared MKVs…")
        try runner.check(); try OutputFiles.commit(collection, to: target)
        return files.map { target.appendingPathComponent($0) }
    }
}

enum MakeMKVPhase { case scanning, ready, running, created, failed, cancelled
    var active: Bool { self == .scanning || self == .running }
}
enum MakeMKVOutput: String, CaseIterable, Identifiable {
    case mkv, folder, iso
    var id: String { rawValue }
    var label: String { switch self { case .mkv: return "MKV Titles"; case .folder: return "Decrypted Folder"; case .iso: return "Decrypted ISO" } }
    var action: String { switch self { case .mkv: return "Prepare Selected Titles"; case .folder: return "Create Decrypted Folder"; case .iso: return "Create Decrypted ISO" } }
}
struct MakeMKVJob {
    let id = UUID()
    let input: MakeMKVInput
    var outputKind = MakeMKVOutput.mkv
    var phase = MakeMKVPhase.scanning
    var titles: [MakeMKVTitle] = []
    var fingerprint: [String] = []
    var progress: Double?
    var status = "Opening source with MakeMKV…"
    var details = ""
    var unexpectedStop = false
    var directSource: URL? { input.root ?? input.url }
    var outputs: [URL] = []
}
