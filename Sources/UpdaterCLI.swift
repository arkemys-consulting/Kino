import Foundation
import AppKit

#if !KINO_UPDATER_TESTING
@main
#endif
struct KinoUpdateCommand {
    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data(("maj-kino : " + error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
    static var effects: UpdateEffects {
        UpdateEffects(quit: {
            // An updater launched from inside Kino.app must never terminate itself.
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: KinoUpdater.identifier).filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            guard !apps.isEmpty else { return }
            print("Fermeture de Kino… Une opération en cours peut demander votre confirmation dans l’app.")
            fflush(stdout)
            for app in apps where !app.isTerminated {
                guard app.terminate() else { throw KinoError("Kino n’a pas accepté de se fermer. Terminez votre opération puis relancez maj-kino.") }
            }
            let deadline = Date().addingTimeInterval(45)
            while apps.contains(where: { !$0.isTerminated }) && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
            guard apps.allSatisfy(\.isTerminated) else { throw KinoError("Kino est encore ouvert. Mise à jour annulée ; l’app installée est conservée.") }
        }, launch: { app in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = true
            var result: Result<NSRunningApplication, Error>?
            NSWorkspace.shared.openApplication(at: app, configuration: configuration) { running, error in
                if let error = error { result = .failure(error) }
                else if let running = running { result = .success(running) }
                else { result = .failure(KinoError("Le système n’a pas lancé Kino.")) }
            }
            let deadline = Date().addingTimeInterval(20)
            while result == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
            guard let result = result else { throw KinoError("Kino n’a pas répondu à la demande de lancement.") }
            let running = try result.get()
            while !running.isFinishedLaunching && !running.isTerminated && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
            guard !running.isTerminated, running.isFinishedLaunching,
                  running.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  running.bundleURL?.standardizedFileURL.path == app.standardizedFileURL.path,
                  running.executableURL?.lastPathComponent == "Kino" else {
                throw KinoError("Le nouveau processus Kino n’a pas terminé son lancement au bon emplacement (PID \(running.processIdentifier), terminé : \(running.isTerminated), prêt : \(running.isFinishedLaunching), chemin : \(running.bundleURL?.path ?? "inconnu"), attendu : \(app.path)).")
            }
        })
    }
    static func ghURL() throws -> URL {
        let paths = ["/opt/homebrew/bin/gh", "/opt/local/bin/gh"] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map { String($0) + "/gh" }
        guard let found = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw KinoError("Installez une fois GitHub CLI avec « brew install gh », puis connectez-vous avec « gh auth login --hostname github.com » pour utiliser GitHub CLI.")
        }
        return URL(fileURLWithPath: found)
    }
    static func latest(using gh: URL) throws -> KinoRelease {
        let r = try ProcessRunner().run(gh, ["release", "view", "--repo", KinoUpdater.repository, "--json", "tagName,isDraft,isPrerelease,assets"], timeout: 60)
        guard r.status == 0 else { throw KinoError("Accès à la release GitHub impossible. Vérifiez « gh auth login --hostname github.com » et l’accès au dépôt \(KinoUpdater.repository). \(r.text)") }
        let release = try JSONDecoder().decode(KinoRelease.self, from: r.out)
        _ = try release.version
        return release
    }
    static func run() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let paths = UpdaterPaths.standard
        if args == ["--version"] { print("maj-kino \(KinoBuild.version)"); return }
        if args == ["--help"] || args == ["-h"] {
            print("maj-kino : met à jour /Applications/Kino.app depuis la dernière release GitHub publique et relance Kino.\nmaj-kino --check : affiche la dernière version sans rien modifier.\nmaj-kino --version : version de cette commande.")
            return
        }
        if args.count == 3 && args[0] == "--install-app-update" {
            let source = URL(fileURLWithPath: args[1]).standardizedFileURL
            let workspace = try KinoUpdater.appUpdateWorkspace(for: source)
            defer { try? FileManager.default.removeItem(at: workspace) }
            do {
                let target = URL(fileURLWithPath: args[2]).standardizedFileURL
                _ = try KinoUpdater.info(target)
                try KinoUpdater.install(source, at: .init(app: target, home: paths.home), effects: effects, installCommandIfMissing: false)
            } catch {
                let app = NSApplication.shared
                app.setActivationPolicy(.accessory); app.activate(ignoringOtherApps: true)
                let alert = NSAlert(); alert.messageText = "Kino could not be updated"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "OK"); alert.runModal()
                throw error
            }
            return
        }
        if args.count == 2 && args[0] == "--install-from" {
            let source = URL(fileURLWithPath: args[1]).standardizedFileURL
            print("Installation de Kino \(try KinoUpdater.version(source)) et de maj-kino…")
            try KinoUpdater.verifyBundle(source)
            try KinoUpdater.configureShell(home: paths.home)
            try KinoUpdater.install(source, at: paths, effects: effects)
            print("Kino est installé dans Applications et lancé.\nLa commande maj-kino est installée dans ~/.local/bin. Rouvrez Terminal pour l’utiliser.")
            if (try? ghURL()) == nil { print("Pour télécharger les prochaines mises à jour avec GitHub CLI : brew install gh, puis gh auth login --hostname github.com.") }
            return
        }
        guard args.isEmpty || args == ["--check"] else { throw KinoError("Option inconnue. Utilisez maj-kino --help.") }
        let gh = try ghURL()
        print("Recherche de la dernière version de Kino…"); fflush(stdout)
        let release = try latest(using: gh), version = try release.version
        if args == ["--check"] {
            let installed = ([paths.app] + [paths.legacyApp].compactMap { $0 }).compactMap { try? KinoUpdater.version($0) }.max().map(String.init(describing:)) ?? "non installé"
            print("Dernière release : \(version) · installé : \(installed)")
            return
        }
        let installed = try ([paths.app] + [paths.legacyApp].compactMap { $0 })
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .map { (url: $0, version: try KinoUpdater.version($0)) }.max { $0.version < $1.version }
        if let installed = installed, installed.version >= version {
            try KinoUpdater.install(installed.url, at: paths, effects: effects)
            print("Kino \(try KinoUpdater.version(paths.app)) est déjà à jour et a été relancé.")
            return
        }
        let zipName = try release.zipName
        let asset = try release.asset(named: zipName)
        _ = try release.asset(named: zipName + ".sha256")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("kino-download-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        print("Téléchargement de Kino \(version)…"); fflush(stdout)
        let download = try ProcessRunner().run(gh, ["release", "download", release.tagName, "--repo", KinoUpdater.repository, "--pattern", zipName, "--pattern", zipName + ".sha256", "--dir", temp.path], timeout: 180)
        guard download.status == 0 else { throw KinoError("Le téléchargement a échoué. Kino n’a pas été modifié. \(download.text)") }
        let zip = temp.appendingPathComponent(zipName)
        try KinoUpdater.verifyDownload(zip: zip, checksum: temp.appendingPathComponent(zipName + ".sha256"), asset: asset)
        let unpacked = temp.appendingPathComponent("unpacked")
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: false)
        let extraction = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", zip.path, unpacked.path], timeout: 60)
        guard extraction.status == 0 else { throw KinoError("L’archive ne peut pas être ouverte. Kino n’a pas été modifié.") }
        let source = unpacked.appendingPathComponent("Kino.app")
        try KinoUpdater.verifyBundle(source, expected: version)
        try KinoUpdater.install(source, at: paths, effects: effects)
        print("Kino \(version) est installé dans Applications et relancé.")
    }
}
