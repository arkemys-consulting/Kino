import Foundation
import CryptoKit
import Darwin

@main @MainActor struct BluRayBackupTests {
    static var count = 0
    static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try value() else { throw KinoError("FAIL: " + message) }; count += 1; print("PASS: " + message); fflush(stdout)
    }
    static func rejects(_ message: String, _ action: () throws -> Void) throws {
        do { try action() } catch { try expect(true, message); return }; throw KinoError("FAIL (accepted): " + message)
    }
    static func waitFor(_ label: String, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(25)
        while !condition() && Date() < end { try await Task.sleep(nanoseconds: 25_000_000) }
        try expect(condition(), label)
    }
    static func main() async throws {
        let fm = FileManager.default, args = CommandLine.arguments
        let requestedArea = URL(fileURLWithPath: args[1])
        try fm.createDirectory(at: requestedArea, withIntermediateDirectories: true)
        let area = try MakeMKVInput.canonical(requestedArea), fixture = try MakeMKVInput.canonical(URL(fileURLWithPath: args[2])), helper = try MakeMKVInput.canonical(URL(fileURLWithPath: args[3]))
        let app = area.appendingPathComponent("MakeMKV.app"), lib = app.appendingPathComponent("Contents/lib"), cli = app.appendingPathComponent("Contents/MacOS/makemkvcon")
        try fm.createDirectory(at: lib, withIntermediateDirectories: true); try fm.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: args[4]), to: lib.appendingPathComponent("libmmbd_new.dylib"))
        try fm.copyItem(at: URL(fileURLWithPath: args[5]), to: cli); try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let source = area.appendingPathComponent("Disc $(touch NO), é"), clear = area.appendingPathComponent("Clear")
        try fm.copyItem(at: fixture, to: source); try fm.copyItem(at: fixture, to: clear)
        for folder in [source, clear] {
            try fm.createDirectory(at: folder.appendingPathComponent("CERTIFICATE"), withIntermediateDirectories: true)
            try Data("menus, chapters and bonus metadata".utf8).write(to: folder.appendingPathComponent("CERTIFICATE/id.bdmv"))
        }
        for folder in ["AACS", "BDSVM"] { try fm.createDirectory(at: source.appendingPathComponent(folder), withIntermediateDirectories: true) }
        try Data("synthetic backup metadata".utf8).write(to: source.appendingPathComponent("discatt.dat"))
        let files = try FolderISO.snapshot(source, runner: ProcessRunner()).filter { !$0.directory && (try? BluRayBackup.streamID($0.path)) != nil }
        for entry in files {
            let file = source.appendingPathComponent(entry.path); var data = try Data(contentsOf: file)
            data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                let b=raw.bindMemory(to: UInt8.self)
                for offset in stride(from: 0, to: b.count, by: 6144) { b[offset] |= 0x80; for i in 16..<6144 { b[offset+i] ^= 0xa5 } }
            }
            try data.write(to: file)
        }
        let ssif = "BDMV/STREAM/SSIF/00000.ssif"
        for folder in [source, clear] {
            try fm.createDirectory(at: folder.appendingPathComponent("BDMV/STREAM/SSIF"), withIntermediateDirectories: true)
            try fm.copyItem(at: folder.appendingPathComponent("BDMV/STREAM/00000.m2ts"), to: folder.appendingPathComponent(ssif))
        }
        func mode(_ value: String) throws {
            try value.write(to: lib.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
            for name in ["started","child","calls","destroyed"] { try? fm.removeItem(at: lib.appendingPathComponent(name)) }
            try "normal".write(to: cli.deletingLastPathComponent().appendingPathComponent("transport-mode"), atomically: true, encoding: .utf8)
        }
        let config = ["backup": clear.path, "media": clear.appendingPathComponent("BDMV/STREAM/00000.m2ts").path]
        try JSONSerialization.data(withJSONObject: config).write(to: cli.deletingLastPathComponent().appendingPathComponent("transport.json"))
        let client = MakeMKVClient(url: cli), input = try MakeMKVInput.file(source), signature = try input.fingerprint()
        try expect(client.decryptionLibrary?.lastPathComponent == "libmmbd_new.dylib", "Discover external MakeMKV's public ARM64 decryption library")
        try expect(BluRayWorkerEvent.parse("KINO_BACKUP:{\"progress\":0.4,\"status\":\"Copying\"}")?.progress == 0.4, "Read the worker's structured progress")
        try expect(BluRayWorkerEvent.parse("KINO_BACKUP:{\"progress\":2,\"status\":\"Invalid\"}") == nil, "Reject invalid worker progress")
        try mode("normal")
        let folder = area.appendingPathComponent("Decrypted folder")
        try BluRayBackup.create(input, kind: .folder, expected: signature, to: folder, client: client, worker: helper, runner: ProcessRunner()) { _,_ in }
        try expect(try FolderISO.snapshot(folder, runner: ProcessRunner()).map(\.path) == FolderISO.snapshot(clear, runner: ProcessRunner()).map(\.path), "Preserve the entire disc structure and omit protection metadata only in the new backup")
        for entry in try FolderISO.snapshot(clear, runner: ProcessRunner()) where !entry.directory {
            try expect(try SHA256.hash(data: Data(contentsOf: clear.appendingPathComponent(entry.path))) == SHA256.hash(data: Data(contentsOf: folder.appendingPathComponent(entry.path))), "Match decrypted stream or metadata payload: " + entry.path)
        }
        let calls = try String(contentsOf: lib.appendingPathComponent("calls"), encoding: .utf8)
        try expect(calls.contains("2147483648 ") && calls.contains("0 6144"), "Pass SSIF/M2TS file IDs and exact unit offsets to the public API")
        try expect(fm.fileExists(atPath: lib.appendingPathComponent("destroyed").path), "Close the MakeMKV decryption context after copying")
        try expect(try String(contentsOf: lib.appendingPathComponent("locator"), encoding: .utf8) == input.root?.path, "Open BDMV with its canonical documented root locator, without shell interpolation")
        try expect(try input.fingerprint() == signature, "Preserve the encrypted BDMV and its backup metadata")
        for failure in ["open-error", "decrypt-error", "garbage"] {
            try mode(failure); let output = area.appendingPathComponent("Failed " + failure)
            try rejects("Reject \(failure) without claiming a decrypted backup") { try BluRayBackup.create(input, kind: .folder, expected: signature, to: output, client: client, worker: helper, runner: ProcessRunner()) { _,_ in } }
            try expect(!fm.fileExists(atPath: output.path), "Do not publish a partial result for " + failure)
        }
        try mode("normal")
        try rejects("Reject output inside the encrypted source") { try BluRayBackup.create(input, kind: .folder, expected: signature, to: source.appendingPathComponent("result"), client: client, worker: helper, runner: ProcessRunner()) { _,_ in } }
        try rejects("Preserve an existing decrypted output") { try BluRayBackup.create(input, kind: .folder, expected: signature, to: folder, client: client, worker: helper, runner: ProcessRunner()) { _,_ in } }
        let link = area.appendingPathComponent("dangling"); try fm.createSymbolicLink(atPath: link.path, withDestinationPath: area.appendingPathComponent("absent").path)
        try rejects("Preserve a dangling destination symlink") { try BluRayBackup.create(input, kind: .folder, expected: signature, to: link, client: client, worker: helper, runner: ProcessRunner()) { _,_ in } }
        let sourceISO = area.appendingPathComponent("Encrypted source.iso")
        try FolderISO.create(from: source, to: sourceISO, runner: ProcessRunner()) { _,_ in }
        let isoInput = try MakeMKVInput.file(sourceISO), isoBefore = SHA256.hash(data: try Data(contentsOf: sourceISO))
        let decryptedISO = area.appendingPathComponent("Decrypted.iso")
        try BluRayBackup.create(isoInput, kind: .iso, expected: isoInput.fingerprint(), to: decryptedISO, client: client, worker: helper, runner: ProcessRunner()) { _,_ in }
        try expect(try FolderISO.revision(decryptedISO) == 0x0250, "Create a decrypted UDF 2.50 ISO from an encrypted ISO")
        let mount = try DiskImages.attach(decryptedISO, runner: ProcessRunner())
        do {
            try BluRayBackup.verify(mount.volume, runner: ProcessRunner()) { _,_ in }
            try expect(!fm.fileExists(atPath: mount.volume.appendingPathComponent("AACS").path), "Decrypted ISO has readable streams and no AACS directory")
            try expect(try Data(contentsOf: mount.volume.appendingPathComponent("BDMV/STREAM/00000.m2ts")) == Data(contentsOf: clear.appendingPathComponent("BDMV/STREAM/00000.m2ts")), "ISO retains the exact decrypted stream payload")
            try DiskImages.detach(mount)
        } catch { try? DiskImages.detach(mount); throw error }
        try expect(SHA256.hash(data: try Data(contentsOf: sourceISO)) == isoBefore, "Preserve the complete encrypted source ISO")
        try expect(try String(contentsOf: lib.appendingPathComponent("locator"), encoding: .utf8) == isoInput.token, "Use the public iso: locator for MakeMKV decryption")
        let borrowed = try DiskImages.attach(sourceISO, runner: ProcessRunner())
        do {
            let borrowedOutput = area.appendingPathComponent("Already mounted backup")
            try BluRayBackup.create(isoInput, kind: .folder, expected: isoInput.fingerprint(), to: borrowedOutput, client: client, worker: helper, runner: ProcessRunner()) { _,_ in }
            try expect(fm.isReadableFile(atPath: borrowed.volume.appendingPathComponent("BDMV/index.bdmv").path), "A successful backup preserves an ISO mounted before the operation")
            try rejects("Reject output inside a mounted source before creating a workspace") {
                try BluRayBackup.create(isoInput, kind: .folder, expected: isoInput.fingerprint(), to: borrowed.volume.appendingPathComponent("Bad output"), client: client, worker: helper, runner: ProcessRunner()) { _,_ in }
            }
            try mode("open-error")
            try rejects("A failed backup from a borrowed ISO publishes no result") {
                try BluRayBackup.create(isoInput, kind: .folder, expected: isoInput.fingerprint(), to: area.appendingPathComponent("Borrowed failure"), client: client, worker: helper, runner: ProcessRunner()) { _,_ in }
            }
            try expect(fm.isReadableFile(atPath: borrowed.volume.appendingPathComponent("BDMV/index.bdmv").path), "A failed backup also preserves the pre-existing source mount")
            try DiskImages.detach(borrowed)
        } catch { try? DiskImages.detach(borrowed); throw error }
        try mode("normal")
        let otherFolder = area.appendingPathComponent("Not a Blu-ray")
        try fm.createDirectory(at: otherFolder, withIntermediateDirectories: false); try Data("ordinary file".utf8).write(to: otherFolder.appendingPathComponent("file.txt"))
        let otherISO = area.appendingPathComponent("Not a Blu-ray.iso")
        try FolderISO.create(from: otherFolder, to: otherISO, runner: ProcessRunner()) { _,_ in }
        let invalidISO = try MakeMKVInput.file(otherISO)
        try rejects("Reject a newly mounted ISO without a BDMV root") {
            try BluRayBackup.create(invalidISO, kind: .folder, expected: invalidISO.fingerprint(), to: area.appendingPathComponent("Invalid ISO output"), client: client, worker: helper, runner: ProcessRunner()) { _,_ in }
        }
        let clearInput = try MakeMKVInput.file(clear), clearOutput = area.appendingPathComponent("Already clear")
        try mode("open-error")
        try BluRayBackup.create(clearInput, kind: .folder, expected: clearInput.fingerprint(), to: clearOutput, client: client, worker: helper, runner: ProcessRunner()) { _,_ in }
        try expect(!fm.fileExists(atPath: lib.appendingPathComponent("started").path), "Already clear streams do not invoke a failing MakeMKV decryption engine")
        try mode("normal")
        let cancelRunner = ProcessRunner(), cancelledISO = area.appendingPathComponent("Cancelled final ISO.iso")
        try rejects("Cancel the final ISO stage after successful decryption") {
            try BluRayBackup.create(input, kind: .iso, expected: signature, to: cancelledISO, client: client, worker: helper, runner: cancelRunner) { value,_ in if value > 0.7 { cancelRunner.cancel() } }
        }
        try expect(!fm.fileExists(atPath: cancelledISO.path), "Cancelled ISO stage never publishes a partial image")
        let drives = try client.drives(runner: ProcessRunner()), physical = MakeMKVInput.physical(drives[0]), physicalFolder = area.appendingPathComponent("Physical backup")
        try BluRayBackup.create(physical, kind: .folder, expected: [], to: physicalFolder, client: client, worker: helper, runner: ProcessRunner()) { _,_ in }
        try expect(try Data(contentsOf: physicalFolder.appendingPathComponent("BDMV/STREAM/00000.m2ts")) == Data(contentsOf: clear.appendingPathComponent("BDMV/STREAM/00000.m2ts")), "Physical drives use --decrypt backup, preserving complete streams")
        let physicalISO = area.appendingPathComponent("Physical.iso")
        try BluRayBackup.create(physical, kind: .iso, expected: [], to: physicalISO, client: client, worker: helper, runner: ProcessRunner()) { _,_ in }
        try expect(try FolderISO.revision(physicalISO) == 0x0250, "Physical-disc backup also creates the final ISO without a second user action")
        let suite="Kino.BackupTests."+UUID().uuidString, defaults=UserDefaults(suiteName:suite)!
        defaults.set(app.path, forKey:"makemkv")
        let model=Library(defaults:defaults,sessionURL:nil,restore:false,previews:false,notifications:false,bluRayWorker:helper)
        defer { defaults.removePersistentDomain(forName:suite) }
        model.makeMKVOutput = .folder; model.inspectMakeMKV(input)
        try await waitFor("Full backup source ready without title extraction") { model.makeMKVJob?.phase == .ready }
        model.engine=nil;model.makeMKVDestination=area;model.makeMKVFolderName="Native backup"
        model.prepareMakeMKVTitles()
        try await waitFor("Full backup completed in Library") { model.makeMKVJob?.phase == .created || model.makeMKVJob?.phase == .failed }
        try expect(model.makeMKVJob?.phase == .created && model.makeMKVJob?.outputs.count == 1, "Native backup needs MakeMKV and does not require MKVToolNix")
        for quit in [false,true] {
            try mode("blocked");model.inspectMakeMKV(input)
            try await waitFor("Cancellation source ready") { model.makeMKVJob?.phase == .ready }
            model.makeMKVFolderName=quit ? "Quit backup" : "Cancel backup";model.prepareMakeMKVTitles()
            try await waitFor("Owned MakeMKV child observed") { fm.fileExists(atPath:lib.appendingPathComponent("child").path) }
            let child=pid_t(try String(contentsOf:lib.appendingPathComponent("child"),encoding:.utf8))!
            let sentinel=Process();sentinel.executableURL=URL(fileURLWithPath:"/bin/sleep");sentinel.arguments=["60"];try sentinel.run()
            if quit { await model.cleanup() } else { model.cancelMakeMKV() }
            try await waitFor("Backup cancellation finishes and releases operation guards") { !model.usingMakeMKV }
            try expect(model.makeMKVJob?.phase == .cancelled && !fm.fileExists(atPath:area.appendingPathComponent(model.makeMKVFolderName).path), "\(quit ? "Normal quit" : "Cancel") discards partial backups")
            var info=proc_bsdinfo();let n=proc_pidinfo(child,PROC_PIDTBSDINFO,0,&info,Int32(MemoryLayout.size(ofValue:info)))
            try expect(n==0 || info.pbi_status==5, "Stop the observed MakeMKV child even during a blocked API call")
            try expect(sentinel.isRunning,"Preserve unrelated running processes");sentinel.terminate();sentinel.waitUntilExit()
        }
        try expect(!(try fm.contentsOfDirectory(atPath:area.path)).contains { $0.hasPrefix(".kino-backup-") || $0.hasPrefix(".kino-iso-") }, "Clean owned temporary backup and ISO workspaces")
        try expect(try input.fingerprint() == signature,"Original BDMV remains unchanged after all success, failure and cancellation paths")
        print("\(count) Blu-ray backup checks passed (synthetic public API and robot CLI; no real disc decryption).")
    }
}
