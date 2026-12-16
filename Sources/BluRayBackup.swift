import Foundation
import CryptoKit
import Darwin

/// A pre-existing attachment is borrowed, never detached. New source mounts
/// use a unique macOS mount point, so a concurrent external attach cannot be mistaken
/// for a device created by this invocation.
private struct BluRayISOMount {
    let mount: MountedImage
    let owned: Bool
    struct Retained: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    private static func state(_ iso: URL) throws -> (attached: Bool, mounts: [MountedImage]) {
        let result = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/hdiutil"), ["info", "-plist"], timeout: 20)
        guard result.status == 0, let info = try PropertyListSerialization.propertyList(from: result.out, format: nil) as? [String: Any],
              let images = info["images"] as? [[String: Any]] else { throw KinoError("Could not check the source ISO's mount state.") }
        let path = iso.resolvingSymlinksInPath().standardizedFileURL.path
        let matches = images.filter { image in
            guard let raw = image["image-path"] as? String else { return false }
            return URL(fileURLWithPath: raw).resolvingSymlinksInPath().standardizedFileURL.path == path
        }
        // A writable shadow is a distinct source and may contain changed files.
        let mounts = matches.filter { $0["shadow-path"] == nil }.flatMap { $0["system-entities"] as? [[String: Any]] ?? [] }.compactMap { entry -> MountedImage? in
            guard let point = entry["mount-point"] as? String, let device = entry["dev-entry"] as? String else { return nil }
            return MountedImage(device: device, volume: URL(fileURLWithPath: point))
        }
        return (!matches.isEmpty, mounts)
    }
    static func validateDestination(_ parent: URL, source: URL) throws {
        for mount in try state(source).mounts {
            let root = try MakeMKVInput.canonical(mount.volume)
            guard parent != root, !parent.path.hasPrefix(root.path + "/") else {
                throw KinoError("Save the decrypted backup outside the mounted source ISO.")
            }
        }
    }
    static func attach(_ iso: URL, root: URL, runner: ProcessRunner) throws -> Self {
        let fm = FileManager.default
        func readable(_ mount: MountedImage) -> Bool {
            ((try? fm.contentsOfDirectory(at: mount.volume, includingPropertiesForKeys: nil)) ?? []).contains { $0.lastPathComponent.uppercased() == "BDMV" }
        }
        let before = try state(iso)
        if let existing = before.mounts.first(where: readable) { return .init(mount: existing, owned: false) }
        guard !before.attached else { throw KinoError("This ISO is already attached without a readable Blu-ray volume. Eject that attachment before trying again.") }
        try runner.check()
        // Let hdiutil create its technical mount point under /Volumes. Work
        // payloads stay in the destination workspace; no permissions are changed.
        let ownRoot = "/Volumes/Kino-Source-\(UUID().uuidString)"
        // Complete the handshake during cancellation, then record the lease so
        // the caller can release only a successfully created private mount.
        var detail = ""
        do {
            let result = try ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/hdiutil"),
                ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mount", "required", "-mountpoint", ownRoot, "-plist", iso.path], timeout: 120)
            detail = String(result.text.suffix(1800))
        } catch { detail = error.localizedDescription }
        // Even a failed or timed-out attach can have left a mounted volume.
        let after: (attached: Bool, mounts: [MountedImage])
        do { after = try state(iso) }
        catch { throw Retained(message: "Could not verify the source ISO attachment. Keep \(root.path) until its mounted volume has been ejected. \(error.localizedDescription)") }
        func owned(_ mount: MountedImage) -> Bool {
            let path = mount.volume.resolvingSymlinksInPath().standardizedFileURL.path
            return path == ownRoot || path.hasPrefix(ownRoot + "/")
        }
        if let volume = after.mounts.first(where: { owned($0) && readable($0) }) {
            var filesystem = statfs()
            if statfs(volume.volume.path, &filesystem) == 0, filesystem.f_flags & UInt32(MNT_RDONLY) != 0 {
                return .init(mount: volume, owned: true)
            }
            do { try DiskImages.detach(volume) }
            catch { throw Retained(message: "Eject \(volume.volume.path), then remove \(root.path). The source ISO is unchanged. \(error.localizedDescription)") }
            throw KinoError("The source ISO could not be mounted read-only. No backup was created.")
        }
        if let volume = after.mounts.first(where: readable) { return .init(mount: volume, owned: false) }
        for mount in after.mounts where owned(mount) {
            do { try DiskImages.detach(mount) }
            catch { throw Retained(message: "Eject \(mount.volume.path), then remove \(root.path). The source ISO is unchanged. \(error.localizedDescription)") }
        }
        throw KinoError("This ISO has no readable Blu-ray volume. \(detail)")
    }
}

