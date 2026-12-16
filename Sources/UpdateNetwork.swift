import Foundation

/// Public HTTPS requests, with macOS's bundled curl as a fallback for network stacks
/// that cannot reach GitHub. No GitHub CLI, login, curlrc or shell is involved.
struct UpdateNetwork {
    let session: URLSession
    var curl = URL(fileURLWithPath: "/usr/bin/curl")
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        do { return try await session.data(for: request) }
        catch {
            try Task.checkCancellation()
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kino-update-http-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("response")
            let response = try await fallback(request, to: file, maximum: 1024 * 1024)
            return (try Data(contentsOf: file), response)
        }
    }
    func download(from url: URL, to file: URL, maximum: Int64) async throws -> URLResponse {
        let result: (URL, URLResponse)
        do { result = try await session.download(from: url) }
        catch {
            try Task.checkCancellation()
            return try await fallback(URLRequest(url: url), to: file, maximum: maximum)
        }
        defer { try? FileManager.default.removeItem(at: result.0) }
        guard try result.0.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init).map({ $0 <= maximum }) == true else { throw KinoError("The update download is too large.") }
        try FileManager.default.moveItem(at: result.0, to: file)
        return result.1
    }
    private func fallback(_ request: URLRequest, to file: URL, maximum: Int64) async throws -> HTTPURLResponse {
        guard let url = request.url, url.scheme == "https", maximum > 0 else { throw KinoError("Invalid update download.") }
        let runner = ProcessRunner()
        var arguments = ["--disable", "--silent", "--show-error", "--location", "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "15", "--max-time", "180", "--max-filesize", String(maximum), "--output", file.path, "--write-out", "%{http_code}"]
        for name in ["Accept", "User-Agent"] {
            if let value = request.value(forHTTPHeaderField: name) { arguments += ["--header", name + ": " + value] }
        }
        arguments.append(url.absoluteString)
        let executable = curl
        let requestArguments = arguments
        let result = try await withTaskCancellationHandler(operation: {
            let result = try await Task.detached { try runner.run(executable, requestArguments, timeout: 190) }.value
            try Task.checkCancellation()
            return result
        }, onCancel: { runner.cancel() })
        guard result.status == 0, let status = Int(String(decoding: result.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
              (100...599).contains(status),
              try file.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init).map({ $0 <= maximum }) == true,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else {
            throw KinoError("The update download failed. " + String(decoding: result.err, as: UTF8.self))
        }
        return response
    }
}
