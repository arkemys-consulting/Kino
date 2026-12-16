import Foundation

struct ExternalSubtitle: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    let url: URL
    let trackID: Int
    let codec: String
    var language: String
    var name: String
    var isForced = false
    var isDefault = false
    var included = true
    var selectionTrack: MediaTrack { MediaTrack(id: trackID, type: "subtitles", codec: codec, language: language, name: name, channels: nil, dimensions: nil, isForced: isForced, isDefault: isDefault, included: included) }
}
struct ChapterRename: Codable, Equatable, Sendable {
    let name: String
    let start: String
    let originalName: String
}
struct ChapterEntry: Identifiable, Equatable, Sendable {
    let id: String
    let atomID: String
    let start: String
    let name: String
    let language: String
    let edition: Int
    let depth: Int
    var timeLabel: String { start.components(separatedBy: ".").first ?? start }
    var languageLabel: String { Locale(identifier: "en").localizedString(forLanguageCode: language) ?? language }
}
struct ChapterSnapshot: Sendable {
    let data: Data
    let entries: [ChapterEntry]
    var count: Int { Set(entries.map(\.atomID)).count }
}

/// Full XML only: no conversion through a simple chapter list, which would lose
/// editions, nested atoms, end timestamps, languages, UIDs and playback flags.
final class ChapterXML {
    let document: XMLDocument
    private var targets: [String: XMLElement] = [:]
    private(set) var entries: [ChapterEntry] = []
    init(_ data: Data) throws {
        document = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard let root = document.rootElement(), root.name == "Chapters" else { throw KinoError("Invalid chapter XML returned by MKVToolNix.") }
        for (edition, element) in root.elements(forName: "EditionEntry").enumerated() { visit(element, prefix: "e\(edition)", edition: edition, depth: 0) }
    }
    private func visit(_ parent: XMLElement, prefix: String, edition: Int, depth: Int) {
        for (index, atom) in parent.elements(forName: "ChapterAtom").enumerated() {
            let path = prefix + "/a\(index)"
            let start = atom.elements(forName: "ChapterTimeStart").first?.stringValue ?? ""
            let displays = atom.elements(forName: "ChapterDisplay")
            if displays.isEmpty {
                entries.append(ChapterEntry(id: path + "/d0", atomID: path, start: start, name: "", language: "und", edition: edition, depth: depth))
                targets[path + "/d0"] = atom
            } else {
                for (displayIndex, display) in displays.enumerated() {
                    let key = path + "/d\(displayIndex)"
                    entries.append(ChapterEntry(id: key, atomID: path, start: start, name: display.elements(forName: "ChapterString").first?.stringValue ?? "", language: display.elements(forName: "ChapLanguageIETF").first?.stringValue ?? display.elements(forName: "ChapterLanguage").first?.stringValue ?? "und", edition: edition, depth: depth))
                    targets[key] = display
                }
            }
            visit(atom, prefix: path, edition: edition, depth: depth + 1)
        }
    }
    func renamed(_ edits: [String: ChapterRename]) throws -> Data {
        for (key, edit) in edits {
            guard let entry = entries.first(where: { $0.id == key }), entry.start == edit.start, entry.name == edit.originalName, let target = targets[key] else {
                throw KinoError("The source chapters changed after editing. Open Edit Chapters and reset the names before trying again.")
            }
            guard !edit.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw KinoError("A chapter name cannot be empty. Reset its name to keep the original.") }
            let display: XMLElement
            if target.name == "ChapterAtom" {
                display = XMLElement(name: "ChapterDisplay"); target.addChild(display)
                display.addChild(XMLElement(name: "ChapterLanguage", stringValue: "und"))
            } else { display = target }
            if let string = display.elements(forName: "ChapterString").first { string.stringValue = edit.name }
            else { display.insertChild(XMLElement(name: "ChapterString", stringValue: edit.name), at: 0) }
        }
        return document.xmlData(options: .nodePrettyPrint)
    }
    var snapshot: ChapterSnapshot { ChapterSnapshot(data: document.xmlData(options: .nodePrettyPrint), entries: entries) }
    static var emptyData: Data { Data("<?xml version=\"1.0\"?><Chapters/>".utf8) }
}

final class EditingWorkspace {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Kino-editing-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
    deinit { cleanup() }
}

