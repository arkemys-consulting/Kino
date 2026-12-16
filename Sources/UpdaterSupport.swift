import Foundation
import CryptoKit
import Darwin

struct KinoVersion: Comparable, CustomStringConvertible {
    let parts: [Int]
    init(_ value: String) throws {
        let fields = value.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3, fields.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              fields.allSatisfy({ $0.count < 10 }), fields.allSatisfy({ $0.count == 1 || $0.first != "0" }) else {
            throw KinoError("Numéro de version invalide : \(value)")
        }
        parts = fields.map { Int($0)! }
    }
    var description: String { parts.map(String.init).joined(separator: ".") }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

struct KinoRelease: Decodable {
    struct Asset: Decodable { let name: String; let size: Int64; let digest: String? }
    let tagName: String
    let isDraft: Bool
    let isPrerelease: Bool
    let assets: [Asset]
    var version: KinoVersion {
        get throws {
            guard tagName.hasPrefix("v"), !isDraft, !isPrerelease else { throw KinoError("La release GitHub n’est pas une version stable.") }
            return try KinoVersion(String(tagName.dropFirst()))
        }
    }
    var zipName: String { get throws { "Kino-\(try version)-arm64.zip" } }
    func asset(named name: String) throws -> Asset {
        let matches = assets.filter { $0.name == name }
        guard matches.count == 1 else { throw KinoError("La release \(tagName) ne contient pas \(name).") }
        return matches[0]
    }
}

struct UpdaterPaths {
    let app: URL
    let home: URL
    var legacyApp: URL? = nil
    var command: URL { home.appendingPathComponent(".local/bin/maj-kino") }
    static var standard: Self {
        .init(app: URL(fileURLWithPath: "/Applications/Kino.app"), home: FileManager.default.homeDirectoryForCurrentUser,
              legacyApp: URL(fileURLWithPath: "/Applications/Apps/Kino.app"))
    }
}

struct UpdateEffects {
    let quit: () throws -> Void
    let launch: (URL) throws -> Void
}

enum KinoUpdater {
    static let repository = "arkemys-consulting/Kino"
    static let identifier = "fr.arkemys.kino"
    static let helperIdentifier = "fr.arkemys.kino.updater"
    static let fm = FileManager.default

