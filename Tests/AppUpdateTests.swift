import Foundation

final class UpdateProtocol: URLProtocol {
    static var data = Data()
    static var code = 200
    static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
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
        let stopped = AppUpdateController(defaults: defaults, session: session, currentVersion: "1.14.7")
        stopped.check()
        await stopped.stopForQuit()
        try expect(!stopped.busy && stopped.available == nil && stopped.issue == nil, "Normal quit cancels and awaits an update check")
        print("\(count) app update checks passed")
    }
}
