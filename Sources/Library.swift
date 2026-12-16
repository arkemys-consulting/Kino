import AppKit
import SwiftUI
import UserNotifications
import IOKit.pwr_mgt
import UniformTypeIdentifiers

struct LibrarySource: Identifiable {
    let id: String
    let url: URL
    var name: String
    var root: URL
    var mount: MountedImage?
    var notes: [String] = []
    var issue: String?
    var savedTitles: [SavedTitle] = []
}

@MainActor final class Library: ObservableObject {
    @Published var engine: Engine?
    @Published var engineIssue = "Looking for MKVToolNix…"
    @Published var checkingEngine = false
    @Published var homebrew: URL?
    @Published var installingMKVToolNix = false
    @Published var installStatus = ""
    @Published var installLog = ""
    @Published var installIssue: String?
    private var installTask: Task<Void, Never>?
    @Published var titles: [MediaTitle] = []
    @Published var sources: [LibrarySource] = []
    @Published var activeSourceID: String?
    @Published var sourceName = ""
    @Published var sourceURL: URL?
    @Published var focused: String? { didSet { scheduleSave(); requestThumbnails() } }
    @Published var showRaw = false
    @Published var search = ""
    @Published var scanning = false
    @Published var scanStatus = ""
    @Published var inspecting: String?
    @Published var exporting = false
    @Published var cancelling = false
    @Published var jobs: [ExportJob] = []
    @Published var showJobs = false
    @Published var isoJob: ISOJob?
    @Published var showISO = false
    @Published var cancellingISO = false
    @Published var makeMKV: MakeMKVClient?
    @Published var showMakeMKV = false
    @Published var makeMKVJob: MakeMKVJob?
    @Published var makeMKVSourceMode = 0
    @Published var makeMKVOutput = MakeMKVOutput.mkv
    @Published var makeMKVDrives: [MakeMKVDrive] = []
    @Published var selectedMakeMKVDrive: Int?
    @Published var findingMakeMKVDrives = false
    @Published var makeMKVDriveIssue = ""
    @Published var makeMKVDestination: URL?
    @Published var makeMKVFolderName = "Prepared MKVs"
    @Published var cancellingMakeMKV = false
    @Published var showEngine = false
    @Published var settingsTab = 0
    @Published var bdInfo: BDInfoClient?
    @Published var showBDInfo = false
    @Published var analysingBDInfo = false
    @Published var cancellingBDInfo = false
    @Published var bdInfoWholeDisc = false
    @Published var bdInfoReport: BDInfoReport?
    @Published var bdInfoIssue: String?
    @Published var bdInfoStatus = ""
    @Published var bdInfoSourceName = ""
    @Published var bdInfoPlaylist: String?
    private var bdInfoInput: BDInfoInput?
    private var bdInfoRunner = ProcessRunner()
    private var bdInfoTask: Task<Void, Never>?
    @Published var showMediaInfo = false
    @Published var analysingMediaInfo = false
    @Published var cancellingMediaInfo = false
    @Published var mediaInfoFiles: [MediaInfoSource] = []
    @Published var mediaInfoFileID = ""
    @Published var mediaInfoReport: MediaInfoReport?
    @Published var mediaInfoIssue: String?
    private let mediaInfoClient: MediaInfoClient
    private var mediaInfoRunner = ProcessRunner()
    private var mediaInfoTask: Task<Void, Never>?
    @Published var error: String?
    @Published var notes: [String] = []
    @Published var destination: URL?
    @Published var showNotes = false
    @Published var preferences: TrackPreferences { didSet { if let data = try? JSONEncoder().encode(preferences) { defaults.set(data, forKey: "trackPreferences") } } }
    @Published var restorePreparation: Bool { didSet { defaults.set(restorePreparation, forKey: "restorePreparation"); persistNow() } }
    @Published var notifyWhenDone: Bool { didSet { defaults.set(notifyWhenDone, forKey: "notifyWhenDone") } }
    @Published var defaultPlayer: MediaPlayer { didSet { defaults.set(defaultPlayer.rawValue, forKey: "defaultPlayer") } }
    @Published var ffmpeg: URL?
    @Published var previewFrames: [String: [PreviewFrame]] = [:]
    @Published var previewIssues: [String: String] = [:]
    @Published var loadingPreview: String?
    @Published var sessionIssue: String?
    @Published var addingSubtitlesTo: String?
    @Published var editingChapterID: String?
    @Published var loadingChapters = false
    @Published var chapterError: String?
    private var subtitleRunner = ProcessRunner()
    private var chapterRunner = ProcessRunner()
    private var subtitleTask: Task<Void, Never>?
    private var chapterTask: Task<Void, Never>?
    private let defaults: UserDefaults
    private let sessionStore: SessionStore?
    private let previewsEnabled: Bool
    private let notificationsEnabled: Bool
    private var pendingMounts: [MountedImage] = []
    private var pendingImports: [URL] = []
    private var scanRunner = ProcessRunner()
    private var readRunner = ProcessRunner()
    private var exportRunner = ProcessRunner()
    private var previewRunner = ProcessRunner()
    private var readTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var isoRunner = ProcessRunner()
    private var isoTask: Task<Void, Never>?
    private var makeMKVRunner = ProcessRunner()
    private var makeMKVTask: Task<Void, Never>?
    private let bluRayWorker: URL
    private var releaseTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var engineTask: Task<Result<Engine, Error>, Never>?
    private var generation = UUID()
    private var sourceRequest = UUID()
    private var previewRequest = UUID()
    private var releaseRequest = UUID()
    private var assertion: IOPMAssertionID = 0
    private var cleaningUp = false

