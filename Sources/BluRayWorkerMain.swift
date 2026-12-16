import Foundation
import Darwin

@main struct BluRayWorkerMain {
    static func main() {
        let args = CommandLine.arguments
        if args == [args[0], "--version"] { print("Kino Blu-ray worker 1"); return }
        guard args.count == 6, args[1] == "--backup" else { fputs("Use Kino to create a Blu-ray backup.\n", stderr); exit(2) }
        let runner = ProcessRunner()
        // Gracefully stop file I/O. ProcessRunner also stops only the worker's
        // observed MakeMKV descendants if an external API call is blocked.
        signal(SIGTERM, SIG_IGN)
        let cancellation = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        cancellation.setEventHandler { runner.cancel() }; cancellation.resume()
        do {
            try BluRayFileWorker.copy(library: URL(fileURLWithPath: args[2]), locator: args[3], root: URL(fileURLWithPath: args[4]),
                                     output: URL(fileURLWithPath: args[5]), runner: runner) { value, text in
                BluRayWorkerEvent(progress: value, status: text).emit()
            }
        } catch {
            fputs((error is CancellationError ? "Backup cancelled.\n" : error.localizedDescription + "\n"), stderr); exit(1)
        }
        cancellation.cancel()
    }
}
