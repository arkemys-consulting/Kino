import AppKit
import SwiftUI

struct PublicAppRelease {
    let release: KinoRelease
    let notes: String
    static let apiURL = URL(string: "https://api.github.com/repos/\(KinoUpdater.repository)/releases/latest")!
    static func decode(_ data: Data) throws -> Self {
        struct Metadata: Decodable {
            let tag_name: String
            let draft: Bool
            let prerelease: Bool
            let body: String?
            let assets: [KinoRelease.Asset]
        }
        guard data.count <= 1024 * 1024 else { throw KinoError("The update response is too large.") }
        let metadata = try JSONDecoder().decode(Metadata.self, from: data)
        let release = KinoRelease(tagName: metadata.tag_name, isDraft: metadata.draft, isPrerelease: metadata.prerelease, assets: metadata.assets)
        let name = try release.zipName
        let archive = try release.asset(named: name)
        let checksum = try release.asset(named: name + ".sha256")
        guard archive.size > 0, archive.size <= 512 * 1024 * 1024, checksum.size > 0, checksum.size <= 4096 else {
            throw KinoError("The update assets have invalid sizes.")
        }
        guard let digest = archive.digest, digest.hasPrefix("sha256:"), digest.count == 71,
              digest.dropFirst(7).allSatisfy({ $0.isHexDigit }) else { throw KinoError("The release is missing its SHA-256 digest.") }
        return .init(release: release, notes: String((metadata.body ?? "").prefix(16_000)))
    }
    func assetURL(_ name: String) throws -> URL {
        _ = try release.asset(named: name)
        let zipName = try release.zipName
        guard name == zipName || name == zipName + ".sha256" else { throw KinoError("Unexpected update asset.") }
        return URL(string: "https://github.com/\(KinoUpdater.repository)/releases/download/\(release.tagName)/\(name)")!
    }
}