    init(defaults: UserDefaults = .standard, sessionURL: URL? = SessionStore.defaultURL, restore: Bool = true, previews: Bool = true, notifications: Bool = true, homebrew: URL? = HomebrewInstaller.discover(), bluRayWorker: URL = BluRayBackup.worker, mediaInfoClient: MediaInfoClient = .bundled) {
        self.bluRayWorker = bluRayWorker
        self.mediaInfoClient = mediaInfoClient
        self.homebrew = homebrew
        self.defaults = defaults; sessionStore = sessionURL.map(SessionStore.init)
        previewsEnabled = previews; notificationsEnabled = notifications
        preferences = defaults.data(forKey: "trackPreferences").flatMap { try? JSONDecoder().decode(TrackPreferences.self, from: $0) } ?? TrackPreferences()
        restorePreparation = defaults.object(forKey: "restorePreparation") as? Bool ?? true
        notifyWhenDone = defaults.object(forKey: "notifyWhenDone") as? Bool ?? true
        defaultPlayer = defaults.string(forKey: "defaultPlayer").flatMap(MediaPlayer.init(rawValue:)) ?? .iina
        if let path = defaults.string(forKey: "destination") { destination = URL(fileURLWithPath: path) }
        ffmpeg = ThumbnailGenerator.discover(chosen: defaults.string(forKey: "ffmpeg"))
        makeMKV = MakeMKVClient.discover(chosen: defaults.string(forKey: "makemkv"))
        bdInfo = BDInfoClient.discover(chosen: defaults.string(forKey: "bdinfo"))
        var saved: SavedSession?
        if restore && restorePreparation, let store = sessionStore, FileManager.default.fileExists(atPath: store.url.path) {
            do { saved = try store.read() } catch { sessionIssue = "Could not restore the saved preparation. \(error.localizedDescription)" }
        }
        let document = saved, request = sourceRequest
        Task {
            await refreshEngine()
            guard request == sourceRequest, sources.isEmpty, pendingImports.isEmpty, !scanning, !usingMakeMKV, !analysingBDInfo && !analysingMediaInfo, let document = document else { return }
            restoreSession(document)
        }
    }
    var selected: [MediaTitle] { titles.filter(\.included) }
    var creatingISO: Bool { isoJob?.phase == .running }
    var usingMakeMKV: Bool { findingMakeMKVDrives || makeMKVJob?.phase.active == true }
    var canCreateISO: Bool { !exporting && !scanning && !creatingISO && !usingMakeMKV && !analysingBDInfo && !analysingMediaInfo && !installingMKVToolNix && !cleaningUp && addingSubtitlesTo == nil && editingChapterID == nil && !loadingChapters }
    var canPrepareMakeMKV: Bool { canCreateISO && !showMediaInfo && !showBDInfo }
    var canCloseSource: Bool { sourceURL != nil && !scanning && !exporting && !creatingISO && !usingMakeMKV && !analysingBDInfo && !analysingMediaInfo && !installingMKVToolNix }
    var canExport: Bool { !scanning && !exporting && !creatingISO && !usingMakeMKV && !analysingBDInfo && !analysingMediaInfo && !installingMKVToolNix && addingSubtitlesTo == nil && editingChapterID == nil && !loadingChapters && !sources.contains { $0.issue != nil && $0.savedTitles.contains(where: \.included) } && !selected.isEmpty && selected.allSatisfy { $0.inspected && $0.issue == nil && $0.tracks.contains { $0.type == "video" } } && engine != nil }
    var canClearJobs: Bool { jobs.contains { $0.phase.clearable } }
    var current: MediaTitle? { titles.first { $0.id == focused } }
    var activeSource: LibrarySource? { sources.first { $0.id == activeSourceID } }
    var canOpenBDInfo: Bool { canCreateISO && !showMediaInfo && !showMakeMKV && activeSource?.issue == nil && activeSource != nil && !isMatroskaSource }
    var canRunBDInfo: Bool { canCreateISO && showBDInfo && bdInfoInput != nil && bdInfo != nil && (bdInfoWholeDisc || bdInfoPlaylist != nil) }
    var canOpenMediaInfo: Bool { canCreateISO && !showMediaInfo && !showMakeMKV && !showBDInfo && !showISO && !showJobs && current.map { !MediaInfoSource.files(for: $0).isEmpty } == true && activeSource?.issue == nil }
    func openMediaInfo() {
        guard canOpenMediaInfo, let title = current else { return }
        mediaInfoFiles = MediaInfoSource.files(for: title)
        mediaInfoFileID = title.preferredPreview?.url.path ?? mediaInfoFiles.first?.id ?? ""
        mediaInfoIssue = nil; mediaInfoReport = nil; showMediaInfo = true; startMediaInfo()
    }
    func selectMediaInfoFile(_ id: String) {
        guard !analysingMediaInfo else { return }; mediaInfoFileID = id; startMediaInfo()
    }
    func startMediaInfo() {
        guard canCreateISO, showMediaInfo, let file = mediaInfoFiles.first(where: { $0.id == mediaInfoFileID }) else { return }
        mediaInfoReport = nil; mediaInfoIssue = nil; cancellingMediaInfo = false; analysingMediaInfo = true
        mediaInfoRunner = ProcessRunner(); let runner = mediaInfoRunner, client = mediaInfoClient
        mediaInfoTask = Task {
            let result = await Task.detached { Result { try client.report(file.url, runner: runner) } }.value
            switch result {
            case .success(let report): mediaInfoReport = report
            case .failure(let failure): mediaInfoIssue = failure is CancellationError ? "Reading cancelled." : failure.localizedDescription
            }
            analysingMediaInfo = false; cancellingMediaInfo = false; mediaInfoTask = nil
        }
    }
    func cancelMediaInfo() { guard analysingMediaInfo else { return }; cancellingMediaInfo = true; mediaInfoRunner.cancel() }
    func copyMediaInfoReport() {
        guard let report = mediaInfoReport else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(report.text, forType: .string)
    }
    func saveMediaInfoReport() {
        guard let report = mediaInfoReport, !analysingMediaInfo else { return }
        let panel = NSSavePanel(); panel.title = "Save Media Information"; panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "MediaInfo - " + report.source.deletingPathExtension().lastPathComponent + ".txt"
        panel.begin { [weak self] response in
            guard response == .OK, let output = panel.url else { return }
            Task { @MainActor in self?.writeMediaInfoReport(report, to: output) }
        }
    }
    private func writeMediaInfoReport(_ report: MediaInfoReport, to output: URL) {
        let temporary = output.deletingLastPathComponent().appendingPathComponent(".kino-mediainfo-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do { try Data(report.text.utf8).write(to: temporary, options: .withoutOverwriting); try OutputFiles.commit(temporary, to: output, allowCopyFallback: true) }
        catch { mediaInfoIssue = error.localizedDescription }
    }
    var isMatroskaSource: Bool { sourceURL?.pathExtension.lowercased() == "mkv" }
    var visible: [MediaTitle] {
        let local = titles.filter { $0.sourceID == activeSourceID }
        let references = Set(local.filter(\.isPlaylist).flatMap(\.clips))
        return local.filter { t in
            let category = showRaw ? !t.isPlaylist : (t.isPlaylist || !references.contains(t.url.lastPathComponent))
            return category && (search.isEmpty || t.url.lastPathComponent.localizedCaseInsensitiveContains(search) || t.clips.joined(separator: " ").localizedCaseInsensitiveContains(search))
        }
    }
    var engineLabel: String { engine?.version.components(separatedBy: " (").first?.replacingOccurrences(of: "mkvmerge", with: "MKVToolNix") ?? "Set Up MKVToolNix" }

    func openInPlayer(_ title: MediaTitle, source: SourcePreview? = nil) {
        guard !scanning, let live = titles.first(where: { $0.id == title.id }), let preview = source ?? live.preferredPreview,
              live.previewSources.contains(where: { $0.id == preview.id && $0.url == preview.url }) else { return }
        openFileInPlayer(preview.url)
    }
    func openFileInPlayer(_ url: URL) {
        let player = defaultPlayer
        guard FileManager.default.isReadableFile(atPath: url.path) else { error = "The file is no longer readable: \(url.lastPathComponent)."; return }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.bundleIdentifier) else { error = "\(player.name) is not installed. Install \(player.name) or choose another player in Settings → General."; return }
        let configuration = NSWorkspace.OpenConfiguration(); configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration) { _, failure in
            if let failure = failure { Task { @MainActor in self.error = "Could not open \(url.lastPathComponent) in \(player.name). \(failure.localizedDescription)" } }
        }
    }
    func refreshEngine() async {
        guard !exporting, !scanning, !installingMKVToolNix else { return }
        checkingEngine = true
        let path = defaults.string(forKey: "engine")
        let lookup: Task<Result<Engine, Error>, Never>
        if let active = engineTask { lookup = active }
        else { lookup = Task.detached { Result { try Engine.discover(chosen: path) } }; engineTask = lookup }
        let result = await lookup.value
        switch result { case .success(let found): engine = found; engineIssue = ""; case .failure(let err): engine = nil; engineIssue = err.localizedDescription }
        checkingEngine = false; engineTask = nil
    }
    func chooseEngine() {
        guard !installingMKVToolNix else { return }
        let panel = NSOpenPanel(); panel.title = "Choose the mkvmerge Executable"; panel.prompt = "Use mkvmerge"
        panel.canChooseDirectories = false; panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url {
            let path = url.path.hasPrefix("/opt/homebrew/Cellar/mkvtoolnix/") ? "/opt/homebrew/bin/mkvmerge" : url.path
            defaults.set(path, forKey: "engine"); Task { await refreshEngine() }
        }
    }
    func detectFFmpeg() {
        ffmpeg = ThumbnailGenerator.discover(chosen: defaults.string(forKey: "ffmpeg"))
        previewIssues = [:]; requestThumbnails()
    }
    func chooseFFmpeg() {
        let panel = NSOpenPanel(); panel.title = "Choose the ffmpeg Executable"; panel.prompt = "Use ffmpeg"; panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            let path = url.path.hasPrefix("/opt/homebrew/Cellar/ffmpeg/") ? "/opt/homebrew/bin/ffmpeg" : url.path
            defaults.set(path, forKey: "ffmpeg"); detectFFmpeg()
        }
    }
    func chooseSource() {
        guard !exporting, !scanning, !creatingISO, !usingMakeMKV && !analysingBDInfo && !analysingMediaInfo && !installingMKVToolNix else { return }
        let panel = NSOpenPanel(); panel.title = "Add Blu-ray or MKV Sources"; panel.prompt = "Add Sources"
        panel.canChooseDirectories = true; panel.canChooseFiles = true; panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { addSources(panel.urls) }
    }
    func chooseDestination() {
        let panel = NSOpenPanel(); panel.title = "Save MKV Files To"; panel.prompt = "Choose Folder"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.directoryURL = destination
        if panel.runModal() == .OK, let url = panel.url { destination = url; defaults.set(url.path, forKey: "destination"); scheduleSave() }
    }
    func selectSource(_ id: String) {
        guard let source = sources.first(where: { $0.id == id }) else { return }
        activeSourceID = id; sourceURL = source.url; sourceName = source.name; notes = source.notes
        search = ""; showRaw = false
        focused = visible.first(where: \.included)?.id ?? visible.first?.id
        scheduleSave()
    }
    func open(_ url: URL) { addSources([url]) }
    func addSources(_ urls: [URL]) {
        guard !exporting, !creatingISO, !usingMakeMKV, !analysingBDInfo && !analysingMediaInfo, !installingMKVToolNix, !cleaningUp else { return }
        for url in urls where url.isFileURL {
            let value = url.standardizedFileURL.resolvingSymlinksInPath()
            if sources.contains(where: { $0.id == value.path }) { if !scanning { selectSource(value.path) }; continue }
            if !pendingImports.contains(value) { pendingImports.append(value) }
        }
        beginImports()
    }
    private func beginImports() {
        guard scanTask == nil, !pendingImports.isEmpty else { return }
        let request = sourceRequest
        scanTask = Task {
            await releaseTask?.value
            await refreshEngine()
            guard request == sourceRequest else { scanTask = nil; return }
            guard engine != nil else { pendingImports = []; scanTask = nil; showEngine = true; error = "Install or locate MKVToolNix before opening a source."; return }
            let previousRead = readTask
            readTask?.cancel(); readRunner.cancel(); await previousRead?.value
            scanning = true; scanRunner = ProcessRunner(); let runner = scanRunner
            while !pendingImports.isEmpty && request == sourceRequest && !runner.isCancelled {
                let url = pendingImports.removeFirst(), id = url.path
                if let i = sources.firstIndex(where: { $0.id == id }), sources[i].issue == nil, titles.contains(where: { $0.sourceID == id }) { continue }
                if !sources.contains(where: { $0.id == id }) { sources.append(LibrarySource(id: id, url: url, name: url.deletingPathExtension().lastPathComponent, root: url)) }
                scanStatus = "Reading \(url.lastPathComponent)…"
                if sourceURL == nil { selectSource(id) }
                let result = await Task.detached { () -> Result<(DiscCatalog, MountedImage?), Error> in
                    var attached: MountedImage?
                    do {
                        guard FileManager.default.isReadableFile(atPath: url.path) else { throw KinoError("Source unavailable. Reconnect its disk, then choose Retry Source.") }
                        let directory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                        guard directory || ["iso", "mkv", "m2ts", "mts", "mpls"].contains(url.pathExtension.lowercased()) else { throw KinoError("Open an ISO, a BDMV folder, an MKV or an M2TS file.") }
                        let source: URL
                        if url.pathExtension.lowercased() == "iso" { let m = try DiskImages.attach(url, runner: runner); attached = m; source = m.volume } else { source = url }
                        return .success((try DiscCatalog.read(source, runner: runner), attached))
                    } catch { if let attached = attached { try? DiskImages.detach(attached) }; return .failure(error) }
                }.value
                guard request == sourceRequest, let index = sources.firstIndex(where: { $0.id == id }) else {
                    if case .success(let (_, mounted)) = result, let mounted = mounted {
                        let detached = await Task.detached { Result { try DiskImages.detach(mounted) } }.value
                        if case .failure = detached { pendingMounts.append(mounted) }
                    }
                    break
                }
                switch result {
                case .success(let (catalog, mounted)):
                    sources[index].root = catalog.root; sources[index].mount = mounted; sources[index].issue = nil; sources[index].notes = catalog.notes
                    if mounted == nil { sources[index].name = catalog.name }
                    var added = catalog.titles
                    for i in added.indices {
                        added[i].sourceID = id
                        added[i].sessionKey = added[i].url.path.hasPrefix(catalog.root.path + "/") ? String(added[i].url.path.dropFirst(catalog.root.path.count + 1)) : added[i].url.lastPathComponent
                        added[i].id = id + "\u{1f}" + added[i].sessionKey
                    }
                    let references = Set(added.filter(\.isPlaylist).flatMap(\.clips))
                    if let main = added.filter({ $0.isPlaylist || !references.contains($0.url.lastPathComponent) }).max(by: { $0.duration == $1.duration ? $0.bytes < $1.bytes : $0.duration < $1.duration }), let i = added.firstIndex(where: { $0.id == main.id }) {
                        added[i].included = true
                        if !added[i].isMatroska { added[i].likelyMain = true; added[i].outputName = sources[index].name }
                    }
                    for i in added.indices {
                        if let saved = sources[index].savedTitles.first(where: { $0.key == added[i].sessionKey }) { added[i].included = saved.included; added[i].outputName = saved.outputName; added[i].keepChapters = saved.keepChapters; added[i].externalSubtitles = saved.externalSubtitles; added[i].chapterRenames = saved.chapterRenames }
                    }
                    titles.removeAll { $0.sourceID == id }; titles += added
                    if destination == nil && mounted == nil { destination = catalog.root.deletingLastPathComponent() }
                case .failure(let failure): sources[index].issue = failure.localizedDescription
                }
                if activeSourceID == id { selectSource(id) }
            }
            scanning = false; scanTask = nil; scanStatus = ""
            beginReading(); scheduleSave(); requestThumbnails()
        }
    }
    func retrySource() {
        guard !scanning, !exporting, let source = activeSource, source.issue != nil else { return }
        pendingImports.append(source.url); beginImports()
    }
    func closeSource() { if let id = activeSourceID { removeSources([id]) } }
    func closeAllSources() { removeSources(Set(sources.map(\.id))) }
    private func removeSources(_ ids: Set<String>) {
        guard canCloseSource else { return }
        sourceRequest = UUID(); generation = UUID(); pendingImports = []
        let previousRead = readTask, previousPreview = previewTask, previousRelease = releaseTask
        let previousSubtitles = subtitleTask, previousChapters = chapterTask
        subtitleTask?.cancel(); subtitleRunner.cancel(); chapterTask?.cancel(); chapterRunner.cancel()
        addingSubtitlesTo = nil; editingChapterID = nil; loadingChapters = false; chapterError = nil
        let releaseID = UUID(); releaseRequest = releaseID
        readTask?.cancel(); readRunner.cancel(); previewTask?.cancel(); previewRunner.cancel(); previewRequest = UUID()
        let mounts = sources.filter { ids.contains($0.id) }.compactMap(\.mount)
        let removedTitles = Set(titles.filter { ids.contains($0.sourceID) }.map(\.id))
        sources.removeAll { ids.contains($0.id) }; titles.removeAll { ids.contains($0.sourceID) }
        for id in removedTitles { previewFrames[id] = nil; previewIssues[id] = nil }
        focused = nil; inspecting = nil; loadingPreview = nil; search = ""; showRaw = false; notes = []; showNotes = false; error = nil
        sourceURL = nil; sourceName = ""; activeSourceID = nil
        if let next = sources.first { selectSource(next.id) }
        persistNow()
        releaseTask = Task {
            await previousRelease?.value
            await previousRead?.value; await previousPreview?.value
            await previousSubtitles?.value; await previousChapters?.value
            for mounted in mounts {
                let result = await Task.detached { Result { try DiskImages.detach(mounted) } }.value
                if case .failure(let failure) = result { pendingMounts.append(mounted); error = failure.localizedDescription }
            }
            if releaseRequest == releaseID {
                releaseTask = nil
                if !sources.isEmpty && !scanning { beginReading(); requestThumbnails() }
            }
        }
    }
    func stopScan() { pendingImports = []; scanRunner.cancel() }
    func beginReading() {
        readRunner = ProcessRunner(); let runner = readRunner, token = generation
        guard !cleaningUp, let engine = engine else { return }
        readTask = Task {
            while !Task.isCancelled && token == generation && !runner.isCancelled {
                let title = titles.first { $0.id == focused && !$0.inspected } ?? titles.first { $0.included && !$0.inspected } ?? titles.first { !$0.inspected }
                guard let title = title else { break }
                inspecting = title.id
                let result = await Task.detached { Result { try engine.identify(title.url, runner: runner) } }.value
                guard !Task.isCancelled, token == generation, let i = titles.firstIndex(where: { $0.id == title.id }) else { break }
                switch result {
                case .success(let info):
                    titles[i].tracks = info.tracks; titles[i].chapters = info.chapters; titles[i].playlistPlan = info.playlistPlan
                    if info.duration > 0 { titles[i].duration = info.duration }
                    if info.bytes > 0 { titles[i].bytes = info.bytes }
                    if !info.clips.isEmpty { titles[i].clips = info.clips }
                    if let saved = sources.first(where: { $0.id == title.sourceID })?.savedTitles.first(where: { $0.key == title.sessionKey }), !saved.tracks.isEmpty {
                        for j in titles[i].tracks.indices { if let choice = saved.tracks.first(where: { $0.matches(titles[i].tracks[j]) }) { titles[i].tracks[j].included = choice.included } }
                    } else {
                        let applied = preferences.applying(to: info.tracks); titles[i].tracks = applied.tracks; titles[i].preferenceNotice = applied.notice
                    }
                case .failure(let e): if e is CancellationError { break }; titles[i].issue = e.localizedDescription
                }
                titles[i].inspected = true; scheduleSave()
                if focused == title.id { requestThumbnails() }
            }
            if token == generation { inspecting = nil }
        }
    }
    func update(_ id: String, _ mutate: (inout MediaTitle) -> Void) {
        guard !exporting, let i = titles.firstIndex(where: { $0.id == id }) else { return }
        mutate(&titles[i]); scheduleSave()
    }
    func includeOnlyMain() {
        guard !exporting, !isMatroskaSource else { return }
        for i in titles.indices where titles[i].sourceID == activeSourceID { titles[i].included = titles[i].likelyMain }
        scheduleSave()
    }
    func applyPreferencesToSelection() {
        guard !exporting else { return }
        for i in titles.indices where titles[i].included && titles[i].inspected {
            let applied = preferences.applying(to: titles[i].tracks); titles[i].tracks = applied.tracks; titles[i].preferenceNotice = applied.notice
            let external = preferences.applying(to: titles[i].externalSubtitles.map(\.selectionTrack)).tracks
            for j in external.indices { titles[i].externalSubtitles[j].included = external[j].included }
        }
        scheduleSave()
    }
    func chooseSubtitles(for id: String) {
        guard !exporting, addingSubtitlesTo == nil, titles.contains(where: { $0.id == id && $0.inspected }) else { return }
        let panel = NSOpenPanel(); panel.title = "Add Subtitle Files"; panel.prompt = "Add Subtitles"
        panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { addSubtitles(panel.urls, to: id) }
    }
    func addSubtitles(_ urls: [URL], to id: String) {
        guard !exporting, !cleaningUp, addingSubtitlesTo == nil, let engine = engine, titles.contains(where: { $0.id == id }) else { return }
        addingSubtitlesTo = id; subtitleRunner = ProcessRunner()
        let runner = subtitleRunner, token = generation
        subtitleTask = Task {
            let result = await Task.detached { Result { try urls.map { try engine.subtitleTracks($0.standardizedFileURL.resolvingSymlinksInPath(), runner: runner) }.flatMap { $0 } } }.value
            guard !Task.isCancelled, token == generation, let i = titles.firstIndex(where: { $0.id == id }) else { return }
            switch result {
            case .success(let tracks):
                for track in tracks where !titles[i].externalSubtitles.contains(where: { $0.url == track.url && $0.trackID == track.trackID }) { titles[i].externalSubtitles.append(track) }
                scheduleSave()
            case .failure(let failure): if !(failure is CancellationError) { error = failure.localizedDescription }
            }
            addingSubtitlesTo = nil
        }
    }
    func openChapterEditor(_ id: String) {
        guard !exporting, !cleaningUp, let title = titles.first(where: { $0.id == id && $0.inspected }), let engine = engine else { return }
        editingChapterID = id; loadingChapters = true; chapterError = nil
        let previous = chapterTask; chapterTask?.cancel(); chapterRunner.cancel()
        chapterRunner = ProcessRunner(); let runner = chapterRunner, token = generation
        chapterTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let result = await Task.detached { Result { try engine.readChapters(title.url, runner: runner) } }.value
            guard !Task.isCancelled, token == generation, editingChapterID == id, let i = titles.firstIndex(where: { $0.id == id }) else { return }
            switch result {
            case .success(let snapshot): titles[i].chapterEntries = snapshot.entries; titles[i].chapters = snapshot.count
            case .failure(let failure): if !(failure is CancellationError) { chapterError = failure.localizedDescription }
            }
            loadingChapters = false
        }
    }
    func closeChapterEditor() {
        editingChapterID = nil; loadingChapters = false; chapterError = nil
        chapterTask?.cancel(); chapterRunner.cancel()
    }
    func renameChapter(_ entry: ChapterEntry, in titleID: String, to name: String) {
        update(titleID) { title in
            title.chapterRenames[entry.id] = name == entry.name ? nil : ChapterRename(name: name, start: entry.start, originalName: entry.name)
        }
    }
    func clearJobs() { jobs.removeAll { $0.phase.clearable }; persistNow() }
    func requestThumbnails() {
        guard previewsEnabled, !cleaningUp, !scanning, let title = current, title.inspected, title.issue == nil, previewFrames[title.id] == nil, previewIssues[title.id] == nil, loadingPreview != title.id, let executable = ffmpeg, let source = title.preferredPreview else { return }
        let duration = source.duration > 0 ? source.duration : title.duration
        guard duration > 0 else { return }
        let previous = previewTask
        previewTask?.cancel(); previewRunner.cancel()
        previewRunner = ProcessRunner(); let runner = previewRunner, request = UUID(); previewRequest = request
        loadingPreview = title.id
        previewTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let result = await Task.detached { Result { try ThumbnailGenerator.frames(source: source.url, duration: duration, executable: executable, runner: runner) } }.value
            guard !Task.isCancelled, request == previewRequest, titles.contains(where: { $0.id == title.id }) else { return }
            switch result { case .success(let frames): previewFrames[title.id] = frames; case .failure(let failure): if !(failure is CancellationError) { previewIssues[title.id] = failure.localizedDescription } }
            loadingPreview = nil
        }
    }
    func scheduleSave() {
        guard sessionStore != nil else { return }
        saveTask?.cancel()
        saveTask = Task { try? await Task.sleep(nanoseconds: 300_000_000); guard !Task.isCancelled else { return }; persistNow() }
    }
    func persistNow() {
        guard let store = sessionStore else { return }
        do {
            var saved: [SavedSource] = []
            for i in sources.indices {
                let local = titles.filter { $0.sourceID == sources[i].id }
                if !local.isEmpty { sources[i].savedTitles = local.map { t in SavedTitle(t, previous: sources[i].savedTitles.first { $0.key == t.sessionKey }) } }
                saved.append(SavedSource(url: sources[i].url, titles: sources[i].savedTitles))
            }
            try store.write(SavedSession(sources: restorePreparation ? saved : [], activeSource: activeSourceID, focusedKey: current?.sessionKey, destination: destination, jobs: jobs))
            sessionIssue = nil
        } catch { sessionIssue = "Could not save the preparation. \(error.localizedDescription)" }
    }
    func restoreSession(_ document: SavedSession) {
        guard sources.isEmpty, !scanning, !exporting else { return }
        destination = document.destination ?? destination
        jobs = document.jobs.map { var job = $0; job.restoreAfterLaunch(); return job }
        for saved in document.sources where saved.url.isFileURL {
            let url = saved.url.standardizedFileURL.resolvingSymlinksInPath()
            guard !sources.contains(where: { $0.id == url.path }) else { continue }
            sources.append(LibrarySource(id: url.path, url: url, name: url.deletingPathExtension().lastPathComponent, root: url, issue: "Restoring…", savedTitles: saved.titles))
            pendingImports.append(url)
        }
        if let id = document.activeSource, sources.contains(where: { $0.id == id }) { selectSource(id) }
        else if let first = sources.first { selectSource(first.id) }
        beginImports()
        let restoreTask = scanTask
        Task {
            await restoreTask?.value
            if let key = document.focusedKey, let title = titles.first(where: { $0.sourceID == activeSourceID && $0.sessionKey == key }) { showRaw = !title.isPlaylist && !title.isMatroska; focused = title.id }
        }
    }
    private func updateJob(_ id: UUID, _ action: (inout ExportJob) -> Void) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { action(&jobs[i]) }
    }
    func startExport() {
        guard canExport, let engine = engine else { return }
        if destination == nil { chooseDestination() }
        guard let folder = destination else { return }
        let batch = selected
        let batchJobs: [ExportJob]
        do {
            var paths = Set<String>()
            for title in batch {
                for subtitle in title.externalSubtitles where subtitle.included {
                    guard FileManager.default.isReadableFile(atPath: subtitle.url.path) else { throw KinoError("Subtitle file is no longer readable: \(subtitle.url.lastPathComponent). Remove it or add it again before exporting.") }
                }
                let name = try OutputFiles.safeName(title.outputName), output = folder.appendingPathComponent(name)
                let key = output.path.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                guard paths.insert(key).inserted else { throw KinoError("Two selected titles have the same output name. Give each title a different name.") }
                guard !FileManager.default.fileExists(atPath: output.path) else { throw KinoError("\(name) already exists. Rename the title or choose another destination.") }
            }
            let required = batch.reduce(Int64(0)) { $0 + $1.bytes }
            let attributes = try FileManager.default.attributesOfFileSystem(forPath: folder.path)
            if let free = attributes[.systemFreeSize] as? NSNumber, free.int64Value < required + 64 * 1024 * 1024 { throw KinoError("There may not be enough space in this destination. Allow approximately \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file)) for this selection, or choose another folder.") }
            batchJobs = try batch.map { ExportJob(title: $0.outputName, output: folder.appendingPathComponent(try OutputFiles.safeName($0.outputName))) }
            jobs += batchJobs
        } catch { self.error = error.localizedDescription; return }
        exporting = true; cancelling = false; showJobs = true; persistNow()
        if notifyWhenDone && notificationsEnabled { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        exportRunner = ProcessRunner(); let runner = exportRunner
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Kino is creating MKV files" as CFString, &assertion)
        exportTask = Task {
            var finishedJobs: [ExportJob] = []
            let checked = await Task.detached { () -> Bool in
                guard let result = try? ProcessRunner().run(engine.url, ["--version"], timeout: 12) else { return false }; return result.status == 0
            }.value
            for (index, title) in batch.enumerated() {
                let id = batchJobs[index].id, output = batchJobs[index].output
                if runner.isCancelled { updateJob(id) { $0.phase = .cancelled }; if let job = jobs.first(where: { $0.id == id }) { finishedJobs.append(job) }; continue }
                guard checked else { updateJob(id) { $0.phase = .failed; $0.details = "MKVToolNix is no longer available. Detect it again in Settings." }; if let job = jobs.first(where: { $0.id == id }) { finishedJobs.append(job) }; continue }
                updateJob(id) { $0.phase = .running; $0.startedAt = Date() }; persistNow()
                let result = await Task.detached { () -> Result<(Int32, String), Error> in
                    let temporary = output.deletingLastPathComponent().appendingPathComponent(".kino-\(UUID().uuidString).partial.mkv")
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    do {
                        try runner.check()
                        let r = try engine.remux(title, output: temporary, runner: runner, onLine: { line in
                            if line.hasPrefix("#GUI#progress "), let p = Double(line.dropFirst("#GUI#progress ".count).trimmingCharacters(in: CharacterSet(charactersIn: "% \r\n"))) {
                                Task { @MainActor in self.updateJob(id) { $0.recordProgress(min(0.94, p / 100 * 0.94)) } }
                            }
                        })
                        guard r.status == 0 || r.status == 1 else { throw KinoError(String(r.text.suffix(6000))) }
                        try runner.check()
                        guard DiscCatalog.bytes(temporary) > 0 else { throw KinoError("MKVToolNix did not create a file.") }
                        let info = try engine.identify(temporary, runner: runner)
                        let expected = title.tracks.filter { $0.included && ["audio", "subtitles", "video"].contains($0.type) }
                        for type in ["audio", "subtitles", "video"] {
                            let extra = type == "subtitles" ? title.externalSubtitles.filter(\.included).count : 0
                            guard info.tracks.filter({ $0.type == type }).count == expected.filter({ $0.type == type }).count + extra else { throw KinoError("Output verification failed: the \(type) track count does not match your selection.") }
                        }
                        try runner.check()
                        Task { @MainActor in self.updateJob(id) { $0.recordProgress(0.95) } }
                        try OutputFiles.commit(temporary, to: output, runner: runner, allowCopyFallback: true, progress: { saved in
                            Task { @MainActor in self.updateJob(id) { $0.recordProgress(0.95 + saved * 0.04) } }
                        })
                        return .success((r.status, r.status == 1 ? String(r.text.suffix(6000)) : ""))
                    } catch { return .failure(error) }
                }.value
                switch result {
                case .success(let (status, log)): updateJob(id) { $0.progress = 1; $0.phase = status == 1 ? .warning : .created; $0.details = log }
                case .failure(let e): updateJob(id) { $0.phase = e is CancellationError ? .cancelled : .failed; $0.details = e.localizedDescription }
                }
                if let job = jobs.first(where: { $0.id == id }) { finishedJobs.append(job) }
                persistNow()
            }
            exporting = false; cancelling = false; persistNow()
            if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
            if notifyWhenDone && notificationsEnabled {
                let content = UNMutableNotificationContent(); content.title = "Kino · Batch complete"; content.body = BatchSummary(jobs: finishedJobs).body; content.sound = .default
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            }
        }
    }
    func cancelExport() { cancelling = true; exportRunner.cancel() }
    func chooseISOSource() {
        guard canCreateISO else { return }
        let panel = NSOpenPanel(); panel.title = "Create ISO from Folder"; panel.prompt = "Choose Folder"
        panel.message = "Choose the whole disc folder, containing BDMV and CERTIFICATE. Other folders can also be archived."
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        if let source = sourceURL, (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            panel.directoryURL = source.lastPathComponent.uppercased() == "BDMV" ? source.deletingLastPathComponent() : source
        }
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            let source = try FolderISO.sourceFolder(folder)
            let save = NSSavePanel(); save.title = "Save ISO Image"; save.prompt = "Create ISO"
            save.message = "All files and subfolders will be included in a UDF 2.50 image."
            save.nameFieldStringValue = source.lastPathComponent + ".iso"; save.directoryURL = source.deletingLastPathComponent()
            save.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]; save.canCreateDirectories = true
            guard save.runModal() == .OK, let output = save.url else { return }
            createISO(from: source, to: output)
        } catch { self.error = error.localizedDescription }
    }
    func createISO(from source: URL, to output: URL) {
        guard canCreateISO else { return }
        let job = ISOJob(source: source, output: output); isoJob = job; cancellingISO = false; showISO = true
        isoRunner = ProcessRunner(); let runner = isoRunner
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Kino is creating an ISO image" as CFString, &assertion)
        isoTask = Task {
            let result = await Task.detached { () -> Result<Void, Error> in
                Result { try FolderISO.create(from: source, to: output, runner: runner) { value, status in
                    Task { @MainActor in
                        guard self.isoJob?.id == job.id, self.creatingISO else { return }
                        let next = max(self.isoJob?.progress ?? 0, value)
                        self.isoJob?.progress = next; self.isoJob?.status = status
                    }
                } }
            }.value
            switch result {
            case .success: isoJob?.phase = .created; isoJob?.progress = 1; isoJob?.status = "ISO created"
            case .failure(let failure):
                isoJob?.phase = failure is CancellationError ? .cancelled : .failed
                isoJob?.status = failure is CancellationError ? "ISO creation cancelled" : "Could not create the ISO"
                isoJob?.details = failure is CancellationError ? "" : failure.localizedDescription
            }
            cancellingISO = false
            if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
        }
    }
    func cancelISO() { guard creatingISO else { return }; cancellingISO = true; isoRunner.cancel() }
    func detectMakeMKV() { makeMKV = MakeMKVClient.discover(chosen: defaults.string(forKey: "makemkv")) }
    func chooseMakeMKV() throws {
        let panel = NSOpenPanel(); panel.title = "Choose MakeMKV or makemkvcon"; panel.prompt = "Use MakeMKV"
        panel.canChooseDirectories = true; panel.canChooseFiles = true; panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            guard MakeMKVClient.discover(chosen: url.path)?.url.path == (url.pathExtension.lowercased() == "app" ? url.appendingPathComponent("Contents/MacOS/makemkvcon").path : url.path) else { throw KinoError("Choose MakeMKV.app or its executable makemkvcon.") }
            defaults.set(url.path, forKey: "makemkv"); detectMakeMKV()
        }
    }
    func openMakeMKVApp() { if let app = makeMKV?.app { NSWorkspace.shared.open(app) } }
    func openMakeMKVPreparation(output: MakeMKVOutput? = nil) {
        guard canPrepareMakeMKV || usingMakeMKV else { return }
        detectMakeMKV()
        guard makeMKV != nil else { settingsTab = 3; showEngine = true; return }
        if !usingMakeMKV, let output = output { setMakeMKVOutput(output) }
        showMakeMKV = true
    }
    func setMakeMKVOutput(_ output: MakeMKVOutput) {
        guard !usingMakeMKV, output != makeMKVOutput else { return }
        makeMKVOutput = output
        if let input = makeMKVJob?.input { inspectMakeMKV(input) }
    }
    func setMakeMKVSourceMode(_ mode: Int) {
        guard !usingMakeMKV, mode != makeMKVSourceMode else { return }
        makeMKVSourceMode = mode; makeMKVJob = nil
    }
    func chooseMakeMKVSource() {
        guard canPrepareMakeMKV else { return }
        let panel = NSOpenPanel(); panel.title = "Open a Blu-ray with MakeMKV"; panel.prompt = "Open Source"
        panel.canChooseDirectories = true; panel.canChooseFiles = true
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                guard let self = self, self.canPrepareMakeMKV else { return }
                do { self.inspectMakeMKV(try MakeMKVInput.file(url)) } catch { self.error = error.localizedDescription }
            }
        }
    }
    func findMakeMKVDiscs() {
        guard canPrepareMakeMKV, let client = makeMKV else { return }
        findingMakeMKVDrives = true; makeMKVDriveIssue = ""; cancellingMakeMKV = false
        makeMKVRunner = ProcessRunner(); let runner = makeMKVRunner
        makeMKVTask = Task {
            let result = await Task.detached { Result { try client.drives(runner: runner) } }.value
            switch result {
            case .success(let drives): makeMKVDrives = drives; selectedMakeMKVDrive = drives.first?.id; if drives.isEmpty { makeMKVDriveIssue = "No optical drives found. Connect a Blu-ray drive and insert a disc, then try again." }
            case .failure(let failure): makeMKVDriveIssue = failure is CancellationError ? "Drive search cancelled." : failure.localizedDescription
            }
            findingMakeMKVDrives = false; cancellingMakeMKV = false
        }
    }
    func inspectSelectedMakeMKVDisc() {
        if let drive = makeMKVDrives.first(where: { $0.id == selectedMakeMKVDrive }) { inspectMakeMKV(.physical(drive)) }
    }
    func inspectMakeMKV(_ input: MakeMKVInput) {
        guard canPrepareMakeMKV, let client = makeMKV else { return }
        let job = MakeMKVJob(input: input, outputKind: makeMKVOutput); makeMKVJob = job; showMakeMKV = true; cancellingMakeMKV = false
        var folder = input.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while folder.utf8.count > 160 { folder.removeLast() }
        makeMKVFolderName = (folder.isEmpty ? "Blu-ray" : folder) + (job.outputKind == .mkv ? " - prepared" : " - decrypted") + (job.outputKind == .iso ? ".iso" : "")
        if makeMKVDestination == nil { makeMKVDestination = input.root?.deletingLastPathComponent() ?? input.url?.deletingLastPathComponent() ?? destination }
        makeMKVRunner = ProcessRunner(); let runner = makeMKVRunner
        makeMKVTask = Task {
            let result = await Task.detached { () -> Result<(MakeMKVInfo, [String]), Error> in
                Result {
                    let signature = try input.fingerprint(runner: runner)
                    let info: MakeMKVInfo
                    if job.outputKind == .mkv {
                        info = try client.inspect(input, runner: runner) { value in
                            Task { @MainActor in if self.makeMKVJob?.id == job.id && self.makeMKVJob?.phase == .scanning { self.makeMKVJob?.progress = value } }
                        }
                    } else { info = MakeMKVInfo.parse("") }
                    guard try input.fingerprint(runner: runner) == signature else { throw KinoError("The source changed while MakeMKV was opening it.") }
                    return (info, signature)
                }
            }.value
            switch result {
            case .success(let (info, signature)): makeMKVJob?.titles = info.titles; makeMKVJob?.fingerprint = signature; makeMKVJob?.phase = .ready; makeMKVJob?.progress = nil; makeMKVJob?.status = job.outputKind == .mkv ? "Choose the titles to prepare" : "Ready to create a decrypted backup"
            case .failure(let failure): finishMakeMKVFailure(failure)
            }
            cancellingMakeMKV = false
        }
    }
    func setMakeMKVTitle(_ id: Int, included: Bool) {
        guard makeMKVJob?.phase == .ready, let index = makeMKVJob?.titles.firstIndex(where: { $0.id == id }) else { return }
        makeMKVJob?.titles[index].included = included
    }
    func chooseMakeMKVDestination() {
        let panel = NSOpenPanel(); panel.title = makeMKVOutput == .mkv ? "Save Prepared MKVs To" : "Save Decrypted Backup To"; panel.prompt = "Choose Folder"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true; panel.directoryURL = makeMKVDestination
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            Task { @MainActor in self?.makeMKVDestination = panel.url }
        }
    }
    func prepareMakeMKVTitles() {
        if makeMKVJob?.outputKind != .mkv { prepareBluRayBackup(); return }
        guard canPrepareMakeMKV, let client = makeMKV, let job = makeMKVJob, job.phase == .ready, let engine = engine else { return }
        let titles = job.titles.filter(\.included); guard !titles.isEmpty else { return }
        if makeMKVDestination == nil { chooseMakeMKVDestination() }
        guard let parent = makeMKVDestination else { return }
        let output: URL
        do { output = parent.appendingPathComponent(try MakeMKVClient.folderName(makeMKVFolderName)) }
        catch { self.error = error.localizedDescription; return }
        makeMKVJob?.phase = .running; makeMKVJob?.progress = 0; makeMKVJob?.details = ""; makeMKVJob?.unexpectedStop = false; cancellingMakeMKV = false
        makeMKVRunner = ProcessRunner(); let runner = makeMKVRunner
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Kino is preparing MakeMKV titles" as CFString, &assertion)
        makeMKVTask = Task {
            let result = await Task.detached { Result { try client.extract(job.input, titles: titles, expected: job.fingerprint, output: output, engine: engine, runner: runner) { value, status in
                Task { @MainActor in
                    guard self.makeMKVJob?.id == job.id && self.makeMKVJob?.phase == .running else { return }
                    let next = max(self.makeMKVJob?.progress ?? 0, value); self.makeMKVJob?.progress = next; self.makeMKVJob?.status = status
                }
            } } }.value
            switch result {
            case .success(let outputs): makeMKVJob?.outputs = outputs; makeMKVJob?.phase = .created; makeMKVJob?.progress = 1; makeMKVJob?.status = "\(outputs.count) MKV\(outputs.count == 1 ? "" : "s") prepared"
            case .failure(let failure): finishMakeMKVFailure(failure)
            }
            cancellingMakeMKV = false
            if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
        }
    }
    func prepareBluRayBackup() {
        guard canPrepareMakeMKV, let client = makeMKV, let job = makeMKVJob, job.phase == .ready, job.outputKind != .mkv else { return }
        if makeMKVDestination == nil { chooseMakeMKVDestination() }
        guard let parent = makeMKVDestination else { return }
        let output: URL
        do { output = parent.appendingPathComponent(try MakeMKVClient.folderName(makeMKVFolderName)) }
        catch { self.error = error.localizedDescription; return }
        makeMKVJob?.phase = .running; makeMKVJob?.progress = 0; makeMKVJob?.details = ""; makeMKVJob?.unexpectedStop = false; cancellingMakeMKV = false
        makeMKVRunner = ProcessRunner(); let runner = makeMKVRunner, worker = bluRayWorker
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Kino is creating a decrypted Blu-ray backup" as CFString, &assertion)
        makeMKVTask = Task {
            let result = await Task.detached { Result { try BluRayBackup.create(job.input, kind: job.outputKind, expected: job.fingerprint, to: output, client: client, worker: worker, runner: runner) { value, text in
                Task { @MainActor in
                    guard self.makeMKVJob?.id == job.id, self.makeMKVJob?.phase == .running else { return }
                    self.makeMKVJob?.progress = max(self.makeMKVJob?.progress ?? 0, value); self.makeMKVJob?.status = text
                }
            } } }.value
            switch result {
            case .success:
                makeMKVJob?.outputs = [output]; makeMKVJob?.phase = .created; makeMKVJob?.progress = 1
                makeMKVJob?.status = job.outputKind == .iso ? "Decrypted ISO created" : "Decrypted folder created"
            case .failure(let failure): finishMakeMKVFailure(failure)
            }
            cancellingMakeMKV = false
            if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
        }
    }
    private func finishMakeMKVFailure(_ failure: Error) {
        makeMKVJob?.phase = failure is CancellationError ? .cancelled : .failed
        makeMKVJob?.unexpectedStop = (failure as? MakeMKVFailure)?.unexpectedStop == true
        makeMKVJob?.status = failure is CancellationError ? "Preparation cancelled" : (makeMKVJob?.unexpectedStop == true ? "MakeMKV stopped unexpectedly" : "Could not prepare this source")
        makeMKVJob?.details = failure is CancellationError ? "" : failure.localizedDescription
    }
    func cancelMakeMKV() { guard usingMakeMKV else { return }; cancellingMakeMKV = true; makeMKVRunner.cancel() }
    func openPreparedMakeMKVs() { guard let job = makeMKVJob, job.phase == .created else { return }; showMakeMKV = false; addSources(job.outputs) }
    func openMakeMKVSourceInKino() {
        guard canPrepareMakeMKV, let job = makeMKVJob, job.phase == .failed, let source = job.directSource else { return }
        showMakeMKV = false
        addSources([source])
    }
    func detectBDInfo() { bdInfo = BDInfoClient.discover(chosen: defaults.string(forKey: "bdinfo")) }
    func useIncludedBDInfo() {
        guard !analysingBDInfo && !analysingMediaInfo else { return }
        defaults.removeObject(forKey: "bdinfo"); bdInfoIssue = nil; detectBDInfo()
    }
    var canInstallMKVToolNix: Bool { canCreateISO && !checkingEngine && engine == nil && homebrew != nil }
    func installMKVToolNix() {
        guard canInstallMKVToolNix, let brew = homebrew else { return }
        installingMKVToolNix = true; installIssue = nil; installLog = ""; installStatus = "Installing MKVToolNix…"
        installTask = Task {
            let result = await Task.detached { Result { try HomebrewInstaller(url: brew).install(runner: ProcessRunner()) } }.value
            switch result {
            case .success(let installed):
                defaults.set(installed.0.url.path, forKey: "engine")
                engine = installed.0; engineIssue = ""; installLog = installed.1; installStatus = "MKVToolNix installed"
            case .failure(let error): installIssue = error.localizedDescription; installLog = error.localizedDescription; installStatus = "Installation failed"
            }
            installingMKVToolNix = false; installTask = nil
        }
    }
    func chooseBDInfo() {
        guard !analysingBDInfo && !analysingMediaInfo else { return }
        let panel = NSOpenPanel(); panel.title = "Choose the bdinfo-rs Executable"; panel.prompt = "Use bdinfo-rs"
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            guard let client = BDInfoClient.discover(chosen: url.path), client.url == url else { bdInfoIssue = "Choose the executable native macOS bdinfo-rs file."; return }
            defaults.set(url.path, forKey: "bdinfo"); bdInfo = client; bdInfoIssue = nil
        }
    }
    func openBDInfo() {
        guard canOpenBDInfo, let source = activeSource else { return }
        bdInfoReport = nil; bdInfoIssue = nil; bdInfoStatus = ""
        bdInfoSourceName = source.name
        bdInfoPlaylist = current.flatMap { $0.isPlaylist ? $0.url.lastPathComponent : nil }
        bdInfoWholeDisc = bdInfoPlaylist == nil
        do { bdInfoInput = try BDInfoInput.resolve(source.url) }
        catch { bdInfoInput = nil; bdInfoIssue = error.localizedDescription }
        detectBDInfo(); showBDInfo = true
    }
    func startBDInfo() {
        guard canRunBDInfo, let input = bdInfoInput, let client = bdInfo else { return }
        bdInfoReport = nil; bdInfoIssue = nil; bdInfoStatus = "Reading Blu-ray…"
        analysingBDInfo = true; cancellingBDInfo = false
        bdInfoRunner = ProcessRunner(); let runner = bdInfoRunner, playlist = bdInfoWholeDisc ? nil : bdInfoPlaylist
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Kino is analysing a Blu-ray with BDInfo" as CFString, &assertion)
        bdInfoTask = Task {
            let result = await Task.detached { Result {
                let available = try BDInfoInput.resolve(input.url)
                return try client.scan(available, playlist: playlist, runner: runner, onLine: { line in
                    let status = String(line.prefix(160))
                    Task { @MainActor in if self.analysingBDInfo && !self.cancellingBDInfo && self.bdInfoRunner === runner { self.bdInfoStatus = status } }
                })
            } }.value
            switch result {
            case .success(let report): bdInfoReport = report; bdInfoStatus = report.hasWarnings ? "Report contains BDInfo warnings" : "Report ready"
            case .failure(let failure):
                bdInfoStatus = failure is CancellationError ? "Analysis cancelled" : "BDInfo could not analyse this source"
                if !(failure is CancellationError) { bdInfoIssue = failure.localizedDescription }
            }
            analysingBDInfo = false; cancellingBDInfo = false; bdInfoTask = nil
            if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
        }
    }
    func cancelBDInfo() { guard analysingBDInfo else { return }; cancellingBDInfo = true; bdInfoStatus = "Stopping BDInfo…"; bdInfoRunner.cancel() }
    func copyBDInfoReport() {
        guard let report = bdInfoReport else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(report.text, forType: .string)
    }
    func saveBDInfoReport() {
        guard let report = bdInfoReport, !analysingBDInfo && !analysingMediaInfo else { return }
        let panel = NSSavePanel(); panel.title = "Save BDInfo Report"; panel.allowedContentTypes = [.plainText]
        var name = bdInfoSourceName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while name.utf8.count > 180 { name.removeLast() }
        panel.nameFieldStringValue = "BDInfo - " + name + ".txt"
        guard panel.runModal() == .OK, let output = panel.url else { return }
        let temporary = output.deletingLastPathComponent().appendingPathComponent(".kino-report-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            try Data(report.text.utf8).write(to: temporary, options: .withoutOverwriting)
            try OutputFiles.commit(temporary, to: output, allowCopyFallback: true)
        } catch { bdInfoIssue = error.localizedDescription }
    }
    func cleanup() async {
        cleaningUp = true
        defer { cleaningUp = false }
        // Package managers may be updating their own database. Let Homebrew finish.
        await installTask?.value
        persistNow(); saveTask?.cancel(); sourceRequest = UUID(); pendingImports = []
        readTask?.cancel(); readRunner.cancel(); scanRunner.cancel(); exportRunner.cancel(); previewTask?.cancel(); previewRunner.cancel()
        isoRunner.cancel()
        makeMKVRunner.cancel()
        bdInfoRunner.cancel()
        mediaInfoRunner.cancel()
        subtitleTask?.cancel(); subtitleRunner.cancel(); chapterTask?.cancel(); chapterRunner.cancel()
        await bdInfoTask?.value
        await mediaInfoTask?.value
        await releaseTask?.value; await scanTask?.value; await readTask?.value; await exportTask?.value; await isoTask?.value; await makeMKVTask?.value; await previewTask?.value; await subtitleTask?.value; await chapterTask?.value
        persistNow()
        let mounts = pendingMounts + sources.compactMap(\.mount)
        await Task.detached { for mount in mounts { try? DiskImages.detach(mount) } }.value
    }
}
