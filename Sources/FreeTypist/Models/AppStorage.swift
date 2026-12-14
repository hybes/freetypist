import Foundation
import Darwin

/// Allows tests and development runs to keep their data separate from the user's profile.
enum AppStorage {
    static var defaults: UserDefaults {
        if let suite = ProcessInfo.processInfo.environment["FREETYPIST_DEFAULTS_SUITE"] {
            return UserDefaults(suiteName: suite)!
        }
        return .standard
    }

    static var isIsolated: Bool {
        ProcessInfo.processInfo.environment["FREETYPIST_DATA_DIRECTORY"] != nil
    }

    static var directory: URL {
        let directory: URL
        if let path = ProcessInfo.processInfo.environment["FREETYPIST_DATA_DIRECTORY"] {
            directory = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("FreeTypist", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    /// Create a private file before writing any bytes, including on systems with a permissive umask.
    /// Replacing it in the same directory is atomic and leaves a previous save intact on failure.
    static func writePrivateJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try JSONEncoder().encode(value)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { Darwin.unlink(temporary.path) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
        guard Darwin.rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
