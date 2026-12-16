import Foundation
import CryptoKit
import Darwin

@main struct ISOTests {
    static var count = 0
    final class Observation: @unchecked Sendable {
        var values: [Double] = []
        var fired = false
    }
    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw KinoError("FAIL: " + message) }
        count += 1; print("PASS: " + message); fflush(stdout)
    }
    static func rejects(_ message: String, _ action: () throws -> Void) throws {
        var rejected = false
        do { try action() } catch { rejected = true }
        try expect(rejected, message)
    }
    static func noWorkspaces(_ root: URL) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).allSatisfy { !$0.hasPrefix(".kino-iso-") }
    }
    static func imageMounts(_ root: URL) throws -> [String] {
        func physical(_ path: String) -> String {
            guard let resolved = realpath(path, nil) else { return path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        let info = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/hdiutil"), ["info", "-plist"])
        let document = try PropertyListSerialization.propertyList(from: info.out, format: nil) as! [String: Any]
        let prefix = physical(root.path) + "/"
        return (document["images"] as? [[String: Any]] ?? []).compactMap { $0["image-path"] as? String }.filter { physical($0).hasPrefix(prefix) }
    }
    static func main() throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("ISO Checks", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { if (try? imageMounts(root).isEmpty) == true { try? fm.removeItem(at: root) } }
        let source = root.appendingPathComponent("Disc [fr] é $NAME", isDirectory: true)
        try fm.copyItem(at: base.appendingPathComponent("Test Disc"), to: source)
        try fm.createDirectory(at: source.appendingPathComponent("CERTIFICATE/BACKUP"), withIntermediateDirectories: true)
        try fm.createDirectory(at: source.appendingPathComponent("Empty Folder"), withIntermediateDirectories: true)
        try Data("certificate bytes".utf8).write(to: source.appendingPathComponent("CERTIFICATE/id.bdmv"))
        try Data("hidden contents".utf8).write(to: source.appendingPathComponent(".keep"))
        try Data((0..<32768).map { UInt8($0 % 251) }).write(to: source.appendingPathComponent("Extra é $DATA.bin"))
        let original = try FolderISO.snapshot(source, runner: ProcessRunner())
        let alias = root.appendingPathComponent("Disc Alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: source)
        try expect(try FolderISO.snapshot(alias, runner: ProcessRunner()) == original, "Source-root aliases produce the same relative paths and identities as the canonical folder")
        try rejects("A destination inside the source is rejected even through a source-root alias") {
            _ = try FolderISO.plan(alias, output: source.appendingPathComponent("recursive-alias.iso"), runner: ProcessRunner())
        }
        try fm.removeItem(at: alias)
        let originals = try Dictionary(uniqueKeysWithValues: original.filter { !$0.directory }.map { ($0.path, try Data(contentsOf: source.appendingPathComponent($0.path))) })
        let output = root.appendingPathComponent("Disc Export.iso"), progress = Observation()
        try FolderISO.create(from: source, to: output, runner: ProcessRunner()) { value, _ in progress.values.append(value) }
        try expect(try FolderISO.revision(output) == 0x0250, "Folder export writes a raw UDF 2.50 image, not a renamed DMG")
        let mounted = try DiskImages.attach(output, runner: ProcessRunner())
        do {
            let contents = try FolderISO.snapshot(mounted.volume, runner: ProcessRunner())
            try expect(contents.map(\.path) == original.map(\.path), "ISO preserves BDMV, CERTIFICATE, extras, hidden files and empty directories at the root")
            try expect(originals.allSatisfy { (try? Data(contentsOf: mounted.volume.appendingPathComponent($0.key))) == $0.value }, "Every exported file is byte-identical to its source, including literal Unicode and dollar-sign names")
            let catalog = try DiscCatalog.read(mounted.volume, runner: ProcessRunner())
            let feature = catalog.titles.first { $0.isPlaylist }!
            let info = try Engine.discover(chosen: nil).identify(feature.url, runner: ProcessRunner())
            try expect(info.tracks.contains { $0.type == "video" }, "A newly created ISO can be imported and its Blu-ray playlist identified by MKVToolNix")
            try DiskImages.detach(mounted)
        } catch { try? DiskImages.detach(mounted); throw error }
        try expect(progress.values.allSatisfy { $0 >= 0 && $0 <= 1 } && zip(progress.values, progress.values.dropFirst()).allSatisfy { $0 <= $1 }, "ISO copy and verification report finite, monotonic progress")
        try expect(try FolderISO.snapshot(source, runner: ProcessRunner()) == original && originals.allSatisfy { (try? Data(contentsOf: source.appendingPathComponent($0.key))) == $0.value }, "Creating an ISO preserves source contents, identities and modification times")
        try expect(noWorkspaces(root) && (try imageMounts(root)).isEmpty, "Successful creation releases its mounts and removes its temporary image workspace")

        try rejects("An existing ISO is preserved instead of being overwritten") {
            try FolderISO.create(from: source, to: output, runner: ProcessRunner()) { _, _ in }
        }
        try rejects("An ISO destination inside its source folder is rejected before copying") {
            _ = try FolderISO.plan(source, output: source.appendingPathComponent("recursive.iso"), runner: ProcessRunner())
        }
        try rejects("Selecting BDMV alone asks for its parent, so CERTIFICATE cannot be silently omitted") {
            _ = try FolderISO.sourceFolder(source.appendingPathComponent("BDMV"))
        }
        try rejects("A regular file cannot be mistaken for a source folder") { _ = try FolderISO.sourceFolder(output) }
        try rejects("An output with a non-ISO extension is rejected") {
            _ = try FolderISO.plan(source, output: root.appendingPathComponent("wrong.mkv"), runner: ProcessRunner())
        }
        let link = source.appendingPathComponent("outside-link")
        try fm.createSymbolicLink(at: link, withDestinationURL: output)
        try rejects("Symbolic links cannot copy data from outside the chosen folder") { _ = try FolderISO.plan(source, output: root.appendingPathComponent("links.iso"), runner: ProcessRunner()) }
        try fm.removeItem(at: link)

        for stage in ["Copying ", "Verifying "] {
            let runner = ProcessRunner(), observed = Observation(), cancelled = root.appendingPathComponent(stage.hasPrefix("Copy") ? "cancel-copy.iso" : "cancel-verify.iso")
            var didCancel = false
            do {
                try FolderISO.create(from: source, to: cancelled, runner: runner) { _, status in
                    if !observed.fired && status.hasPrefix(stage) && status != "Verifying ISO files…" { observed.fired = true; runner.cancel() }
                }
            } catch is CancellationError { didCancel = true }
            try expect(observed.fired && didCancel && !fm.fileExists(atPath: cancelled.path), "Cancellation during \(stage.lowercased())never publishes a partial ISO")
            try expect(noWorkspaces(root) && (try imageMounts(root)).isEmpty, "Cancellation during \(stage.lowercased())releases only the task's mounts and temporary files")
        }
        let cancelledRunner = ProcessRunner(); cancelledRunner.cancel()
        try rejects("Cancellation before preparation creates no output") {
            try FolderISO.create(from: source, to: root.appendingPathComponent("early-cancel.iso"), runner: cancelledRunner) { _, _ in }
        }

        let collision = root.appendingPathComponent("collision.iso"), collisionState = Observation(), sentinel = Data("KEEP THE EXISTING FILE".utf8)
        try rejects("A destination appearing at the final save cannot be replaced") {
            try FolderISO.create(from: source, to: collision, runner: ProcessRunner()) { _, status in
                if status == "Saving ISO…" { do { try sentinel.write(to: collision, options: .withoutOverwriting); collisionState.fired = true } catch {} }
            }
        }
        try expect(collisionState.fired && (try Data(contentsOf: collision)) == sentinel, "The output collision keeps the other file byte-identical")

        let changed = source.appendingPathComponent("z-changing.bin"), changedState = Observation()
        try Data("original".utf8).write(to: changed)
        let changedOutput = root.appendingPathComponent("changed-source.iso")
        try rejects("A source file changed during the operation prevents publication") {
            try FolderISO.create(from: source, to: changedOutput, runner: ProcessRunner()) { _, status in
                if !changedState.fired && status.hasPrefix("Copying ") { changedState.fired = true; try? Data("changed source contents".utf8).write(to: changed) }
            }
        }
        try expect(changedState.fired && !fm.fileExists(atPath: changedOutput.path), "A changed source leaves no misleading finished ISO")
        try fm.removeItem(at: changed)

        let corruption = root.appendingPathComponent("corrupt.iso"), corruptState = Observation()
        let marker = Data("KINO_ISO_VERIFICATION_SENTINEL_20261120".utf8)
        try (marker + Data(repeating: 0x4B, count: 16384)).write(to: source.appendingPathComponent("Verification.bin"))
        try rejects("Independent read-only verification rejects a corrupted ISO payload") {
            try FolderISO.create(from: source, to: corruption, runner: ProcessRunner()) { _, status in
                guard status == "Verifying ISO files…" else { return }
                do {
                    let workspace = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix(".kino-iso-") }!
                    let image = workspace.appendingPathComponent("image.partial.iso"), bytes = try Data(contentsOf: image)
                    if let range = bytes.range(of: marker) {
                        let handle = try FileHandle(forWritingTo: image); defer { try? handle.close() }
                        try handle.seek(toOffset: UInt64(range.lowerBound)); try handle.write(contentsOf: Data([0])); corruptState.fired = true
                    }
                } catch {}
            }
        }
        try expect(corruptState.fired && !fm.fileExists(atPath: corruption.path), "A corrupted image is never saved as a completed ISO")

        let largeSource = root.appendingPathComponent("Large Files", isDirectory: true)
        try fm.createDirectory(at: largeSource, withIntermediateDirectories: true)
        let large = largeSource.appendingPathComponent("larger-than-4GiB.m2ts"), largeSize: UInt64 = 4 * 1024 * 1024 * 1024 + 4096, offset: UInt64 = 4 * 1024 * 1024 * 1024 + 128
        fm.createFile(atPath: large.path, contents: nil)
        let file = try FileHandle(forWritingTo: large)
        try file.truncate(atOffset: largeSize); try file.seek(toOffset: offset); try file.write(contentsOf: marker); try file.close()
        let largeISO = root.appendingPathComponent("Large.iso")
        try FolderISO.create(from: largeSource, to: largeISO, runner: ProcessRunner()) { _, _ in }
        let largeMount = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/hdiutil"), ["attach", "-readonly", "-nobrowse", "-noautoopen", "-plist", largeISO.path])
        let document = try PropertyListSerialization.propertyList(from: largeMount.out, format: nil) as! [String: Any]
        let entity = (document["system-entities"] as! [[String: Any]]).first { $0["mount-point"] != nil }!
        let largeMounted = MountedImage(device: entity["dev-entry"] as! String, volume: URL(fileURLWithPath: entity["mount-point"] as! String))
        do {
            let target = largeMounted.volume.appendingPathComponent(large.lastPathComponent)
            try expect(DiscCatalog.bytes(target) == Int64(largeSize), "UDF export preserves files larger than 4 GiB without a 32-bit size limit")
            let handle = try FileHandle(forReadingFrom: target); defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            try expect(try handle.read(upToCount: marker.count) == marker, "Data beyond the 4 GiB boundary survives export and read-only remount")
            try handle.close(); try DiskImages.detach(largeMounted)
        } catch { try? DiskImages.detach(largeMounted); throw error }
        try expect(noWorkspaces(root) && (try imageMounts(root)).isEmpty, "All ISO success, cancellation, collision and corruption cases leave no task mount behind")
        print("\(count) folder-to-ISO checks passed")
    }
}
