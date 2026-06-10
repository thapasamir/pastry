import Foundation

/// Lightweight file logger for diagnosing the live UI. Appends to
/// `~/.pastry/ui-debug.log`, which can be read while the app runs normally —
/// unlike NSLog, which is swallowed when the app is launched via `open`.
///
/// Temporary diagnostic scaffolding; remove once the UI refresh is confirmed.
enum DebugLog {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".pastry/ui-debug.log")

    static func write(_ message: String) {
        let line = "\(Date()) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            fm.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        handle.write(data)
    }
}