/// Full-disc backup. Physical drives use the robot CLI; files use MakeMKV's
/// public LibMMBD API in a cancellable worker process, not a virtual drive.
enum BluRayBackup {
    static var worker: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/kino-bluray") }
    static func excluded(_ path: String) -> Bool {
        let first = path.split(separator: "/").first.map(String.init)?.uppercased() ?? ""
        return ["AACS", "BDSVM", "DISCATT.DAT"].contains(first)
    }
    static func streamID(_ path: String) throws -> UInt32? {
        let parts = path.split(separator: "/").map { $0.uppercased() }
        guard parts.count >= 3, parts[0] == "BDMV", parts[1] == "STREAM" else { return nil }
        let file = URL(fileURLWithPath: path), ext = file.pathExtension.lowercased()
        guard ["m2ts", "ssif"].contains(ext) else { return nil }
        let stem = file.deletingPathExtension().lastPathComponent
        guard stem.count == 5, stem.allSatisfy({ $0.isASCII && $0.isNumber }), let id = UInt32(stem) else {
            throw KinoError("Cannot identify the Blu-ray stream \(path).")
        }
        return id | (ext == "ssif" ? 0x80000000 : 0)
    }
    static func entries(_ root: URL, runner: ProcessRunner) throws -> [FolderISO.Entry] {
        let list = try FolderISO.snapshot(root, runner: runner)
        guard list.contains(where: { $0.path.uppercased() == "BDMV/INDEX.BDMV" && !$0.directory }),
              list.contains(where: { !$0.directory && (try? streamID($0.path)) != nil }) else {
            throw KinoError("This source has no readable Blu-ray index and streams.")
        }
        for entry in list where !entry.directory {
            if try streamID(entry.path) != nil {
                guard entry.size > 0, entry.size % 6144 == 0 else { throw KinoError("The Blu-ray stream \(entry.path) is empty or incomplete.") }
            }
        }
        return list
    }
    static func validateUnit(_ bytes: UnsafeBufferPointer<UInt8>, path: String) throws {
        guard bytes.count == 6144, bytes[0] & 0xc0 == 0,
              stride(from: 4, to: 6144, by: 192).allSatisfy({ bytes[$0] == 0x47 }) else {
            throw KinoError("\(path) is still encrypted or contains invalid transport data. No decrypted backup was saved.")
        }
    }
    static func checkFile(_ input: FileHandle, entry: FolderISO.Entry) throws {
        var value = stat()
        guard fstat(input.fileDescriptor, &value) == 0, value.st_dev == entry.device, value.st_ino == entry.inode,
              value.st_size == entry.size, value.st_mtimespec.tv_sec == entry.modified, value.st_mtimespec.tv_nsec == entry.nanoseconds else {
            throw KinoError("The source changed: \(entry.path). No backup was saved.")
        }
    }
    static func read(_ url: URL, entry: FolderISO.Entry) throws -> FileHandle {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw KinoError("Could not read \(entry.path).") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try checkFile(handle, entry: entry); return handle } catch { try? handle.close(); throw error }
    }
    static func verify(_ root: URL, runner: ProcessRunner, progress: (Double, String) -> Void) throws {
        let list = try entries(root, runner: runner).filter { !$0.directory && !excluded($0.path) }
        let total = list.reduce(0.0) { $0 + Double($1.size) }; var done = 0.0, last = Date.distantPast
        for entry in list {
            let handle = try read(root.appendingPathComponent(entry.path), entry: entry); defer { try? handle.close() }
            let isStream = try streamID(entry.path) != nil
            var count: Int64 = 0
            while let data = try handle.read(upToCount: 6144 * 256), !data.isEmpty {
                try runner.check()
                if isStream {
                    guard data.count % 6144 == 0 else { throw KinoError("The Blu-ray stream \(entry.path) is incomplete.") }
                    try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                        let bytes = raw.bindMemory(to: UInt8.self)
                        for offset in stride(from: 0, to: bytes.count, by: 6144) {
                            try validateUnit(UnsafeBufferPointer(rebasing: bytes[offset..<(offset + 6144)]), path: entry.path)
                        }
                    }
                }
                count += Int64(data.count); done += Double(data.count)
                if Date().timeIntervalSince(last) > 0.15 { progress(done / max(total, 1), "Verifying \(entry.path)"); last = Date() }
            }
            try checkFile(handle, entry: entry)
            guard count == entry.size else { throw KinoError("The backup changed while verifying \(entry.path).") }
        }
    }
    static func create(_ input: MakeMKVInput, kind: MakeMKVOutput, expected: [String], to output: URL,
                       client: MakeMKVClient, worker: URL = worker, runner: ProcessRunner,
                       progress: @escaping @Sendable (Double, String) -> Void) throws {
        guard kind != .mkv else { throw KinoError("Choose a complete folder or ISO backup.") }
        let fm = FileManager.default, parent = try MakeMKVInput.canonical(output.deletingLastPathComponent())
        let name = try MakeMKVClient.folderName(output.lastPathComponent), target = parent.appendingPathComponent(name)
        guard kind != .iso || target.pathExtension.lowercased() == "iso" else { throw KinoError("Use a filename ending in .iso.") }
        guard !fm.fileExists(atPath: target.path), (try? fm.attributesOfItem(atPath: target.path)) == nil else { throw KinoError("\(name) already exists. Choose another name.") }
        if let root = input.root {
            guard target != root && !target.path.hasPrefix(root.path + "/") else { throw KinoError("Save the decrypted backup outside the source folder.") }
        } else if let iso = input.url {
            try BluRayISOMount.validateDestination(parent, source: iso)
        }
        guard try input.fingerprint(runner: runner) == expected else { throw KinoError("The source changed. Choose it again before creating a backup.") }
        if let drive = input.drive {
            let drives = try client.drives(runner: runner)
            guard drives.contains(drive) else { throw KinoError("The selected drive or disc changed. Find discs again.") }
        } else {
            guard fm.isExecutableFile(atPath: worker.path) else { throw KinoError("Kino's Blu-ray worker is missing. Reinstall Kino.") }
            guard client.decryptionLibrary != nil else { throw KinoError("Choose the complete MakeMKV.app in Settings → MakeMKV. Its LibMMBD library is required to decrypt an ISO or BDMV folder.") }
        }
        let workspace = parent.appendingPathComponent(".kino-backup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let collection = workspace.appendingPathComponent("Disc", isDirectory: true)
        // FolderISO owns its own sibling workspace. Never recursively remove an
        // image it retained after an eject failure.
        var keepWorkspace = false
        defer { if !keepWorkspace { try? fm.removeItem(at: workspace) } }
        if input.drive != nil {
            progress(0, "Decrypting Blu-ray backup…")
            let result = try runner.run(client.url, client.arguments(for: input) + ["backup", "--decrypt", input.token, collection.path], terminateDescendants: true) { line in
                if let value = MakeMKVProtocol.progress(line) { progress(value * 0.5, "Decrypting Blu-ray backup…") }
            }
            guard result.status == 0 else { throw client.failure(result, fallback: "MakeMKV could not create a decrypted backup.") }
            try verify(collection, runner: runner) { value, text in progress(0.5 + value * 0.15, text) }
            for entry in try fm.contentsOfDirectory(at: collection, includingPropertiesForKeys: nil) where excluded(entry.lastPathComponent) { try fm.removeItem(at: entry) }
        } else {
            var lease: BluRayISOMount?
            do {
                let root: URL
                if let source = input.root { root = source }
                else if let iso = input.url {
                    progress(0, "Opening ISO read-only…")
                    lease = try BluRayISOMount.attach(iso, root: workspace, runner: runner)
                    root = lease!.mount.volume
                }
                else { throw KinoError("Choose a Blu-ray ISO or folder.") }
                let list = try entries(root, runner: runner)
                let bytes = list.filter { !$0.directory && !excluded($0.path) }.reduce(0.0) { $0 + Double($1.size) }
                let free = (try fm.attributesOfFileSystem(forPath: parent.path)[.systemFreeSize] as? NSNumber)?.doubleValue ?? .infinity
                let required = bytes * (kind == .iso ? 2.01 : 1) + 128 * 1024 * 1024
                guard free >= required else { throw KinoError("Not enough free space for the decrypted backup\(kind == .iso ? " and ISO" : ""). Approximately \(ByteCountFormatter.string(fromByteCount: Int64(min(required, Double(Int64.max - 1024))), countStyle: .file)) is needed.") }
                let locator = input.root?.path ?? input.token
                let result = try runner.run(worker, ["--backup", client.decryptionLibrary!.path, locator, root.path, collection.path],
                                            environment: ["MAKEMKVCON": client.url.resolvingSymlinksInPath().path], terminateDescendants: true) { line in
                    if let event = BluRayWorkerEvent.parse(line) { progress(event.progress * 0.65, event.status) }
                }
                guard result.status == 0 else {
                    let detail = String(String(decoding: result.err, as: UTF8.self).suffix(5000)).trimmingCharacters(in: .whitespacesAndNewlines)
                    throw KinoError("Could not create the decrypted backup.\n" + (result.terminationSignal.map { "Blu-ray worker stopped by signal \($0).\n" } ?? "") + detail)
                }
                guard try input.fingerprint(runner: runner) == expected else { throw KinoError("The source changed during decryption. No backup was saved.") }
                // Check the worker's result independently before publication.
                try verify(collection, runner: runner) { value, text in progress(0.65 + value * 0.05, text) }
                if let lease = lease, lease.owned { try DiskImages.detach(lease.mount) }
                lease = nil
            } catch {
                if error is BluRayISOMount.Retained { keepWorkspace = true }
                if let lease = lease, lease.owned {
                    do { try DiskImages.detach(lease.mount) }
                    catch {
                        keepWorkspace = true
                        throw KinoError("Could not eject the source ISO at \(lease.mount.volume.path). Eject it in Finder, then remove \(workspace.path). The original ISO is unchanged. \(error.localizedDescription)")
                    }
                }
                throw error
            }
        }
        try runner.check()
        if kind == .iso {
            try FolderISO.create(from: collection, to: target, runner: runner) { value, text in progress(0.7 + value * 0.3, text) }
        } else { progress(0.99, "Saving decrypted folder…"); try OutputFiles.commit(collection, to: target) }
        progress(1, kind == .iso ? "Decrypted ISO created" : "Decrypted folder created")
    }
}

