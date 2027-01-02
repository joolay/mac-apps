import Foundation

/// Prepares a blank or wrong-format SD card for one of your devices: partitions it the way that
/// device expects, then marks it as that device's card so JoolzArcade (and the console) recognise it.
enum CardPrep {
    /// An external, physical disk — never the Mac's own drive.
    struct Disk: Identifiable, Hashable {
        let id: String          // "disk4"
        let name: String        // whatever the card calls itself, or "SD card"
        let sizeBytes: Int64
        var size: String { ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file) }
        var device: String { "/dev/\(id)" }
    }

    private static func plist(_ args: [String]) throws -> [String: Any] {
        let r = try shell("/usr/sbin/diskutil", args)
        guard r.code == 0, let data = r.out.data(using: .utf8),
              let p = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw ArcadeError("diskutil didn't answer as expected.")
        }
        return p
    }

    /// Every external, physical disk plugged in — an SD card in a reader, or the console itself in USB
    /// mass-storage mode. Never the Mac's own internal disk.
    static func disks() throws -> [Disk] {
        let list = try plist(["list", "-plist", "external", "physical"])
        let ids = (list["WholeDisks"] as? [String]) ?? []
        return ids.compactMap { id -> Disk? in
            guard let info = try? plist(["info", "-plist", id]) else { return nil }
            guard (info["Internal"] as? Bool) != true else { return nil }
            let size = (info["TotalSize"] as? Int64) ?? Int64((info["TotalSize"] as? NSNumber)?.int64Value ?? 0)
            let name = (info["MediaName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "SD card"
            return Disk(id: id, name: name, sizeBytes: size)
        }
    }

    /// The partition plan for a device's layout. One entry per partition, in order.
    struct Part { let format: String; let name: String; let size: String }   // size: "128M", "2G", or "R" for the rest

    static func plan(for layout: Layout, exFAT: Bool) -> [Part] {
        let format = exFAT ? "ExFAT" : "MS-DOS FAT32"
        switch layout {
        case .easyroms:
            // The device's own boot files, then a second partition the device (and JoolzArcade) read games from.
            return [Part(format: "MS-DOS FAT32", name: "BOOT", size: "128M"), Part(format: format, name: "EASYROMS", size: "R")]
        case .android, .vamanos, .gamestick:
            return [Part(format: format, name: "ROMS", size: "R")]
        }
    }

    /// Erases the whole disk and lays out the given partitions. Irreversible: everything on the disk is lost.
    /// Returns the new volumes' mount points, in the same order as `parts`.
    static func partition(_ disk: Disk, _ parts: [Part]) throws -> [URL] {
        guard !parts.isEmpty else { throw ArcadeError("Nothing to partition.") }
        var args = [disk.device, "MBR"]
        for p in parts { args += [p.format, p.name, p.size] }
        let r = try shell("/usr/sbin/diskutil", ["partitionDisk"] + args)
        guard r.code == 0 else { throw ArcadeError("Partitioning failed: \(r.out)") }
        // Give the new volumes a moment to mount, then find them by the names we just gave them.
        var found: [String: URL] = [:]
        for _ in 0..<20 where found.count < parts.count {
            for v in Volumes.mounted() where parts.contains(where: { $0.name == v.lastPathComponent }) { found[v.lastPathComponent] = v }
            if found.count < parts.count { Thread.sleep(forTimeInterval: 0.5) }
        }
        return try parts.map { p in
            guard let url = found[p.name] else { throw ArcadeError("Partitioned the card, but \(p.name) didn't mount. Eject and reinsert it, then try Add device.") }
            return url
        }
    }
}
