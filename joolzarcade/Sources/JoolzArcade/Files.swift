import Foundation

/// File copying that never carries over a "locked" (read-only) mark from a card.
enum Files {
    static func unlock(_ url: URL) { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path) }

    static func remove(_ url: URL) throws {
        unlock(url)
        try FileManager.default.removeItem(at: url)
    }

    /// Copies the contents only, replacing what is there.
    static func copy(_ from: URL, _ to: URL) throws {
        if FileManager.default.fileExists(atPath: to.path) { try remove(to) }
        guard copyfile(from.path, to.path, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
            let reason = String(cString: strerror(errno))
            throw ArcadeError("Couldn't copy \(from.lastPathComponent) to \(to.deletingLastPathComponent().path): \(reason)")
        }
    }
}
