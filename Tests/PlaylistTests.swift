import Foundation
import CryptoKit

@main struct PlaylistTests {
    static var count = 0
    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw KinoError("FAIL: " + message) }
        count += 1; print("PASS: " + message); fflush(stdout)
    }
    static func payload(_ file: URL, type: String) throws -> Data {
        let data = try Data(contentsOf: file)
        guard type == "subtitles" else { return data }
        // SUP stores the MKV timestamps in every segment header. Compare the
        // actual PGS segments separately from their intentionally shifted clock.
        let bytes = [UInt8](data); var cursor = 0, result = Data()
        while cursor < bytes.count {
            guard cursor + 13 <= bytes.count, bytes[cursor] == 0x50, bytes[cursor + 1] == 0x47 else { throw KinoError("Invalid extracted PGS") }
            let length = Int(bytes[cursor + 11]) * 256 + Int(bytes[cursor + 12])
            guard cursor + 13 + length <= bytes.count else { throw KinoError("Incomplete extracted PGS") }
            result.append(contentsOf: bytes[(cursor + 10)..<(cursor + 13 + length)])
            cursor += 13 + length
        }
        return result
    }
    static func main() throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1])
        let engine = try Engine.discover(chosen: nil), runner = ProcessRunner()
        let extract = engine.url.deletingLastPathComponent().appendingPathComponent("mkvextract")
        for name in ["Late Tracks Disc", "Multi Late Tracks Disc", "Late Subtitle Disc", "Trimmed Late Tracks Disc"] {
            let source = base.appendingPathComponent("\(name)/BDMV/PLAYLIST/00004.mpls")
            let hash = SHA256.hash(data: try Data(contentsOf: source))
            let raw = try engine.identifyRaw(source, runner: runner)
            try expect(raw.tracks.allSatisfy { $0.type == "video" }, "\(name): reproduce engine video-only identification")
            let found = try engine.identify(source, runner: runner)
            try expect(found.tracks.filter { $0.type == "audio" }.count == 2 && found.tracks.filter { $0.type == "subtitles" }.count == 1, "\(name): all later audio and PGS tracks are discovered")
            guard let plan = found.playlistPlan else { throw KinoError("Missing playlist plan") }
            let workspace = try PlaylistTrackWorkspace(source: source, data: plan.sourceData)
            defer { workspace.cleanup() }
            var title = MediaTitle(id: source.path, url: source, duration: found.duration, bytes: found.bytes, clips: found.clips, isPlaylist: true, outputName: name)
            title.tracks = found.tracks; title.playlistPlan = plan
            let output = base.appendingPathComponent("\(name).mkv")
            let result = try engine.remux(title, output: output, runner: runner)
            if result.status != 0 { print(result.text); fflush(stdout) }
            try expect(result.status == 0, "\(name): mixed-layout playlist remux succeeds without warnings")
            let made = try engine.identify(output, runner: runner)
            try expect(made.tracks.filter { $0.type == "video" }.count == 1 && made.tracks.filter { $0.type == "audio" }.count == 2 && made.tracks.filter { $0.type == "subtitles" }.count == 1, "\(name): output includes every selected track exactly once")
            try expect(abs(made.duration - found.duration) < 0.1, "\(name): full video duration and original in/out points retained")
            let baseline = base.appendingPathComponent("\(name)-video-baseline.mkv")
            let videoResult = try runner.run(engine.url, ["--output", baseline.path, "--no-audio", "--no-subtitles", source.path])
            guard videoResult.status == 0 else { throw KinoError(videoResult.text) }
            let baseInfo = try engine.identify(baseline, runner: runner)
            try expect(made.chapters == baseInfo.chapters && made.chapters > 0, "\(name): original chapters preserved without duplication")
            for (file, id, target) in [(baseline, baseInfo.tracks.first { $0.type == "video" }!.id, "before.h264"), (output, made.tracks.first { $0.type == "video" }!.id, "after.h264")] {
                let r = try runner.run(extract, [file.path, "tracks", "\(id):\(base.appendingPathComponent(target).path)"])
                guard r.status == 0 else { throw KinoError(r.text) }
            }
            try expect(SHA256.hash(data: Data(contentsOf: base.appendingPathComponent("before.h264"))) == SHA256.hash(data: Data(contentsOf: base.appendingPathComponent("after.h264"))), "\(name): entire ordered video payload stays byte-identical")
            for first in Set(plan.bindings.filter { $0.firstItem > 0 }.map(\.firstItem)).sorted() {
                let suffix = try workspace.suffix(startingAt: first)
                let control = base.appendingPathComponent("\(name)-suffix-\(first).mkv")
                var controlArgs = ["--output", control.path, "--no-video", "--no-chapters"]
                let group = plan.bindings.filter { $0.firstItem == first }
                if !group.contains(where: { $0.track.type == "audio" }) { controlArgs += ["--no-audio"] }
                if !group.contains(where: { $0.track.type == "subtitles" }) { controlArgs += ["--no-subtitles"] }
                let controlResult = try runner.run(engine.url, controlArgs + [suffix.path])
                guard controlResult.status == 0 else { throw KinoError(controlResult.text) }
                let controlInfo = try engine.identifyRaw(control, runner: runner, requireVideo: false)
                let suffixInfo = try engine.identifyRaw(suffix, runner: runner, requireVideo: false)
                for binding in plan.bindings where binding.firstItem == first {
                    let wanted = title.tracks.first { $0.id == binding.logicalID }!
                    let position = title.tracks.filter { $0.type == wanted.type }.firstIndex { $0.id == wanted.id }!
                    let dest = made.tracks.filter { $0.type == wanted.type }[position]
                    let sourcePosition = suffixInfo.tracks.filter { $0.type == wanted.type }.firstIndex { binding.matches($0) }!
                    let sourceTrack = controlInfo.tracks.filter { $0.type == wanted.type }[sourcePosition]
                    try expect(dest.language == sourceTrack.language && dest.isForced == sourceTrack.isForced && dest.isDefault == sourceTrack.isDefault, "\(name): \(wanted.type) language and flags preserved")
                    let before = base.appendingPathComponent("before.raw"), after = base.appendingPathComponent("after.raw")
                    for (file, track, path) in [(control, sourceTrack, before), (output, dest, after)] {
                        let r = try runner.run(extract, [file.path, "tracks", "\(track.id):\(path.path)"])
                        guard r.status == 0 else { throw KinoError(r.text) }
                    }
                    try expect(SHA256.hash(data: payload(before, type: wanted.type)) == SHA256.hash(data: payload(after, type: wanted.type)), "\(name): \(wanted.type) PID \(wanted.streamID ?? -1) stays lossless")
                    let tsBefore = base.appendingPathComponent("before-times.txt"), tsAfter = base.appendingPathComponent("after-times.txt")
                    for (file, track, path) in [(control, sourceTrack, tsBefore), (output, dest, tsAfter)] {
                        let r = try runner.run(extract, [file.path, "timestamps_v2", "\(track.id):\(path.path)"])
                        guard r.status == 0 else { throw KinoError(r.text) }
                    }
                    let a = try String(contentsOf: tsBefore, encoding: .utf8).split(separator: "\n").compactMap { Double($0) }
                    let b = try String(contentsOf: tsAfter, encoding: .utf8).split(separator: "\n").compactMap { Double($0) }
                    let offset = workspace.playlist.items.prefix(first).reduce(0.0) { $0 + $1.duration } * 1000
                    try expect(!a.isEmpty && a.count == b.count && zip(a,b).allSatisfy { abs($0.1 - $0.0 - offset) <= 1 }, "\(name): every \(wanted.type) timestamp keeps its original offset")
                }
            }
            let audioIDs = title.tracks.filter { $0.type == "audio" }.map(\.id)
            for i in title.tracks.indices where title.tracks[i].id == audioIDs[0] { title.tracks[i].included = false }
            title.keepChapters = false
            let filtered = base.appendingPathComponent("\(name)-filtered.mkv")
            let filteredResult = try engine.remux(title, output: filtered, runner: runner)
            try expect(filteredResult.status <= 1, "\(name): individually filtered helper tracks can be remuxed")
            let filteredInfo = try engine.identify(filtered, runner: runner)
            try expect(filteredInfo.tracks.filter { $0.type == "audio" }.count == 1 && filteredInfo.tracks.filter { $0.type == "subtitles" }.count == 1 && filteredInfo.chapters == 0, "\(name): audio filtering and chapter deselection respected")
            for i in title.tracks.indices where title.tracks[i].type != "video" { title.tracks[i].included = false }
            let silent = base.appendingPathComponent("\(name)-silent.mkv")
            let silentResult = try engine.remux(title, output: silent, runner: runner)
            try expect(silentResult.status == 0 && (try engine.identify(silent, runner: runner)).tracks.count == 1, "\(name): deselecting audio and subtitles still works")
            try expect(SHA256.hash(data: Data(contentsOf: source)) == hash, "\(name): source playlist never modified")
        }
        print("\(count) mixed-playlist checks passed")
    }
}