    static func appUpdateWorkspace(for source: URL) throws -> URL {
        let source = source.standardizedFileURL
        let workspace = source.deletingLastPathComponent().deletingLastPathComponent()
        let prefix = "kino-app-update-"
        guard source.lastPathComponent == "Kino.app", source.deletingLastPathComponent().lastPathComponent == "unpacked",
              workspace.lastPathComponent.hasPrefix(prefix), UUID(uuidString: String(workspace.lastPathComponent.dropFirst(prefix.count))) != nil,
              workspace.deletingLastPathComponent().resolvingSymlinksInPath() == fm.temporaryDirectory.resolvingSymlinksInPath(),
              (try workspace.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw KinoError("Invalid app-update workspace.") }
        return workspace
    }

    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty { hash.update(data: bytes) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    static func verifyDownload(zip: URL, checksum: URL, asset: KinoRelease.Asset) throws {
        let values = try String(contentsOf: checksum, encoding: .utf8).split(whereSeparator: \.isWhitespace)
        guard values.count == 2, values[1] == zip.lastPathComponent,
              values[0].count == 64, values[0].allSatisfy({ $0.isHexDigit }),
              (try zip.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) == asset.size else {
            throw KinoError("Le fichier de contrôle ou la taille du téléchargement est invalide. Kino n’a pas été modifié.")
        }
        let actual = try sha256(zip)
        guard actual == values[0].lowercased(), asset.digest == nil || asset.digest == "sha256:" + actual else {
            throw KinoError("La vérification SHA-256 du téléchargement a échoué. Kino n’a pas été modifié.")
        }
    }
    static func info(_ app: URL) throws -> [String: Any] {
        guard let value = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any],
              value["CFBundleIdentifier"] as? String == identifier,
              value["CFBundleExecutable"] as? String == "Kino" else {
            throw KinoError("Cette app n’est pas Kino. Aucun remplacement effectué.")
        }
        return value
    }
    static func version(_ app: URL) throws -> KinoVersion {
        guard let raw = try info(app)["CFBundleShortVersionString"] as? String else { throw KinoError("Version absente de Kino.app.") }
        return try KinoVersion(raw)
    }
    static func verifyBundle(_ app: URL, expected: KinoVersion? = nil, requireHelper: Bool = true) throws {
        let found = try version(app)
        guard expected == nil || expected == found else { throw KinoError("La version de l’app téléchargée ne correspond pas à la release.") }
        guard (try? app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { throw KinoError("Kino.app doit être un dossier d’application, pas un lien symbolique.") }
        let result = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--verify", "--deep", "--strict", app.path], timeout: 30)
        guard result.status == 0 else { throw KinoError("La signature de Kino est invalide. \(result.text)") }
        if found >= (try KinoVersion("1.13.0")) {
            for file in ["MacOS/Kino", "MacOS/maj-kino", "Helpers/bdinfo-rs"] {
                let architecture = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/lipo"), ["-archs", app.appendingPathComponent("Contents/" + file).path], timeout: 10)
                guard architecture.status == 0, architecture.text.trimmingCharacters(in: .whitespacesAndNewlines) == "arm64" else { throw KinoError("Kino nécessite une app Apple Silicon ARM64 complète.") }
            }
        }
        if found >= (try KinoVersion("1.14.0")) {
            for name in ["kino-bluray", "mediainfo"] {
                let worker = app.appendingPathComponent("Contents/Helpers/" + name)
                let architecture = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/lipo"), ["-archs", worker.path], timeout: 10)
                guard fm.isExecutableFile(atPath: worker.path), architecture.status == 0,
                      architecture.text.trimmingCharacters(in: .whitespacesAndNewlines) == "arm64" else { throw KinoError("Un moteur Apple Silicon manque dans cette app Kino : \(name).") }
            }
        }
        if requireHelper { try verifyHelper(app.appendingPathComponent("Contents/MacOS/maj-kino")) }
    }
    static func verifyHelper(_ helper: URL) throws {
        guard fm.isExecutableFile(atPath: helper.path) else { throw KinoError("La commande maj-kino manque dans cette version de Kino.") }
        let runner = ProcessRunner()
        let check = try runner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--verify", "--strict", helper.path], timeout: 15)
        let metadata = try runner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--display", "--verbose=2", helper.path], timeout: 15)
        guard check.status == 0, metadata.status == 0, metadata.text.components(separatedBy: .newlines).contains("Identifier=" + helperIdentifier) else {
            throw KinoError("Une autre commande occupe \(helper.path). Elle a été conservée.")
        }
    }
    static func rename(_ source: URL, to destination: URL, flags: UInt32 = 0) throws {
        let result = source.withUnsafeFileSystemRepresentation { s in
            destination.withUnsafeFileSystemRepresentation { d in renamex_np(s!, d!, flags) }
        }
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Installation impossible : \(String(cString: strerror(errno)))"]) }
    }

    /// Verified files are prepared first. The app swap and the command replacement are atomic.
    /// If launch fails, restore both app and command; retain backups if rollback itself fails.
    static func install(_ source: URL, at paths: UpdaterPaths, effects: UpdateEffects, installCommandIfMissing: Bool = true) throws {
        let lockFolder = paths.home.appendingPathComponent("Library/Application Support/Kino")
        try fm.createDirectory(at: lockFolder, withIntermediateDirectories: true)
        let descriptor = lockFolder.appendingPathComponent("update.lock").withUnsafeFileSystemRepresentation { Darwin.open($0!, O_CREAT | O_RDWR, 0o600) }
        guard descriptor >= 0 else { throw KinoError("Impossible de créer le verrou de mise à jour.") }
        defer { flock(descriptor, LOCK_UN); close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw KinoError("Une autre mise à jour de Kino est déjà en cours.") }
        try verifyBundle(source)
        let exists = fm.fileExists(atPath: paths.app.path)
        if exists {
            try verifyBundle(paths.app, requireHelper: false)
            guard try version(source) >= version(paths.app) else { throw KinoError("Une version plus récente est déjà installée. Aucun retour en arrière effectué.") }
        }
        let legacy = paths.legacyApp.flatMap { $0.standardizedFileURL.path != paths.app.standardizedFileURL.path && fm.fileExists(atPath: $0.path) ? $0 : nil }
        if let legacy = legacy {
            guard (try legacy.deletingLastPathComponent().resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
                throw KinoError("Le dossier de l’ancienne app ne doit pas être un lien symbolique. Aucune migration effectuée.")
            }
            try verifyBundle(legacy, requireHelper: false)
            guard try version(source) >= version(legacy) else { throw KinoError("Une version plus récente existe déjà dans Applications. Aucun retour en arrière effectué.") }
        }
        let legacySnapshot = try legacy.map { try sha256($0.appendingPathComponent("Contents/Info.plist")) + sha256($0.appendingPathComponent("Contents/MacOS/Kino")) }
        let hadCommand = fm.fileExists(atPath: paths.command.path)
        let manageCommand = hadCommand || installCommandIfMissing
        if hadCommand { try verifyHelper(paths.command) }
        let parent = paths.app.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            guard fm.isWritableFile(atPath: parent.deletingLastPathComponent().path) else { throw KinoError("Le dossier Applications n’est pas modifiable par ce compte.") }
            try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        }
        guard (try parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).isDirectory == true,
              (try parent.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw KinoError("Le dossier de destination doit être un vrai dossier Applications.") }
        guard fm.isWritableFile(atPath: parent.path) else { throw KinoError("Le dossier \(parent.path) n’est pas modifiable par ce compte. Installez Kino avec Finder, puis réessayez.") }
        if manageCommand { try fm.createDirectory(at: paths.command.deletingLastPathComponent(), withIntermediateDirectories: true) }
        let staging = parent.appendingPathComponent(".kino-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        let prepared = staging.appendingPathComponent("Kino.app")
        let legacyBackup = staging.appendingPathComponent("Legacy-Kino.app")
        let helperNew = paths.command.deletingLastPathComponent().appendingPathComponent(".maj-kino-new-\(UUID().uuidString)")
        let helperBackup = paths.command.deletingLastPathComponent().appendingPathComponent(".maj-kino-old-\(UUID().uuidString)")
        var appChanged = false, commandChanged = false, launchAttempted = false, keepBackups = false, stopped = false
        defer {
            if !keepBackups { try? fm.removeItem(at: staging); try? fm.removeItem(at: helperBackup) }
            try? fm.removeItem(at: helperNew)
        }
        do {
            try fm.copyItem(at: source, to: prepared)
            try verifyBundle(prepared)
            if manageCommand {
                try fm.copyItem(at: prepared.appendingPathComponent("Contents/MacOS/maj-kino"), to: helperNew)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperNew.path)
            }
            if hadCommand { try fm.copyItem(at: paths.command, to: helperBackup) }
            try effects.quit(); stopped = true
            try rename(prepared, to: paths.app, flags: exists ? UInt32(RENAME_SWAP) : UInt32(RENAME_EXCL))
            appChanged = true
            if manageCommand { try rename(helperNew, to: paths.command); commandChanged = true }
            launchAttempted = true
            try effects.launch(paths.app)
            try verifyBundle(paths.app, expected: version(source))
            // Keep the old location intact until the new signed app has launched.
            if let legacy = legacy {
                try verifyBundle(legacy, requireHelper: false)
                guard try sha256(legacy.appendingPathComponent("Contents/Info.plist")) + sha256(legacy.appendingPathComponent("Contents/MacOS/Kino")) == legacySnapshot else { throw KinoError("L’ancienne app a changé pendant la migration. Elle est conservée.") }
                try rename(legacy, to: legacyBackup, flags: UInt32(RENAME_EXCL))
            }
        } catch {
            let original = error
            do {
                if launchAttempted { try effects.quit() }
                if appChanged {
                    if exists { try rename(prepared, to: paths.app, flags: UInt32(RENAME_SWAP)) }
                    else { try rename(paths.app, to: prepared, flags: UInt32(RENAME_EXCL)) }
                }
                if commandChanged {
                    if hadCommand { try rename(helperBackup, to: paths.command) }
                    else { try fm.removeItem(at: paths.command) }
                }
            } catch {
                keepBackups = true
                throw KinoError("La mise à jour a échoué et la restauration n’est pas complète. Sauvegardes conservées : \(staging.path) et \(helperBackup.path). \(error.localizedDescription)")
            }
            if stopped {
                if exists { try? effects.launch(paths.app) }
                else if let legacy = legacy { try? effects.launch(legacy) }
            }
            throw original
        }
    }

    static func configureShell(home: URL) throws {
        let marker = "# Kino — commande maj-kino"
        let block = "\n\(marker)\ncase \":$PATH:\" in\n  *\":$HOME/.local/bin:\"*) ;;\n  *) export PATH=\"$HOME/.local/bin:$PATH\" ;;\nesac\n"
        for filename in [".zprofile", ".zshrc"] {
            let file = home.appendingPathComponent(filename)
            if let data = try? Data(contentsOf: file), String(decoding: data, as: UTF8.self).contains(marker) { continue }
            if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil) }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd(); try handle.write(contentsOf: Data(block.utf8))
        }
    }
}