extension Engine {
    func companion(_ name: String) throws -> URL {
        let candidates = [url.deletingLastPathComponent().appendingPathComponent(name), url.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent(name)]
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { throw KinoError("\(name) was not found beside mkvmerge. Install the complete MKVToolNix CLI to edit chapters.") }
        return executable
    }
    func subtitleTracks(_ source: URL, runner: ProcessRunner) throws -> [ExternalSubtitle] {
        guard source.isFileURL, FileManager.default.isReadableFile(atPath: source.path) else { throw KinoError("Subtitle file is no longer readable: \(source.lastPathComponent).") }
        let info = try identifyRaw(source, runner: runner, requireVideo: false)
        guard !info.tracks.isEmpty, info.tracks.allSatisfy({ $0.type == "subtitles" }) else { throw KinoError("Choose a subtitle file, such as SRT, ASS, SSA, VTT, SUP or IDX.") }
        return info.tracks.map { track in
            ExternalSubtitle(url: source, trackID: track.id, codec: track.codec, language: track.language.isEmpty ? "und" : track.language, name: track.name.isEmpty ? source.deletingPathExtension().lastPathComponent : track.name, isForced: track.isForced, isDefault: track.isDefault)
        }
    }
    func validateExternalSubtitles(_ title: MediaTitle, runner: ProcessRunner) throws {
        let selected = title.externalSubtitles.filter(\.included)
        for source in Set(selected.map(\.url)) {
            let current = try subtitleTracks(source, runner: runner)
            for saved in selected where saved.url == source {
                guard current.contains(where: { $0.trackID == saved.trackID && $0.codec == saved.codec }) else { throw KinoError("The subtitle file changed after import. Remove and add \(source.lastPathComponent) again.") }
                guard !saved.language.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw KinoError("Set the subtitle language, or use und for an unknown language.") }
            }
        }
    }
    func externalSubtitleArguments(_ title: MediaTitle) -> [String] {
        let selected = title.externalSubtitles.filter(\.included)
        var args: [String] = [], seen = Set<URL>()
        for subtitle in selected where seen.insert(subtitle.url).inserted {
            let tracks = selected.filter { $0.url == subtitle.url }
            args += ["--no-video", "--no-audio", "--no-buttons", "--no-chapters", "--no-global-tags", "--subtitle-tracks", tracks.map { String($0.trackID) }.joined(separator: ",")]
            for track in tracks {
                args += ["--language", "\(track.trackID):\(track.language)", "--track-name", "\(track.trackID):\(track.name)", "--forced-display-flag", "\(track.trackID):\(track.isForced ? 1 : 0)", "--default-track-flag", "\(track.trackID):\(track.isDefault ? 1 : 0)"]
            }
            args.append(subtitle.url.path)
        }
        return args
    }
    func readChapters(_ source: URL, runner: ProcessRunner) throws -> ChapterSnapshot {
        try runner.check()
        guard ["mkv", "mks", "mpls"].contains(source.pathExtension.lowercased()) else { return try ChapterXML(ChapterXML.emptyData).snapshot }
        let work = try EditingWorkspace(); defer { work.cleanup() }
        let input: URL
        if source.pathExtension.lowercased() == "mpls" {
            input = work.root.appendingPathComponent("chapters-only.mkv")
            let result = try runner.run(url, ["--output", input.path, "--no-video", "--no-audio", "--no-subtitles", "--no-buttons", source.path], timeout: 90)
            guard result.status <= 1 else { throw KinoError(String(result.text.suffix(4000))) }
        } else { input = source }
        let xml = work.root.appendingPathComponent("chapters.xml")
        let result = try runner.run(companion("mkvextract"), [input.path, "chapters", xml.path], timeout: 45)
        guard result.status <= 1 else { throw KinoError(String(result.text.suffix(4000))) }
        let data = FileManager.default.fileExists(atPath: xml.path) ? try Data(contentsOf: xml) : ChapterXML.emptyData
        return try ChapterXML(data).snapshot
    }
    func prepareChapterFile(_ title: MediaTitle, workspace: EditingWorkspace, runner: ProcessRunner) throws -> URL? {
        guard title.keepChapters, !title.chapterRenames.isEmpty else { return nil }
        let snapshot = try readChapters(title.url, runner: runner)
        let xml = try ChapterXML(snapshot.data).renamed(title.chapterRenames)
        let file = workspace.root.appendingPathComponent("renamed-chapters.xml")
        try xml.write(to: file, options: .atomic)
        return file
    }
    func verifyChapterNames(_ title: MediaTitle, output: URL, runner: ProcessRunner) throws {
        guard title.keepChapters, !title.chapterRenames.isEmpty else { return }
        let entries = try readChapters(output, runner: runner).entries
        for (key, edit) in title.chapterRenames {
            guard entries.contains(where: { $0.id == key && $0.start == edit.start && $0.name == edit.name }) else { throw KinoError("The created MKV did not retain the edited chapter names. No output file was published.") }
        }
    }
}