struct BluRayWorkerEvent: Codable {
    let progress: Double
    let status: String
    static func parse(_ line: String) -> Self? {
        guard line.hasPrefix("KINO_BACKUP:"), let data = String(line.dropFirst(12)).data(using: .utf8),
              let event = try? JSONDecoder().decode(Self.self, from: data), event.progress.isFinite, (0...1).contains(event.progress) else { return nil }
        return event
    }
    func emit() {
        if let data = try? JSONEncoder().encode(self) { print("KINO_BACKUP:" + String(decoding: data, as: UTF8.self)); fflush(stdout) }
    }
}

/// Function signatures from MakeMKV's public libmmbd/mmbd.h. We load only
/// the user's external library; no MakeMKV library or key is shipped in Kino.
final class BluRayMMBD {
    typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UInt32, UnsafePointer<CChar>?, UnsafeRawPointer?) -> Void
    private typealias Create = @convention(c) (UnsafeMutableRawPointer?, Callback?, UnsafePointer<UnsafePointer<CChar>?>?) -> OpaquePointer?
    private typealias Destroy = @convention(c) (OpaquePointer?) -> Void
    private typealias Open = @convention(c) (OpaquePointer?, UnsafePointer<CChar>?) -> Int32
    private typealias Decrypt = @convention(c) (OpaquePointer?, UInt32, UInt64, UnsafeMutablePointer<UInt8>?) -> Int32
    private var handle: UnsafeMutableRawPointer?
    private var context: OpaquePointer?
    private let destroy: Destroy
    private let decrypt: Decrypt
    private var messages: [String] = []
    private let lock = NSLock()
    init(library: URL, locator: String) throws {
        guard let handle = dlopen(library.path, RTLD_NOW | RTLD_LOCAL) else { throw KinoError("Could not load MakeMKV's LibMMBD. Choose a current Apple Silicon MakeMKV installation.") }
        self.handle = handle
        func symbol<T>(_ name: String, _: T.Type) throws -> T {
            guard let value = dlsym(handle, name) else { throw KinoError("MakeMKV's LibMMBD is missing \(name). Update MakeMKV.") }
            return unsafeBitCast(value, to: T.self)
        }
        do {
            destroy = try symbol("mmbd_destroy_context", Destroy.self)
            decrypt = try symbol("mmbd_decrypt_unit", Decrypt.self)
        } catch { dlclose(handle); self.handle = nil; throw error }
        do {
            let create = try symbol("mmbd_create_context", Create.self), open = try symbol("mmbd_open", Open.self)
            let callback: Callback = { user, flags, message, _ in
                guard let user = user, let message = message, flags & 0x60000000 != 0 else { return }
                let owner = Unmanaged<BluRayMMBD>.fromOpaque(user).takeUnretainedValue()
                owner.lock.lock(); owner.messages.append(String(String(cString: message).prefix(800))); owner.messages = Array(owner.messages.suffix(8)); owner.lock.unlock()
            }
            context = create(Unmanaged.passUnretained(self).toOpaque(), callback, nil)
            guard let context = context else { throw failure("MakeMKV could not start its decryption engine. Check its installation and activation.") }
            let code = locator.withCString { open(context, $0) }
            guard code == 0 else { throw failure("MakeMKV could not decrypt this source (LibMMBD \(code)). The required disc metadata and decryption support must be available in MakeMKV.") }
        } catch {
            if let context = context { destroy(context); self.context = nil }
            dlclose(handle); self.handle = nil; throw error
        }
    }
    deinit { if let context = context { destroy(context) }; if let handle = handle { dlclose(handle) } }
    private func failure(_ text: String) -> KinoError { lock.lock(); defer { lock.unlock() }; return KinoError(text + (messages.isEmpty ? "" : "\n" + messages.joined(separator: "\n"))) }
    func process(_ bytes: UnsafeMutablePointer<UInt8>, id: UInt32, offset: UInt64) throws {
        let code = decrypt(context, id, offset, bytes)
        // The public implementation returns a positive number for BD+ fixups;
        // only negative results are errors. Check transport validity separately.
        guard code >= 0 else { throw failure("MakeMKV could not decrypt stream \(id & 0xfffff) at offset \(offset) (LibMMBD \(code)).") }
    }
}

