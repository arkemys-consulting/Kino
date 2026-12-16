import Foundation

final class UpdateProtocol: URLProtocol {
    static var data = Data()
    static var code = 200
    static var failNetwork = false
    static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        if Self.failNetwork { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct AppUpdateTests {
    static var count = 0
    static func expect(_ yes: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try yes() else { throw KinoError("FAIL: " + label) }; count += 1; print("PASS: " + label)
    }
    static func metadata(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var value: [String: Any] = ["tag_name": "v1.15.0", "draft": false, "prerelease": false, "body": "- Updates in Kino.", "assets": [["name": "Kino-1.15.0-arm64.zip", "size": 200, "digest": "sha256:" + String(repeating: "a", count: 64)], ["name": "Kino-1.15.0-arm64.zip.sha256", "size": 100]]]
        edit(&value); return try JSONSerialization.data(withJSONObject: value)
    }
    @MainActor static func wait(_ model: AppUpdateController) async throws {
        let end = Date().addingTimeInterval(5)
        while model.busy && Date() < end { try await Task.sleep(nanoseconds: 1_000_000) }
        try expect(!model.busy, "Update request finishes")
    }
    @MainActor static func main() async throws {
        let release = try PublicAppRelease.decode(metadata())
        try expect(try release.release.version == KinoVersion("1.15.0"), "Decode real public GitHub REST field names")
        try expect(try release.assetURL("Kino-1.15.0-arm64.zip").absoluteString == "https://github.com/arkemys-consulting/Kino/releases/download/v1.15.0/Kino-1.15.0-arm64.zip", "Download is pinned to the capitalized public repository")
        for edit: (inout [String: Any]) -> Void in [
            { $0["draft"] = true }, { $0["prerelease"] = true }, { $0["tag_name"] = "v../../other" },
            { $0["assets"] = [] },
            { var a = $0["assets"] as! [[String: Any]]; a.append(a[0]); $0["assets"] = a },
            { var a = $0["assets"] as! [[String: Any]]; a[0]["size"] = 999_999_999; $0["assets"] = a },
            { var a = $0["assets"] as! [[String: Any]]; a[0]["digest"] = "invalid"; $0["assets"] = a }
        ] {
            do { _ = try PublicAppRelease.decode(metadata(edit)); throw KinoError("Unsafe metadata accepted") }
            catch let e as KinoError where e.localizedDescription == "Unsafe metadata accepted" { throw e }
            catch { count += 1; print("PASS: Unsafe release metadata rejected") }
        }
        let suite = "KinoUpdateTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [UpdateProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        UpdateProtocol.data = try metadata()
        let model = AppUpdateController(defaults: defaults, session: session, currentVersion: "1.14.7")
        try expect(model.automatic, "Automatic checks default to enabled")
        model.check(manual: false); try await wait(model)
        try expect(model.available != nil && model.isPresented, "A newer release opens the popup")
        try expect(UpdateProtocol.requests.last!.url == PublicAppRelease.apiURL && UpdateProtocol.requests.last!.value(forHTTPHeaderField: "Authorization") == nil, "Public update check does not need a GitHub account or token")
        let same = AppUpdateController(defaults: defaults, session: session, currentVersion: "1.15.0")
        same.check(manual: false); try await wait(same)
        try expect(same.available == nil && !same.isPresented, "The current release never prompts for an update")
        let newer = AppUpdateController(defaults: defaults, session: session, currentVersion: "1.16.0")
        newer.check(manual: false); try await wait(newer)
        try expect(newer.available == nil, "A newer installed version is never downgraded")
        model.automatic = false
        let before = UpdateProtocol.requests.count
        model.checkAutomatically(); try expect(UpdateProtocol.requests.count == before, "Disabled automatic checks make no network request")
        try expect(!AppUpdateController(defaults: defaults, session: session).automatic, "Automatic-check preference persists")
        model.automatic = true
        model.checkAutomatically(); try await wait(model)
        let daily = UpdateProtocol.requests.count
        model.checkAutomatically(); try expect(UpdateProtocol.requests.count == daily, "Startup checks run at most once per 24 hours")
        UpdateProtocol.code = 403
        let failed = AppUpdateController(defaults: defaults, session: session, currentVersion: "1.14.7")
        failed.check(manual: false); try await wait(failed)
        try expect(failed.issue != nil && !failed.isPresented, "Background rate-limit errors stay silent")
        failed.check(); try await wait(failed)
        try expect(failed.issue != nil && failed.isPresented, "Manual failures remain visible and retryable")
        UpdateProtocol.code = 404
        failed.check(); try await wait(failed)
        try expect(failed.available == nil && failed.issue == nil, "A repository without a release is handled safely")
        let fallbackFolder = FileManager.default.temporaryDirectory.appendingPathComponent("kino-fallback-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: fallbackFolder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fallbackFolder) }
        let fixture = try metadata()
        try fixture.write(to: fallbackFolder.appendingPathComponent("response.json"))
        let executable = fallbackFolder.appendingPathComponent("curl-standin.py")
        let script = """
        #!/usr/bin/env python3
        import sys, pathlib, os, time, json
        root = pathlib.Path(__file__).parent
        args = sys.argv[1:]
        (root / "arguments.json").write_text(json.dumps(args))
        if (root / "sleep").exists():
            (root / "started").write_text(str(os.getpid()))
            time.sleep(20)
        pathlib.Path(args[args.index("--output") + 1]).write_bytes((root / "response.json").read_bytes())
        print("200", end="")
        """
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        UpdateProtocol.failNetwork = true
        let recovery = AppUpdateController(defaults: defaults, session: session, currentVersion: "1.14.7", fallback: executable)
        recovery.check(manual: false); try await wait(recovery)
        try expect(recovery.available != nil && recovery.issue == nil, "A native network failure recovers through the macOS transport")
        let arguments = try JSONSerialization.jsonObject(with: Data(contentsOf: fallbackFolder.appendingPathComponent("arguments.json"))) as! [String]
        try expect(arguments.first == "--disable" && arguments.contains("--proto-redir") && arguments.contains("=https") && !arguments.contains("--insecure") && !arguments.contains(where: { $0.contains("Authorization") }), "Fallback ignores curlrc, keeps TLS verification and HTTPS redirects, and sends no credentials")
        let downloaded = fallbackFolder.appendingPathComponent("download")
        let network = UpdateNetwork(session: session, curl: executable)
        _ = try await network.download(from: PublicAppRelease.apiURL, to: downloaded, maximum: 4096)
        try expect(try Data(contentsOf: downloaded) == fixture, "Archive downloads use the same cancellable fallback")
        let limited = fallbackFolder.appendingPathComponent("limited")
        do { _ = try await network.download(from: PublicAppRelease.apiURL, to: limited, maximum: 1); throw KinoError("Oversized data accepted") }
        catch let e as KinoError where e.localizedDescription == "Oversized data accepted" { throw e }
        catch { count += 1; print("PASS: Oversized fallback downloads rejected") }
        try Data().write(to: fallbackFolder.appendingPathComponent("sleep"))
        let running = AppUpdateController(defaults: defaults, session: session, currentVersion: "1.14.7", fallback: executable)
        running.check(manual: false)
        let started = fallbackFolder.appendingPathComponent("started")
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: started.path) && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        try expect(FileManager.default.fileExists(atPath: started.path), "Cancellation test observes its own active network subprocess")
        let pid = Int32(try String(contentsOf: started, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
        await running.stopForQuit()
        try expect(!running.busy && running.issue == nil && kill(pid, 0) != 0, "Normal quit cancels and awaits the observed network subprocess")
        UpdateProtocol.failNetwork = false
        let stopped = AppUpdateController(defaults: defaults, session: session, currentVersion: "1.14.7")
        stopped.check()
        await stopped.stopForQuit()
        try expect(!stopped.busy && stopped.available == nil && stopped.issue == nil, "Normal quit cancels and awaits an update check")
        print("\(count) app update checks passed")
    }
}