@MainActor final class AppUpdateController: ObservableObject {
    static let shared = AppUpdateController()
    @Published var automatic: Bool { didSet { defaults.set(automatic, forKey: "automaticallyCheckForUpdates") } }
    @Published var isPresented = false
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var issue: String?
    @Published private(set) var available: PublicAppRelease?
    let currentVersion: String
    private let defaults: UserDefaults
    private let network: UpdateNetwork
    private var task: Task<Void, Never>?
    init(defaults: UserDefaults = .standard, session: URLSession? = nil, currentVersion: String? = nil, fallback: URL = URL(fileURLWithPath: "/usr/bin/curl")) {
        self.defaults = defaults
        self.currentVersion = currentVersion ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0")
        automatic = defaults.object(forKey: "automaticallyCheckForUpdates") as? Bool ?? true
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 300
        self.network = UpdateNetwork(session: session ?? URLSession(configuration: configuration), curl: fallback)
    }
    func checkAutomatically(now: Date = Date()) {
        guard automatic, now.timeIntervalSince1970 - defaults.double(forKey: "lastAppUpdateCheck") >= 24 * 60 * 60 else { return }
        defaults.set(now.timeIntervalSince1970, forKey: "lastAppUpdateCheck")
        check(manual: false)
    }
    func check(manual: Bool = true) {
        if manual { isPresented = true; NSApp?.activate(ignoringOtherApps: true) }
        guard !busy else { return }
        busy = true; issue = nil; status = "Checking for updates…"; available = nil
        task = Task {
            defer { busy = false; task = nil }
            do {
                var request = URLRequest(url: PublicAppRelease.apiURL)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.setValue("Kino/\(currentVersion)", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await network.data(for: request)
                try Task.checkCancellation()
                guard let response = response as? HTTPURLResponse else { throw KinoError("GitHub returned an invalid response.") }
                if response.statusCode == 404 { status = "No public release is available yet."; return }
                guard response.statusCode == 200 else { throw KinoError("GitHub could not check for updates (HTTP \(response.statusCode)). Try again later.") }
                let candidate = try PublicAppRelease.decode(data)
                if try candidate.release.version > KinoVersion(currentVersion) {
                    available = candidate; status = "Kino \(try candidate.release.version) is available."
                    isPresented = true
                } else { status = "Kino \(currentVersion) is up to date." }
            } catch is CancellationError { status = "Update cancelled." }
            catch { if Task.isCancelled { status = "Update cancelled." } else { issue = error.localizedDescription; status = "Could not check for updates." } }
        }
    }
    func cancel() { task?.cancel() }
    func stopForQuit() async { let pending = task; pending?.cancel(); await pending?.value }
    func install() {
        guard !busy, let candidate = available else { return }
        busy = true; issue = nil; status = "Downloading update…"
        task = Task {
            let fm = FileManager.default
            let workspace = fm.temporaryDirectory.appendingPathComponent("kino-app-update-\(UUID().uuidString)")
            var handedOff = false
            defer {
                if !handedOff { try? fm.removeItem(at: workspace) }
                busy = false; task = nil
            }
            do {
                try fm.createDirectory(at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                let name = try candidate.release.zipName
                for file in [name, name + ".sha256"] {
                    let destination = workspace.appendingPathComponent(file)
                    let asset = try candidate.release.asset(named: file)
                    let response = try await network.download(from: candidate.assetURL(file), to: destination, maximum: asset.size)
                    try Task.checkCancellation()
                    guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                          try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) == asset.size else { throw KinoError("The update download is incomplete.") }
                }
                status = "Verifying update…"
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try KinoUpdater.verifyDownload(zip: workspace.appendingPathComponent(name), checksum: workspace.appendingPathComponent(name + ".sha256"), asset: candidate.release.asset(named: name))
                    let unpacked = workspace.appendingPathComponent("unpacked")
                    let result = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", workspace.appendingPathComponent(name).path, unpacked.path], timeout: 120)
                    guard result.status == 0 else { throw KinoError("The update archive could not be opened.") }
                    let app = unpacked.appendingPathComponent("Kino.app")
                    try KinoUpdater.verifyBundle(app, expected: candidate.release.version)
                    return app
                }.value
                try Task.checkCancellation()
                let target = Bundle.main.bundleURL
                _ = try KinoUpdater.info(target)
                guard fm.isWritableFile(atPath: target.deletingLastPathComponent().path) else { throw KinoError("Move Kino to a writable Applications folder before updating.") }
                let helper = Process()
                helper.executableURL = prepared.appendingPathComponent("Contents/MacOS/maj-kino")
                helper.arguments = ["--install-app-update", prepared.path, target.path]
                helper.standardOutput = FileHandle.nullDevice; helper.standardError = FileHandle.nullDevice
                // Dismiss the sheet before the helper requests normal termination.
                isPresented = false
                try await Task.sleep(nanoseconds: 300_000_000)
                try Task.checkCancellation()
                try helper.run()
                handedOff = true; status = "Restarting Kino…"
            } catch is CancellationError { status = "Update cancelled." }
            catch { if Task.isCancelled { status = "Update cancelled." } else { issue = error.localizedDescription; status = "Could not install the update." }; isPresented = true }
        }
    }
}

struct AppUpdateView: View {
    @ObservedObject var updates: AppUpdateController
    var working: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.app").font(.system(size: 32)).foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 4) {
                    Text(updates.available == nil ? "Kino Updates" : "A new version of Kino is available").font(.title2.bold())
                    if updates.available == nil || updates.busy { Text(updates.status).foregroundStyle(.secondary) }
                }
            }
            if let release = updates.available {
                Text("Installed: \(updates.currentVersion) · Available: \((try? release.release.version.description) ?? "")").font(.callout).foregroundStyle(.secondary)
                if !release.notes.isEmpty { ScrollView { Text(release.notes).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 180) }
            }
            if updates.busy { ProgressView().controlSize(.small) }
            if let issue = updates.issue { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
            if working && updates.available != nil { Text("Finish the current operation before installing the update.").foregroundStyle(.secondary) }
            HStack {
                if updates.busy { Button("Cancel") { updates.cancel() } }
                else { Button(updates.available == nil ? "Done" : "Later") { updates.isPresented = false }.keyboardShortcut(.cancelAction) }
                Spacer()
                if updates.available != nil {
                    Button("Install and Relaunch") { updates.install() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(updates.busy || working)
                } else if !updates.busy { Button("Check Again") { updates.check() } }
            }
        }.padding(24).frame(width: 480).fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(updates.busy)
    }
}