enum BluRayFileWorker {
    static func copy(library: URL, locator: String, root: URL, output: URL, runner: ProcessRunner,
                     progress: (Double, String) -> Void) throws {
        let fm = FileManager.default, original = try BluRayBackup.entries(root, runner: runner)
        let list = original.filter { !BluRayBackup.excluded($0.path) }
        guard !fm.fileExists(atPath: output.path), (try? fm.attributesOfItem(atPath: output.path)) == nil else { throw KinoError("The temporary backup destination already exists.") }
        try fm.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var complete = false
        defer { if !complete { try? fm.removeItem(at: output) } }
        let total = list.reduce(0.0) { $0 + Double($1.size) }; var copied = 0.0, last = Date.distantPast
        var engine: BluRayMMBD?
        let bdPlus = original.contains { $0.path.uppercased() == "BDSVM" }
        var hashes: [String: SHA256.Digest] = [:]
        for entry in list {
            try runner.check()
            let target = output.appendingPathComponent(entry.path)
            if entry.directory { try fm.createDirectory(at: target, withIntermediateDirectories: true); continue }
            let source = try BluRayBackup.read(root.appendingPathComponent(entry.path), entry: entry); defer { try? source.close() }
            let fd = Darwin.open(target.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw KinoError("Could not create \(entry.path) in the backup.") }
            let destination = FileHandle(fileDescriptor: fd, closeOnDealloc: true); defer { try? destination.close() }
            let id = try BluRayBackup.streamID(entry.path)
            var digest = SHA256(), count: Int64 = 0
            while var data = try source.read(upToCount: 6144 * 256), !data.isEmpty {
                try runner.check()
                guard Int64(data.count) <= entry.size - count else { throw KinoError("The source grew while copying \(entry.path).") }
                if let id = id {
                    guard data.count % 6144 == 0 else { throw KinoError("The Blu-ray stream \(entry.path) is incomplete.") }
                    try data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                        let bytes = raw.bindMemory(to: UInt8.self)
                        for offset in stride(from: 0, to: bytes.count, by: 6144) {
                            try runner.check()
                            if bdPlus || bytes[offset] & 0xc0 != 0 {
                                if engine == nil { progress(copied / max(total, 1) * 0.8, "Opening MakeMKV decryption engine…"); engine = try BluRayMMBD(library: library, locator: locator) }
                                try engine!.process(bytes.baseAddress! + offset, id: id, offset: UInt64(count) + UInt64(offset))
                            }
                            try BluRayBackup.validateUnit(UnsafeBufferPointer(rebasing: bytes[offset..<(offset + 6144)]), path: entry.path)
                        }
                    }
                }
                try destination.write(contentsOf: data); digest.update(data: data); count += Int64(data.count); copied += Double(data.count)
                if Date().timeIntervalSince(last) > 0.15 { progress(copied / max(total, 1) * 0.8, "Copying and decrypting \(entry.path)"); last = Date() }
            }
            guard count == entry.size else { throw KinoError("The source changed while copying \(entry.path).") }
            try BluRayBackup.checkFile(source, entry: entry); try source.close(); try destination.synchronize(); try destination.close()
            hashes[entry.path] = digest.finalize()
        }
        engine = nil
        guard try FolderISO.snapshot(root, runner: runner) == original else { throw KinoError("The source folder changed during decryption. No backup was saved.") }
        let result = try FolderISO.snapshot(output, runner: runner)
        guard result.map(\.path) == list.map(\.path), zip(result, list).allSatisfy({ $0.directory == $1.directory && $0.size == $1.size }) else { throw KinoError("The decrypted backup does not contain the complete disc structure.") }
        var verified = 0.0
        for entry in result where !entry.directory {
            let handle = try BluRayBackup.read(output.appendingPathComponent(entry.path), entry: entry); defer { try? handle.close() }
            var digest = SHA256()
            while let data = try handle.read(upToCount: 8 * 1024 * 1024), !data.isEmpty { try runner.check(); digest.update(data: data); verified += Double(data.count) }
            guard digest.finalize() == hashes[entry.path] else { throw KinoError("Backup verification failed for \(entry.path).") }
            progress(0.8 + 0.2 * verified / max(total, 1), "Verifying \(entry.path)")
        }
        complete = true
    }
}
