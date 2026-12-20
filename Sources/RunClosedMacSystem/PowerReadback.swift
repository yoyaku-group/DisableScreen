import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Read-only power/lid state (no mutation). Mirrors the Python tri-state (A10):
/// nil = unknown, never silently OFF.
public enum PowerReadback {
    /// disablesleep flag from `pmset -g`. true/false, or nil if undeterminable.
    public static func lidStayAwake() -> Bool? {
        guard let out = run("/usr/bin/pmset", ["-g"]) else { return nil }
        return parseLidStayAwake(out)
    }

    /// Pure parser — unit-tested. `pmset -g` separates key and value with one
    /// or more TABS (` SleepDisabled\t\t1`); the original `split(separator: " ")`
    /// never matched, so the readback reported `false` even while the flag was
    /// ON, and every lid toggle looked broken (live finding 2026-09-20).
    /// Split on any whitespace run instead.
    static func parseLidStayAwake(_ output: String) -> Bool? {
        for line in output.split(separator: "\n") {
            let s = line.trimmingCharacters(in: .whitespaces)
            guard s.hasPrefix("SleepDisabled") else { continue }
            let fields = s.split(whereSeparator: \.isWhitespace)
            guard let value = fields.last else { return nil }
            return value == "1"
        }
        return nil  // key absent → unknown, not false
    }

    /// Bound the read even if pmset or its logging stalls. Files, unlike pipes,
    /// cannot fill up and deadlock a child while its parent waits for exit.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 3) -> String? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { return nil }
        defer { try? FileManager.default.removeItem(at: directory) }
        let outputURL = directory.appendingPathComponent("stdout")
        let errorURL = directory.appendingPathComponent("stderr")
        guard FileManager.default.createFile(atPath: outputURL.path, contents: nil),
              FileManager.default.createFile(atPath: errorURL.path, contents: nil),
              let output = try? FileHandle(forWritingTo: outputURL),
              let errors = try? FileHandle(forWritingTo: errorURL) else { return nil }
        defer { try? output.close(); try? errors.close() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = output
        p.standardError = errors
        let finished = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in finished.signal() }
        do {
            try p.run()
        } catch { return nil }
        guard finished.wait(timeout: .now() + timeout) == .success else {
            kill(p.processIdentifier, SIGKILL)
            return nil
        }
        guard p.terminationStatus == 0,
              let reader = try? FileHandle(forReadingFrom: outputURL) else { return nil }
        defer { try? reader.close() }
        guard let data = try? reader.read(upToCount: 1_048_576) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
