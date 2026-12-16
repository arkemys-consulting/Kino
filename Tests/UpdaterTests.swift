import Foundation
import Darwin

@main struct UpdaterTests {
    static var count = 0
    static func expect(_ value: @autoclosure () throws -> Bool, _ text: String) throws {
        guard try value() else { throw KinoError("FAIL: " + text) }
        count += 1; print("PASS: " + text)
    }
    static func rejected(_ text: String, _ work: () throws -> Void) throws {
        do { try work() } catch { count += 1; print("PASS: " + text); return }
        throw KinoError("FAIL (accepted): " + text)
    }
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]), source = URL(fileURLWithPath: CommandLine.arguments[2])
        let fm = FileManager.default, runner = ProcessRunner()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let updateWorkspace = fm.temporaryDirectory.appendingPathComponent("kino-app-update-\(UUID().uuidString)")
        try fm.createDirectory(at: updateWorkspace.appendingPathComponent("unpacked"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: updateWorkspace) }
        try expect(try KinoUpdater.appUpdateWorkspace(for: updateWorkspace.appendingPathComponent("unpacked/Kino.app")).path == updateWorkspace.path, "App helper accepts only its unique temporary workspace")
        for bad in [root.appendingPathComponent("Kino.app"), updateWorkspace.appendingPathComponent("Kino.app"), updateWorkspace.appendingPathComponent("unpacked/Other.app")] {
            try rejected("App helper rejects an unrelated cleanup path") { _ = try KinoUpdater.appUpdateWorkspace(for: bad) }
        }
        let redirected = fm.temporaryDirectory.appendingPathComponent("kino-app-update-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: redirected, withDestinationURL: updateWorkspace)
        defer { try? fm.removeItem(at: redirected) }
        try rejected("App helper refuses a symbolic-link workspace") { _ = try KinoUpdater.appUpdateWorkspace(for: redirected.appendingPathComponent("unpacked/Kino.app")) }
        let current = try KinoUpdater.version(source)
        try KinoUpdater.verifyBundle(source)
        try expect(try KinoVersion("1.10.0") > KinoVersion("1.9.9"), "Semantic version comparison is numeric")
        for value in ["v1.2.0", "1.2", "1.02.0", "١.2.0", "1.2.0-beta", "99999999999.0.0"] {
            try rejected("Invalid release version rejected: \(value)") { _ = try KinoVersion(value) }
        }
        let metadata = Data("{\"tagName\":\"v1.2.0\",\"isDraft\":false,\"isPrerelease\":false,\"assets\":[],\"future\":true}".utf8)
        let release = try JSONDecoder().decode(KinoRelease.self, from: metadata)
        try expect(try release.version == KinoVersion("1.2.0"), "GitHub metadata tolerates additive fields")
        try expect(try release.zipName == "Kino-1.2.0-arm64.zip", "The updater requests the Apple Silicon release archive")
        try rejected("Missing archive fails clearly") { _ = try release.asset(named: "missing.zip") }
        let incomplete = root.appendingPathComponent("incomplete.app")
        try fm.copyItem(at: source, to: incomplete)
        try fm.removeItem(at: incomplete.appendingPathComponent("Contents/Helpers/bdinfo-rs"))
        let resigned = try runner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", incomplete.path])
        guard resigned.status == 0 else { throw KinoError(resigned.text) }
        try rejected("A signed new app missing its included analyzer cannot be installed") { try KinoUpdater.verifyBundle(incomplete) }
        let noWorker = root.appendingPathComponent("no-worker.app")
        try fm.copyItem(at: source, to: noWorker)
        try fm.removeItem(at: noWorker.appendingPathComponent("Contents/Helpers/kino-bluray"))
        let workerSignature = try runner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", noWorker.path])
        guard workerSignature.status == 0 else { throw KinoError(workerSignature.text) }
        try rejected("A signed new app missing its Blu-ray worker cannot be installed") { try KinoUpdater.verifyBundle(noWorker) }
        let noMediaInfo = root.appendingPathComponent("no-mediainfo.app")
        try fm.copyItem(at: source, to: noMediaInfo)
        try fm.removeItem(at: noMediaInfo.appendingPathComponent("Contents/Helpers/mediainfo"))
        let mediaSignature = try runner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", noMediaInfo.path])
        guard mediaSignature.status == 0 else { throw KinoError(mediaSignature.text) }
        try rejected("A signed new app missing MediaInfo cannot be installed") { try KinoUpdater.verifyBundle(noMediaInfo) }
        let zip = root.appendingPathComponent("Kino-test.zip"), sum = root.appendingPathComponent("Kino-test.zip.sha256")
        try Data("archive bytes".utf8).write(to: zip)
        let size = try zip.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        let hash = try KinoUpdater.sha256(zip)
        try Data("\(hash)  Kino-test.zip\n".utf8).write(to: sum)
        let asset = KinoRelease.Asset(name: zip.lastPathComponent, size: Int64(size), digest: "sha256:" + hash)
        try KinoUpdater.verifyDownload(zip: zip, checksum: sum, asset: asset)
        try expect(true, "Checksum, GitHub digest and asset size all agree")
        try Data("altered bytes".utf8).write(to: zip)
        try rejected("Corrupted download is rejected before installation") { try KinoUpdater.verifyDownload(zip: zip, checksum: sum, asset: asset) }
        try Data("archive bytes".utf8).write(to: zip)
        try Data("\(hash)  ../../another-file\n".utf8).write(to: sum)
        try rejected("Checksum cannot select another path") { try KinoUpdater.verifyDownload(zip: zip, checksum: sum, asset: asset) }

        func paths(_ name: String) throws -> UpdaterPaths {
            let folder = root.appendingPathComponent(name)
            let app = folder.appendingPathComponent("Applications/Kino.app")
            try fm.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
            return .init(app: app, home: folder.appendingPathComponent("home"))
        }
        func oldInstall(_ p: UpdaterPaths, version: String = "1.1.0") throws {
            try fm.createDirectory(at: p.app.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: p.app)
            let file = p.app.appendingPathComponent("Contents/Info.plist")
            var info = try KinoUpdater.info(p.app)
            info["CFBundleShortVersionString"] = version
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: file)
            let signed = try runner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", p.app.path])
            guard signed.status == 0 else { throw KinoError(signed.text) }
            try fm.createDirectory(at: p.command.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: p.command)
            let helper = try runner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", "--identifier", KinoUpdater.helperIdentifier, p.command.path])
            guard helper.status == 0 else { throw KinoError(helper.text) }
        }
        final class Events { var quits = 0; var launches = 0 }
        try expect(UpdaterPaths.standard.app.path == "/Applications/Kino.app" && UpdaterPaths.standard.legacyApp?.path == "/Applications/Apps/Kino.app", "Default installation is Applications root with Apps as the legacy location")
        let fresh = try paths("fresh"), events = Events()
        let effects = UpdateEffects(quit: { events.quits += 1 }, launch: { _ in events.launches += 1 })
        try KinoUpdater.install(source, at: fresh, effects: effects)
        try expect(try KinoUpdater.version(fresh.app) == current, "First installation writes the intended app")
        try KinoUpdater.verifyHelper(fresh.command)
        try expect(events.quits == 1 && events.launches == 1, "Install performs a normal quit and launch")
        let helperVersion = try runner.run(fresh.command, ["--version"])
        try expect(helperVersion.status == 0 && helperVersion.text.contains(current.description), "Installed command matches the app release")
        let helperHelp = try runner.run(fresh.command, ["--help"])
        try expect(helperHelp.status == 0 && helperHelp.text.contains("/Applications/Kino.app") && !helperHelp.text.contains("/Applications/Apps/"), "Refreshed standalone command advertises the root destination")
        try KinoUpdater.install(fresh.app, at: fresh, effects: effects)
        try expect(events.quits == 2 && events.launches == 2, "Already-current install relaunches and refreshes the command")

        let upgrade = try paths("upgrade")
        try oldInstall(upgrade)
        try KinoUpdater.install(source, at: upgrade, effects: effects)
        try expect(try KinoUpdater.version(upgrade.app) == current, "Existing Kino is replaced by the new release")
        try expect(try KinoUpdater.sha256(upgrade.command) == KinoUpdater.sha256(source.appendingPathComponent("Contents/MacOS/maj-kino")), "Command updates itself atomically with the app")

        let rollback = try paths("rollback")
        try oldInstall(rollback)
        let oldHelper = try KinoUpdater.sha256(rollback.command)
        let failures = Events()
        let failing = UpdateEffects(quit: { failures.quits += 1 }, launch: { _ in
            failures.launches += 1
            if failures.launches == 1 { throw KinoError("Simulated launch failure") }
        })
        try rejected("Launch failure aborts the update") { try KinoUpdater.install(source, at: rollback, effects: failing) }
        try expect(try KinoUpdater.version(rollback.app) == KinoVersion("1.1.0"), "Launch failure restores the previous app")
        try expect(try KinoUpdater.sha256(rollback.command) == oldHelper, "Launch failure restores the previous command")
        try expect(failures.launches == 2, "The restored app is relaunched")
        try expect(try fm.contentsOfDirectory(atPath: rollback.app.deletingLastPathComponent().path) == ["Kino.app"], "Completed rollback cleans its staging directory")

        let cancelled = try paths("quit-cancelled")
        try oldInstall(cancelled)
        let cancelledHash = try KinoUpdater.sha256(cancelled.command)
        let stopCancelled = UpdateEffects(quit: { throw KinoError("User kept working") }, launch: { _ in throw KinoError("Should not launch") })
        try rejected("Refusing to quit keeps the existing installation") { try KinoUpdater.install(source, at: cancelled, effects: stopCancelled) }
        try expect(try KinoUpdater.version(cancelled.app) == KinoVersion("1.1.0") && KinoUpdater.sha256(cancelled.command) == cancelledHash, "Quit cancellation changes neither app nor command")

        let collision = try paths("other-command")
        try fm.createDirectory(at: collision.command.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("unrelated command".utf8).write(to: collision.command)
        try rejected("Unrelated maj-kino file is preserved") { try KinoUpdater.install(source, at: collision, effects: effects) }
        try expect(try String(contentsOf: collision.command, encoding: .utf8) == "unrelated command" && !fm.fileExists(atPath: collision.app.path), "Command collision leaves unrelated data intact")

        let newer = try paths("newer")
        try oldInstall(newer, version: "99.0.0")
        try rejected("Updater never downgrades an installed app") { try KinoUpdater.install(source, at: newer, effects: effects) }

        let tampered = root.appendingPathComponent("tampered.app")
        try fm.copyItem(at: source, to: tampered)
        var brokenInfo = try KinoUpdater.info(tampered)
        brokenInfo["CFBundleVersion"] = "999"
        try PropertyListSerialization.data(fromPropertyList: brokenInfo, format: .xml, options: 0).write(to: tampered.appendingPathComponent("Contents/Info.plist"))
        let untouched = try paths("tampered-source"), previousQuits = events.quits
        try rejected("Modified app signature is rejected before quitting Kino") { try KinoUpdater.install(tampered, at: untouched, effects: effects) }
        try expect(events.quits == previousQuits && !fm.fileExists(atPath: untouched.app.path), "Invalid app leaves installation and running app untouched")

        let locked = try paths("locked")
        let lockDir = locked.home.appendingPathComponent("Library/Application Support/Kino")
        try fm.createDirectory(at: lockDir, withIntermediateDirectories: true)
        let fd = lockDir.appendingPathComponent("update.lock").withUnsafeFileSystemRepresentation { Darwin.open($0!, O_CREAT | O_RDWR, 0o600) }
        guard fd >= 0 else { throw KinoError("Test lock failed") }
        flock(fd, LOCK_EX | LOCK_NB)
        try rejected("Concurrent update is rejected") { try KinoUpdater.install(source, at: locked, effects: effects) }
        flock(fd, LOCK_UN); close(fd)

        func migrationPaths(_ name: String) throws -> UpdaterPaths {
            let folder = root.appendingPathComponent(name), applications = folder.appendingPathComponent("Applications")
            try fm.createDirectory(at: applications, withIntermediateDirectories: true)
            return .init(app: applications.appendingPathComponent("Kino.app"), home: folder.appendingPathComponent("home"), legacyApp: applications.appendingPathComponent("Apps/Kino.app"))
        }
        func legacyInstall(_ p: UpdaterPaths, version: String = "1.1.0") throws {
            try oldInstall(.init(app: p.legacyApp!, home: p.home), version: version)
        }
        let migration = try migrationPaths("migration")
        try legacyInstall(migration)
        let previousMigrationHelper = try KinoUpdater.sha256(migration.command)
        var checkedLegacyBeforeSuccess = false
        try KinoUpdater.install(source, at: migration, effects: .init(quit: {}, launch: { path in
            checkedLegacyBeforeSuccess = try path == migration.app && fm.fileExists(atPath: migration.legacyApp!.path)
                && KinoUpdater.sha256(migration.command) == KinoUpdater.sha256(source.appendingPathComponent("Contents/MacOS/maj-kino"))
        }))
        try expect(checkedLegacyBeforeSuccess, "Legacy Apps copy remains intact while the root copy launches with the new standalone command")
        try expect(try KinoUpdater.version(migration.app) == current && !fm.fileExists(atPath: migration.legacyApp!.path), "Successful migration installs at root and retires only the verified legacy Kino")
        try expect(try KinoUpdater.sha256(migration.command) != previousMigrationHelper, "Migration replaces the previous independent updater instead of leaving it at the old target")

        let migrationFailure = try migrationPaths("migration-launch-failure")
        try legacyInstall(migrationFailure)
        let migrationCommandHash = try KinoUpdater.sha256(migrationFailure.command)
        var launchPaths = [URL]()
        try rejected("Migration launch failure aborts safely") {
            try KinoUpdater.install(source, at: migrationFailure, effects: .init(quit: {}, launch: { path in
                launchPaths.append(path)
                if path == migrationFailure.app { throw KinoError("Simulated migrated app launch failure") }
            }))
        }
        try expect(try KinoUpdater.version(migrationFailure.legacyApp!) == KinoVersion("1.1.0") && !fm.fileExists(atPath: migrationFailure.app.path), "Migration rollback keeps the old Apps app and removes the failed root copy")
        try expect(try KinoUpdater.sha256(migrationFailure.command) == migrationCommandHash && launchPaths.last == migrationFailure.legacyApp, "Migration rollback restores the command and relaunches the original path")

        let migrationRefused = try migrationPaths("migration-quit-refused")
        try legacyInstall(migrationRefused)
        try rejected("Refusing to quit cancels migration") { try KinoUpdater.install(source, at: migrationRefused, effects: stopCancelled) }
        try expect(try KinoUpdater.version(migrationRefused.legacyApp!) == KinoVersion("1.1.0") && !fm.fileExists(atPath: migrationRefused.app.path), "A refused migration keeps the legacy app untouched")

        let selfMigration = try migrationPaths("self-migration")
        try legacyInstall(selfMigration, version: current.description)
        try KinoUpdater.install(selfMigration.legacyApp!, at: selfMigration, effects: effects)
        try expect(try KinoUpdater.version(selfMigration.app) == current && !fm.fileExists(atPath: selfMigration.legacyApp!.path), "A helper embedded in the legacy source can migrate its own bundle")

        let twoLocations = try migrationPaths("two-existing-locations")
        try oldInstall(twoLocations, version: "1.2.0")
        // Preserve the same old helper; install the second app without touching the command.
        try fm.createDirectory(at: twoLocations.legacyApp!.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: twoLocations.app, to: twoLocations.legacyApp!)
        let twoFailed = UpdateEffects(quit: {}, launch: { path in if try KinoUpdater.version(path) == current { throw KinoError("Simulated failure with both locations") } })
        try rejected("Failure with two existing locations restores both") { try KinoUpdater.install(source, at: twoLocations, effects: twoFailed) }
        try expect(try KinoUpdater.version(twoLocations.app) == KinoVersion("1.2.0") && KinoUpdater.version(twoLocations.legacyApp!) == KinoVersion("1.2.0"), "Rollback never removes either previous location")

        let newerLegacy = try migrationPaths("newer-legacy")
        try legacyInstall(newerLegacy, version: "99.0.0")
        try rejected("Migration cannot downgrade a newer legacy installation") { try KinoUpdater.install(source, at: newerLegacy, effects: effects) }

        let changedLegacy = try migrationPaths("changed-legacy")
        try legacyInstall(changedLegacy)
        let changedEffects = UpdateEffects(quit: {}, launch: { path in
            if path == changedLegacy.app {
                let file = changedLegacy.legacyApp!.appendingPathComponent("Contents/Info.plist")
                var value = try KinoUpdater.info(changedLegacy.legacyApp!)
                value["CFBundleShortVersionString"] = "99.0.0"
                try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(to: file)
                let signed = try runner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", changedLegacy.legacyApp!.path])
                guard signed.status == 0 else { throw KinoError(signed.text) }
            }
        })
        try rejected("A legacy app changed during launch is preserved") { try KinoUpdater.install(source, at: changedLegacy, effects: changedEffects) }
        try expect(try KinoUpdater.version(changedLegacy.legacyApp!) == KinoVersion("99.0.0") && !fm.fileExists(atPath: changedLegacy.app.path), "Concurrent legacy changes cause rollback without overwriting the changed app")

        let symlinkParent = try paths("symlink-parent")
        let elsewhere = root.appendingPathComponent("elsewhere")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.removeItem(at: symlinkParent.app.deletingLastPathComponent())
        try fm.createSymbolicLink(at: symlinkParent.app.deletingLastPathComponent(), withDestinationURL: elsewhere)
        try rejected("Applications cannot redirect installation through a symlink") { try KinoUpdater.install(source, at: symlinkParent, effects: effects) }
        try expect(try fm.contentsOfDirectory(atPath: elsewhere.path).isEmpty, "Rejected destination leaves unrelated folders intact")

        let legacySymlink = try migrationPaths("symlink-legacy-parent")
        let retained = try paths("retained-elsewhere")
        try oldInstall(retained)
        try fm.createSymbolicLink(at: legacySymlink.legacyApp!.deletingLastPathComponent(), withDestinationURL: retained.app.deletingLastPathComponent())
        let beforeSymlinkQuits = events.quits, retainedHelper = try KinoUpdater.sha256(retained.command)
        try rejected("A symlinked legacy Apps folder cannot redirect migration") { try KinoUpdater.install(source, at: legacySymlink, effects: effects) }
        try expect(try KinoUpdater.version(retained.app) == KinoVersion("1.1.0") && KinoUpdater.sha256(retained.command) == retainedHelper && events.quits == beforeSymlinkQuits && !fm.fileExists(atPath: legacySymlink.app.path), "Redirected legacy app and command remain untouched without quitting Kino")

        let appOnly = try paths("app-only-popup")
        try KinoUpdater.install(source, at: appOnly, effects: effects, installCommandIfMissing: false)
        try expect(try KinoUpdater.version(appOnly.app) == current && !fm.fileExists(atPath: appOnly.command.path), "Popup updates the app without installing an unwanted terminal command")
        try expect(!fm.fileExists(atPath: appOnly.home.appendingPathComponent(".zshrc").path), "Popup never changes shell configuration")
        try fm.removeItem(at: appOnly.app)
        try oldInstall(appOnly)
        try KinoUpdater.install(source, at: appOnly, effects: effects, installCommandIfMissing: false)
        try expect(try KinoUpdater.sha256(appOnly.command) == KinoUpdater.sha256(source.appendingPathComponent("Contents/MacOS/maj-kino")), "Popup refreshes an already installed updater command")

        let rc = fresh.home.appendingPathComponent(".zshrc")
        let originalRC = "# user settings\nexport EXISTING_SETTING=kept\n"
        try Data(originalRC.utf8).write(to: rc)
        try KinoUpdater.configureShell(home: fresh.home)
        let first = try Data(contentsOf: rc)
        try KinoUpdater.configureShell(home: fresh.home)
        try expect(try Data(contentsOf: rc) == first && String(decoding: first, as: UTF8.self).hasPrefix(originalRC), "Shell setup is idempotent and preserves existing settings")
        let syntax = try runner.run(URL(fileURLWithPath: "/bin/zsh"), ["-n", rc.path])
        try expect(syntax.status == 0, "PATH block is valid zsh syntax")
        // Only the test rc is sourced; user shell configuration and HOME are unchanged.
        let zsh = try runner.run(URL(fileURLWithPath: "/bin/zsh"), ["-f", "-c", "source \"$1\"; print -r -- \"$PATH\"", "test", rc.path])
        let bin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
        try expect(zsh.status == 0 && zsh.text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").contains(Substring(bin)), "New terminals receive the command directory in PATH")
        print("\(count) updater checks passed")
    }
}
