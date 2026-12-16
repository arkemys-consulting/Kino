import Foundation
import Darwin
import CryptoKit

@main struct OutputFilesTests {
    static var count = 0
    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw KinoError("FAIL: " + message) }
        count += 1; print("PASS: " + message)
    }
    static func rejected(_ message: String, _ body: () throws -> Void) throws {
        do { try body() } catch { count += 1; print("PASS: " + message); return }
        throw KinoError("FAIL (accepted): " + message)
    }
    static func main() {
        do { try run() }
        catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
    }
    static func run() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]), fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let payload = Data((0..<(2 * 1024 * 1024 + 31)).map { UInt8($0 % 251) })
        func fixture(_ name: String) throws -> (URL, URL) {
            let dir = root.appendingPathComponent(name)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            let source = dir.appendingPathComponent(".kino-test.partial.mkv"), target = dir.appendingPathComponent("Film é — Высшее $title.mkv")
            try payload.write(to: source)
            return (source, target)
        }
        func matches(_ file: URL) throws -> Bool { SHA256.hash(data: try Data(contentsOf: file)) == SHA256.hash(data: payload) }
        var copy = OutputFiles.PublicationOperations()
        copy.renameExclusive = { _, _ in ENOTSUP }
        copy.hardLink = { _, _ in ENOTSUP }

        let native = try fixture("native")
        try OutputFiles.commit(native.0, to: native.1)
        try expect(try matches(native.1) && !fm.fileExists(atPath: native.0.path), "Native exclusive rename publishes byte-identical data")

        let linked = try fixture("hard-link")
        var link = OutputFiles.PublicationOperations()
        link.renameExclusive = { _, _ in ENOTSUP }
        try OutputFiles.commit(linked.0, to: linked.1, operations: link)
        try expect(try matches(linked.1) && !fm.fileExists(atPath: linked.0.path), "Unsupported rename falls back to atomic hard-link publication")

        let smb = try fixture("smb-copy")
        var values = [Double]()
        try OutputFiles.commit(smb.0, to: smb.1, allowCopyFallback: true, progress: { values.append($0) }, operations: copy)
        try expect(try matches(smb.1) && !fm.fileExists(atPath: smb.0.path), "Unsupported rename and hard links use an exclusive byte-identical copy")
        try expect(values.count >= 3 && values == values.sorted() && values.last == 1, "Compatibility copy reports bounded increasing progress")

        let disabled = try fixture("copy-disabled")
        try rejected("ISO/directory callers do not silently enable non-atomic copying") { try OutputFiles.commit(disabled.0, to: disabled.1, operations: copy) }
        try expect(try matches(disabled.0) && !fm.fileExists(atPath: disabled.1.path), "Disabled compatibility copy leaves the prepared source intact")

        for kind in ["file", "directory", "symlink", "late-file"] {
            let pair = try fixture("collision-" + kind)
            let sentinel = Data("Do not replace this output".utf8)
            if kind == "directory" { try fm.createDirectory(at: pair.1, withIntermediateDirectories: false) }
            else if kind == "symlink" { try fm.createSymbolicLink(atPath: pair.1.path, withDestinationPath: "missing-target") }
            else if kind == "file" { try sentinel.write(to: pair.1) }
            var collision = copy
            if kind == "late-file" {
                collision.hardLink = { _, destination in try! sentinel.write(to: destination); return ENOTSUP }
            }
            try rejected("Exclusive copy rejects an existing \(kind)") {
                try OutputFiles.commit(pair.0, to: pair.1, allowCopyFallback: true, operations: collision)
            }
            let preserved: Bool
            if kind == "directory" { preserved = try fm.contentsOfDirectory(atPath: pair.1.path).isEmpty }
            else if kind == "symlink" { preserved = try fm.destinationOfSymbolicLink(atPath: pair.1.path) == "missing-target" }
            else { preserved = try Data(contentsOf: pair.1) == sentinel }
            try expect(try preserved && matches(pair.0), "Collision preserves the \(kind) and complete prepared file")
        }

        for failure in [EACCES, EEXIST, EXDEV] {
            let pair = try fixture("rename-error-\(failure)")
            var operations = copy, triedLink = false
            operations.renameExclusive = { _, _ in failure }
            operations.hardLink = { _, _ in triedLink = true; return ENOTSUP }
            try rejected("Rename error \(failure) is propagated without changing strategy") { try OutputFiles.commit(pair.0, to: pair.1, allowCopyFallback: true, operations: operations) }
            try expect(try !triedLink && matches(pair.0) && !fm.fileExists(atPath: pair.1.path), "Real rename failures cannot trigger a replacing operation")
        }

        let cancelled = try fixture("cancelled")
        let runner = ProcessRunner()
        try rejected("Cancellation interrupts the compatibility copy") {
            try OutputFiles.commit(cancelled.0, to: cancelled.1, runner: runner, allowCopyFallback: true, progress: { if $0 > 0 { runner.cancel() } }, operations: copy)
        }
        try expect(try matches(cancelled.0) && !fm.fileExists(atPath: cancelled.1.path), "Cancellation cleans its incomplete destination and preserves prepared data")

        let diskFull = try fixture("disk-full")
        var brokenWrite = copy, writes = 0
        brokenWrite.write = { fd, bytes, size in
            writes += 1
            if writes > 1 { errno = ENOSPC; return -1 }
            return Darwin.write(fd, bytes, size)
        }
        try rejected("An interrupted disk-full copy is reported as a failure") { try OutputFiles.commit(diskFull.0, to: diskFull.1, allowCopyFallback: true, operations: brokenWrite) }
        try expect(try matches(diskFull.0) && !fm.fileExists(atPath: diskFull.1.path), "Disk-full cleanup never discards the complete prepared MKV")

        let short = try fixture("short-writes")
        var shortWrite = copy, firstWrite = true
        shortWrite.write = { fd, bytes, size in
            if firstWrite { firstWrite = false; errno = EINTR; return -1 }
            return Darwin.write(fd, bytes, min(size, 65536))
        }
        try OutputFiles.commit(short.0, to: short.1, allowCopyFallback: true, operations: shortWrite)
        try expect(try matches(short.1), "Short writes and EINTR preserve every byte")

        for cancel in [false, true] {
            let pair = try fixture("replaced-\(cancel)"), control = ProcessRunner(), replacement = Data("Another writer owns this file".utf8)
            var replaced = false
            try rejected("A destination replaced during copying cannot report success") {
                try OutputFiles.commit(pair.0, to: pair.1, runner: control, allowCopyFallback: true, progress: { value in
                    if !replaced && value > 0 {
                        replaced = true
                        try! fm.removeItem(at: pair.1); try! replacement.write(to: pair.1)
                        if cancel { control.cancel() }
                    }
                }, operations: copy)
            }
            try expect(try Data(contentsOf: pair.1) == replacement && matches(pair.0), "Failure cleanup preserves a replacement owned by another writer")
        }

        let changed = try fixture("changed-source")
        var changedOnce = false
        try rejected("A prepared file modified during copying is rejected") {
            try OutputFiles.commit(changed.0, to: changed.1, allowCopyFallback: true, progress: { _ in
                if !changedOnce { changedOnce = true; try! Data("changed".utf8).write(to: changed.0) }
            }, operations: copy)
        }
        try expect(!fm.fileExists(atPath: changed.1.path), "Changed input leaves no completed or partial output")

        if CommandLine.arguments.count > 2 {
            let source = URL(fileURLWithPath: CommandLine.arguments[2]), engine = try Engine.discover(chosen: nil), process = ProcessRunner()
            var title = MediaTitle(id: source.path, url: source, duration: 3, bytes: DiscCatalog.bytes(source), clips: [], isPlaylist: false, outputName: "SMB remux")
            title.tracks = try engine.identify(source, runner: process).tracks
            let sourceHash = SHA256.hash(data: try Data(contentsOf: source)), selectedAudio = title.tracks.first { $0.type == "audio" }?.id
            for index in title.tracks.indices where title.tracks[index].type == "audio" { title.tracks[index].included = title.tracks[index].id == selectedAudio }
            let prepared = root.appendingPathComponent("prepared-remux.mkv"), target = root.appendingPathComponent("SMB-remux.mkv")
            let result = try process.run(engine.url, engine.arguments(for: title, output: prepared))
            guard result.status <= 1 else { throw KinoError(result.text) }
            let expected = SHA256.hash(data: try Data(contentsOf: prepared))
            try OutputFiles.commit(prepared, to: target, allowCopyFallback: true, operations: copy)
            let output = try engine.identify(target, runner: process)
            try expect(SHA256.hash(data: try Data(contentsOf: target)) == expected, "Compatibility publication preserves the entire remuxed MKV hash")
            try expect(output.tracks.filter { $0.type == "audio" }.count == 1 && output.tracks.filter { $0.type == "subtitles" }.count == 2, "The saved MKV retains exactly the selected audio and subtitles")
            try expect(SHA256.hash(data: try Data(contentsOf: source)) == sourceHash, "The original MKV remains byte-identical after remux and compatibility publication")
        }
        print("\(count) output publication checks passed (unsupported filesystem operations simulated; real local file I/O)")
    }
}
