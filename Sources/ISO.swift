import Foundation
import CryptoKit
import Darwin

struct ISOJob {
    let id = UUID()
    let source: URL
    let output: URL
    var phase = JobPhase.running
    var progress = 0.0
    var status = "Preparing image…"
    var details = ""
}

/// Writes a raw UDF 2.50 image using only macOS tools and regular file I/O.
/// All mounts and temporary files belong to this invocation, never to an import.
enum FolderISO {
    private static func canonicalPath(_ url: URL) throws -> String {
        guard url.isFileURL else { throw KinoError("Choose a local file or folder.") }
        guard let resolved = realpath(url.path, nil) else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path]) }
        defer { free(resolved) }
        return String(cString: resolved)
    }
    struct Entry: Equatable {
        let path: String
        let directory: Bool
        let size: Int64
        let device: Int32
        let inode: UInt64
        let modified: Int
        let nanoseconds: Int
    }
    struct Plan {
        let source: URL
        let entries: [Entry]
        let bytes: Int64
        let imageBytes: Int64
    }

    static func sourceFolder(_ folder: URL) throws -> URL {
        let source = URL(fileURLWithPath: try canonicalPath(folder), isDirectory: true)
        let values = try source.resourceValues(forKeys: [.isDirectoryKey])
        guard values.isDirectory == true else { throw KinoError("Choose a folder to create an ISO.") }
        guard source.path != "/" else { throw KinoError("Choose a source folder rather than the filesystem root.") }
        guard !["BDMV", "CERTIFICATE"].contains(source.lastPathComponent.uppercased()) else {
            throw KinoError("Choose the parent folder containing BDMV and CERTIFICATE, so both are included in the ISO.")
        }
        return source
    }
    static func snapshot(_ source: URL, runner: ProcessRunner) throws -> [Entry] {
        let root = try canonicalPath(source), canonical = URL(fileURLWithPath: root, isDirectory: true)
        let prefix = root.hasSuffix("/") ? root : root + "/"
        var failure: Error?
        guard let walk = FileManager.default.enumerator(at: canonical, includingPropertiesForKeys: nil, options: [], errorHandler: { _, error in failure = error; return false }) else {
            throw KinoError("Could not read the source folder.")
        }
        var entries: [Entry] = []
        for case let url as URL in walk {
            try runner.check()
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw KinoError("Could not read \(url.lastPathComponent): \(String(cString: strerror(errno)))") }
            let type = info.st_mode & mode_t(S_IFMT)
            guard type == mode_t(S_IFDIR) || type == mode_t(S_IFREG) else {
                throw KinoError("\(url.lastPathComponent) is a symbolic link or special file. Use a folder containing regular files and directories.")
            }
            let fullPath = try canonicalPath(url)
            guard fullPath.hasPrefix(prefix) else { throw KinoError("A source entry moved outside the selected folder. Try again when the folder is no longer being modified.") }
            let path = String(fullPath.dropFirst(prefix.count))
            entries.append(Entry(path: path, directory: type == mode_t(S_IFDIR), size: type == mode_t(S_IFDIR) ? 0 : info.st_size,
                                 device: info.st_dev, inode: info.st_ino, modified: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec))
        }
        if let failure = failure { throw failure }
        return entries.sorted { $0.path < $1.path }
    }
    static func plan(_ folder: URL, output: URL, runner: ProcessRunner) throws -> Plan {
        let source = try sourceFolder(folder)
        let destination = URL(fileURLWithPath: try canonicalPath(output.deletingLastPathComponent()), isDirectory: true).appendingPathComponent(output.lastPathComponent)
        guard destination.pathExtension.lowercased() == "iso" else { throw KinoError("Use a filename ending in .iso.") }
        guard !destination.path.hasPrefix(source.path + "/"), destination != source else { throw KinoError("Save the ISO outside the source folder.") }
        guard !FileManager.default.fileExists(atPath: output.path) else { throw KinoError("\(output.lastPathComponent) already exists. Choose another filename.") }
        let entries = try snapshot(source, runner: runner)
        var bytes: Int64 = 0, allocated: Int64 = 0
        for entry in entries where !entry.directory {
            let (next, overflow) = bytes.addingReportingOverflow(entry.size)
            guard !overflow, entry.size >= 0, entry.size < Int64.max - 2048 else { throw KinoError("This folder is too large to create an ISO.") }
            bytes = next
            let (blocks, blockOverflow) = allocated.addingReportingOverflow(((entry.size + 2047) / 2048) * 2048)
            guard !blockOverflow else { throw KinoError("This folder is too large to create an ISO.") }
            allocated = blocks
        }
        let overhead = Int64(64 * 1024 * 1024) + Int64(entries.count) * 8192 + allocated / 4096
        let (size, overflow) = allocated.addingReportingOverflow(overhead)
        guard !overflow, size < Int64.max - 2048 else { throw KinoError("This folder is too large to create an ISO.") }
        let imageBytes = ((size + 2047) / 2048) * 2048
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: output.deletingLastPathComponent().path)
        if let free = attributes[.systemFreeSize] as? NSNumber, free.int64Value < imageBytes + 16 * 1024 * 1024 {
            throw KinoError("Not enough free space. This ISO needs approximately \(ByteCountFormatter.string(fromByteCount: imageBytes, countStyle: .file)).")
        }
        return Plan(source: source, entries: entries, bytes: bytes, imageBytes: imageBytes)
    }

    private static func attach(_ image: URL, readonly: Bool) throws -> MountedImage {
        // Finish the handshake even during cancellation, so the exact device can be released.
        let result = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/hdiutil"),
            ["attach", readonly ? "-readonly" : "-readwrite", "-nobrowse", "-noautoopen", "-plist", image.path], timeout: 120)
        let document = try? PropertyListSerialization.propertyList(from: result.out, format: nil) as? [String: Any]
        let entities = document?["system-entities"] as? [[String: Any]] ?? []
        if result.status == 0, let entity = entities.first(where: { $0["mount-point"] is String }), let device = entity["dev-entry"] as? String, let path = entity["mount-point"] as? String {
            return MountedImage(device: device, volume: URL(fileURLWithPath: path))
        }
        throw KinoError("Could not mount the temporary ISO. \(String(result.text.suffix(2000)))")
    }
    private static func existingMount(_ image: URL, point: URL) throws -> MountedImage? {
        let result = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/hdiutil"), ["info", "-plist"], timeout: 20)
        guard result.status == 0, let info = try PropertyListSerialization.propertyList(from: result.out, format: nil) as? [String: Any],
              let images = info["images"] as? [[String: Any]] else { throw KinoError("Could not check the temporary image's mount state.") }
        let wanted = try canonicalPath(image)
        guard let owned = images.first(where: { entry in
            guard let path = entry["image-path"] as? String else { return false }
            return path == image.path || (try? canonicalPath(URL(fileURLWithPath: path))) == wanted
        }) else { return nil }
        guard let entities = owned["system-entities"] as? [[String: Any]], let device = entities.compactMap({ $0["dev-entry"] as? String }).first else {
            throw KinoError("The temporary image is still attached, but its device is unavailable.")
        }
        let volume = entities.compactMap { $0["mount-point"] as? String }.first.map { URL(fileURLWithPath: $0) } ?? point
        return MountedImage(device: device, volume: volume)
    }
    static func revision(_ image: URL) throws -> UInt16 {
        let handle = try FileHandle(forReadingFrom: image); defer { try? handle.close() }
        func block(_ n: UInt64) throws -> [UInt8] {
            try handle.seek(toOffset: n * 2048)
            let data = try handle.read(upToCount: 2048) ?? Data()
            guard data.count == 2048 else { throw KinoError("The ISO has an incomplete UDF descriptor.") }
            return Array(data)
        }
        func word(_ data: [UInt8], _ n: Int) -> UInt16 { UInt16(data[n]) | UInt16(data[n+1]) << 8 }
        func dword(_ data: [UInt8], _ n: Int) -> UInt32 { UInt32(word(data, n)) | UInt32(word(data, n+2)) << 16 }
        let anchor = try block(256)
        guard word(anchor, 0) == 2 else { throw KinoError("The ISO has no UDF anchor.") }
        let first = UInt64(dword(anchor, 20)), length = min(UInt64(dword(anchor, 16)) / 2048, 1024)
        for index in 0..<length {
            let data = try block(first + index)
            if word(data, 0) == 6 { return word(data, 240) }
        }
        throw KinoError("The ISO has no UDF logical volume descriptor.")
    }

    static func create(from folder: URL, to output: URL, runner: ProcessRunner,
                       progress: @escaping @Sendable (Double, String) -> Void) throws {
        let fm = FileManager.default
        let plan = try plan(folder, output: output, runner: runner)
        let parent = URL(fileURLWithPath: try canonicalPath(output.deletingLastPathComponent()), isDirectory: true)
        let workspace = parent.appendingPathComponent(".kino-iso-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let temporary = workspace.appendingPathComponent("image.partial.iso")
        var point = workspace
        var mounted: MountedImage?
        var attachAttempted = false, keepWorkspace = false
        // Never unlink a mounted image. If an eject fails, retain it and report its path.
        defer { if mounted == nil && !keepWorkspace { try? fm.removeItem(at: workspace) } }
        do {
            try runner.check(); progress(0.01, "Preparing UDF 2.50 image…")
            guard fm.createFile(atPath: temporary.path, contents: nil) else { throw KinoError("Could not create the temporary ISO.") }
            let image = try FileHandle(forWritingTo: temporary)
            do { try image.truncate(atOffset: UInt64(plan.imageBytes)); try image.close() }
            catch { try? image.close(); throw error }
            var label = ""
            for scalar in plan.source.lastPathComponent.unicodeScalars {
                guard label.utf16.count + scalar.utf16.count <= 60 else { break }
                label.unicodeScalars.append(scalar)
            }
            let formatted = try runner.run(URL(fileURLWithPath: "/sbin/newfs_udf"), ["-b", "2048", "-r", "2.50", "-v", label, temporary.path])
            guard formatted.status == 0 else { throw KinoError("Could not create the UDF filesystem. \(String(formatted.text.suffix(2000)))") }
            guard try revision(temporary) == 0x0250 else { throw KinoError("The temporary image is not UDF 2.50.") }
            attachAttempted = true; mounted = try attach(temporary, readonly: false); point = mounted!.volume
            try runner.check()
            var hashes: [String: SHA256.Digest] = [:], copied: Int64 = 0, lastProgress = Date.distantPast
            func report(_ value: Double, _ message: String, force: Bool = false) {
                if force || Date().timeIntervalSince(lastProgress) >= 0.15 { progress(value, message); lastProgress = Date() }
            }
            for entry in plan.entries where entry.directory {
                try runner.check()
                try fm.createDirectory(at: point.appendingPathComponent(entry.path, isDirectory: true), withIntermediateDirectories: true)
            }
            for entry in plan.entries where !entry.directory {
                try runner.check()
                let source = plan.source.appendingPathComponent(entry.path), target = point.appendingPathComponent(entry.path)
                let fd = Darwin.open(source.path, O_RDONLY | O_NOFOLLOW)
                guard fd >= 0 else { throw KinoError("Could not open \(entry.path) for reading.") }
                let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? input.close() }
                var current = stat()
                guard fstat(fd, &current) == 0, current.st_dev == entry.device, current.st_ino == entry.inode,
                      current.st_size == entry.size, current.st_mtimespec.tv_sec == entry.modified, current.st_mtimespec.tv_nsec == entry.nanoseconds else {
                    throw KinoError("The source changed: \(entry.path). Try again when the folder is no longer being modified.")
                }
                guard fm.createFile(atPath: target.path, contents: nil) else { throw KinoError("Could not copy \(entry.path) into the ISO.") }
                let destination = try FileHandle(forWritingTo: target); defer { try? destination.close() }
                var digest = SHA256(), count: Int64 = 0
                while true {
                    try runner.check()
                    guard let data = try input.read(upToCount: 8 * 1024 * 1024), !data.isEmpty else { break }
                    guard Int64(data.count) <= entry.size - count else { throw KinoError("The source grew while copying \(entry.path). Try again when the folder is no longer being modified.") }
                    try destination.write(contentsOf: data); digest.update(data: data); count += Int64(data.count); copied += Int64(data.count)
                    report(0.05 + 0.55 * Double(copied) / Double(max(plan.bytes, 1)), "Copying \(entry.path)")
                }
                guard count == entry.size else { throw KinoError("The source changed while copying \(entry.path).") }
                try destination.close(); try input.close()
                hashes[entry.path] = digest.finalize()
            }
            guard try snapshot(plan.source, runner: runner) == plan.entries else { throw KinoError("The source folder changed during ISO creation. No ISO was saved; try again when the folder is no longer being modified.") }
            // Remove only macOS housekeeping created on our new volume, never source entries.
            for name in [".fseventsd", ".Spotlight-V100", ".Trashes"] where !plan.entries.contains(where: { $0.path == name || $0.path.hasPrefix(name + "/") }) {
                let extra = point.appendingPathComponent(name)
                if fm.fileExists(atPath: extra.path) { try fm.removeItem(at: extra) }
            }
            try DiskImages.detach(mounted!); mounted = nil
            try runner.check(); progress(0.65, "Verifying ISO files…")
            mounted = try attach(temporary, readonly: true); point = mounted!.volume
            try runner.check()
            lastProgress = .distantPast
            let contents = try snapshot(point, runner: runner)
            guard contents.map(\.path) == plan.entries.map(\.path), zip(contents, plan.entries).allSatisfy({ $0.directory == $1.directory && $0.size == $1.size }) else {
                throw KinoError("ISO verification failed: the files or folders do not match the source.")
            }
            var verified: Int64 = 0
            for entry in plan.entries where !entry.directory {
                let handle = try FileHandle(forReadingFrom: point.appendingPathComponent(entry.path)); defer { try? handle.close() }
                var digest = SHA256()
                while true {
                    try runner.check()
                    guard let data = try handle.read(upToCount: 8 * 1024 * 1024), !data.isEmpty else { break }
                    digest.update(data: data); verified += Int64(data.count)
                    report(0.65 + 0.34 * Double(verified) / Double(max(plan.bytes, 1)), "Verifying \(entry.path)")
                }
                guard digest.finalize() == hashes[entry.path] else { throw KinoError("ISO verification failed: \(entry.path) differs from the source.") }
            }
            try DiskImages.detach(mounted!); mounted = nil
            try runner.check(); progress(0.99, "Saving ISO…")
            try runner.check(); try OutputFiles.commit(temporary, to: output)
        } catch {
            do {
                if attachAttempted { mounted = try existingMount(temporary, point: point) }
                if let mount = mounted { try DiskImages.detach(mount); mounted = nil }
            } catch {
                keepWorkspace = true
                throw KinoError("Could not release the temporary ISO. Eject \(point.path) in Finder if mounted, then remove \(workspace.path). Your source folder is unchanged. \(error.localizedDescription)")
            }
            throw error
        }
    }
}
