import Foundation
import AppKit

@main struct NativeUpdaterTests {
    static func main() throws {
        let app = URL(fileURLWithPath: CommandLine.arguments[1])
        func running() -> [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: KinoUpdater.identifier).filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier } }
        guard running().isEmpty else {
            throw KinoError("Kino is already running; native test leaves it untouched.")
        }
        let effects = KinoUpdateCommand.effects
        defer { try? effects.quit() }
        try effects.launch(app)
        guard let first = running().first, first.executableURL?.lastPathComponent == "Kino" else { throw KinoError("Native launch did not create a Kino GUI process distinct from the updater.") }
        let firstPID = first.processIdentifier
            guard first.bundleURL?.standardizedFileURL.path == app.standardizedFileURL.path else { throw KinoError("Unexpected Kino app launched.") }
        print("PASS: NSWorkspace launches the exact Kino bundle")
        try effects.quit()
        guard running().isEmpty else { throw KinoError("Normal quit did not finish.") }
        print("PASS: NSRunningApplication quits Kino normally")
        try effects.launch(app)
        guard let restarted = running().first, restarted.processIdentifier != firstPID else { throw KinoError("Relaunch did not create a new process.") }
        print("PASS: Relaunch creates a fresh Kino process")
        try effects.quit()
        print("3 native lifecycle checks passed; test app closed.")
        if CommandLine.arguments.count > 2 {
            let root = URL(fileURLWithPath: CommandLine.arguments[2]), fm = FileManager.default
            try fm.createDirectory(at: root.appendingPathComponent("Applications/Apps"), withIntermediateDirectories: true)
            let paths = UpdaterPaths(app: root.appendingPathComponent("Applications/Kino.app"), home: root.appendingPathComponent("home"), legacyApp: root.appendingPathComponent("Applications/Apps/Kino.app"))
            try fm.copyItem(at: app, to: paths.legacyApp!)
            var info = try KinoUpdater.info(paths.legacyApp!)
            info["CFBundleShortVersionString"] = "1.2.2"
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: paths.legacyApp!.appendingPathComponent("Contents/Info.plist"))
            let signed = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", paths.legacyApp!.path])
            guard signed.status == 0 else { throw KinoError(signed.text) }
            try effects.launch(paths.legacyApp!)
            let legacyPID = running().first!.processIdentifier
            try KinoUpdater.install(app, at: paths, effects: effects)
            guard !fm.fileExists(atPath: paths.legacyApp!.path), let migrated = running().first,
                  migrated.processIdentifier != legacyPID, migrated.bundleURL?.standardizedFileURL.path == paths.app.standardizedFileURL.path,
                  migrated.isFinishedLaunching else { throw KinoError("Native migration did not relaunch at the isolated Applications root.") }
            print("PASS: Real migration normally quits the legacy Apps process, launches a fresh process at root, and then retires legacy")
            try effects.quit()

            // Both old locations exist: a failed new GUI launch must restore both,
            // the command and a running process at the previous root location.
            try fm.copyItem(at: paths.app, to: paths.legacyApp!)
            let commandHash = try KinoUpdater.sha256(paths.command)
            var injected = false
            let failing = UpdateEffects(quit: effects.quit, launch: { path in
                try effects.launch(path)
                if !injected { injected = true; throw KinoError("Simulated error after real new GUI launch") }
            })
            do { try KinoUpdater.install(app, at: paths, effects: failing); throw KinoError("Expected simulated launch failure") }
            catch {
                guard injected, running().first?.bundleURL?.standardizedFileURL.path == paths.app.standardizedFileURL.path,
                      fm.fileExists(atPath: paths.legacyApp!.path), try KinoUpdater.sha256(paths.command) == commandHash else { throw error }
            }
            print("PASS: Real launch-failure rollback closes the new process, restores both apps/command, and relaunches the previous path")
            try effects.quit()
            print("2 native migration/rollback checks passed; isolated apps closed.")
        }
    }
}
