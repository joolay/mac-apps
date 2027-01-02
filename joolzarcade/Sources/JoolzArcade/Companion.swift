import CryptoKit
import Darwin
import Foundation

/// The console's card reached over Wi-Fi through the companion app (see companion/).
struct WifiStore: Store {
    let host: String
    let port: UInt16
    let token: String
    var title: String { "Console over Wi-Fi (\(host))" }
    var patience = 60    // seconds to wait for a reply

    func exists(_ rel: String) throws -> Bool { try request("EXISTS", rel).data == Data("YES".utf8) }
    func get(_ rel: String, to local: URL) throws {
        FileManager.default.createFile(atPath: local.path, contents: nil)
        let file = try FileHandle(forWritingTo: local)
        defer { try? file.close() }
        _ = try request("GET", rel, into: file)
    }
    func put(_ local: URL, to rel: String) throws { _ = try request("PUT", rel, from: local) }
    func delete(_ rel: String) throws { _ = try request("DELETE", rel) }

    func info() throws -> (version: String, writable: Bool) {
        let text = String(decoding: try request("INFO", "").data, as: UTF8.self)
        let fields = Dictionary(text.split(separator: ";").compactMap { pair -> (String, String)? in
            let p = pair.split(separator: "=", maxSplits: 1).map(String.init)
            return p.count == 2 ? (p[0], p[1]) : nil
        }, uniquingKeysWith: { a, _ in a })
        return (fields["version"] ?? "?", fields["writable"] == "yes")
    }

    func reloadMenu() throws { _ = try request("RELOAD", "") }

    func restoreLauncher() throws {
        var slow = self
        slow.patience = 600    // installing takes minutes on this console
        _ = try slow.request("RESTORE", "")
    }

    func crashReport() throws -> String { String(decoding: try request("CRASH", "").data, as: UTF8.self) }

    // MARK: The connection

    private func connect() throws -> Int32 {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { throw ArcadeError("\(host) isn't a network address.") }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ArcadeError("Couldn't open a network connection.") }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: patience, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        // Give up after 5 seconds if the console doesn't answer.
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let started = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var ok = started == 0
        var reason = ok ? 0 : errno
        if !ok && reason == EINPROGRESS {
            var wait = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            let answered = poll(&wait, 1, 5000) == 1 && getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0
            ok = answered && error == 0
            reason = answered ? error : ETIMEDOUT
        }
        guard ok else { close(fd); throw ArcadeError("Couldn't connect to the console at \(host):\(port). \(Self.why(reason))") }
        _ = fcntl(fd, F_SETFL, flags)
        return fd
    }

    static func why(_ code: Int32) -> String {
        switch code {
        case EHOSTUNREACH, EHOSTDOWN, ENETUNREACH, EPERM:
            return "The Mac can't find the console on the network (error \(code)). Install the companion again by cable. If that doesn't help, check System Settings → Privacy & Security → Local Network."
        case ECONNREFUSED: return "The console answered but the companion isn't listening (error \(code)). Restart the console, or install the companion again."
        case ETIMEDOUT: return "No answer in 5 seconds (error \(code)). Wake the console and check it's on the same Wi-Fi."
        default: return "\(String(cString: strerror(code))) (error \(code))."
        }
    }

    private func send(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var done = 0
            while done < raw.count {
                let n = Darwin.send(fd, raw.baseAddress! + done, raw.count - done, 0)
                guard n > 0 else { throw ArcadeError("The connection to the console was lost.") }
                done += n
            }
        }
    }

    private func receive(_ fd: Int32, _ most: Int) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: most)
        let n = recv(fd, &buffer, most, 0)
        guard n > 0 else { throw ArcadeError("The connection to the console was lost.") }
        return Data(buffer[0..<n])
    }

    private func line(_ fd: Int32) throws -> String {
        var out = Data()
        while true {
            let byte = try receive(fd, 1)
            if byte.first == 10 { return String(decoding: out, as: UTF8.self) }
            out.append(byte)
            if out.count > 8000 { throw ArcadeError("That isn't the JoolzArcade companion.") }
        }
    }

    private func request(_ command: String, _ rel: String, from: URL? = nil, into: FileHandle? = nil) throws -> (data: Data, length: Int) {
        let fd = try connect()
        defer { close(fd) }
        let hello = try line(fd).split(separator: " ")
        guard hello.count == 2, hello[0] == "JA1" else { throw ArcadeError("That isn't the JoolzArcade companion.") }
        let path = rel.isEmpty ? "-" : Data(rel.utf8).map { String(format: "%02x", $0) }.joined()
        let length = try from.map { (try FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber)?.intValue ?? 0 } ?? 0
        let signed = "\(hello[1])\n\(command) \(path) \(length)"
        let code = HMAC<SHA256>.authenticationCode(for: Data(signed.utf8), using: SymmetricKey(data: Data(token.utf8)))
        try send(fd, Data("\(command) \(path) \(length) \(code.map { String(format: "%02x", $0) }.joined())\n".utf8))
        if let from {
            let file = try FileHandle(forReadingFrom: from)
            defer { try? file.close() }
            while let chunk = try file.read(upToCount: 65536), !chunk.isEmpty { try send(fd, chunk) }
        }
        let reply = try line(fd)
        guard reply.hasPrefix("OK "), let size = Int(reply.dropFirst(3)) else {
            throw ArcadeError("The console said: \(reply.hasPrefix("ERR ") ? String(reply.dropFirst(4)) : reply)")
        }
        var data = Data(), got = 0
        while got < size {
            let chunk = try receive(fd, min(65536, size - got))
            got += chunk.count
            if let into { try into.write(contentsOf: chunk) } else { data.append(chunk) }
        }
        return (data, got)
    }
}

/// Listens for the companion's "I'm here" messages.
enum Beacon {
    static func listen(_ found: @escaping (String, UInt16) -> Void) {
        Thread.detachNewThread {
            let fd = socket(AF_INET, SOCK_DGRAM, 0)
            guard fd >= 0 else { return }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = UInt16(47850).bigEndian
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bound == 0 else { close(fd); return }
            var buffer = [UInt8](repeating: 0, count: 200)
            while true {
                var from = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) }
                }
                guard n > 0 else { Thread.sleep(forTimeInterval: 1); continue }
                let words = String(decoding: buffer[0..<n], as: UTF8.self).split(separator: " ")
                guard words.count >= 2, words[0] == "JOOLZ1", let port = UInt16(words[1]) else { continue }
                var name = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &from.sin_addr, &name, socklen_t(INET_ADDRSTRLEN))
                found(String(cString: name), port)
            }
        }
    }
}
