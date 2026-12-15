import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Minimaler Unix-Socket-Transport: eine JSON-Zeile hin, eine JSON-Zeile zurück.
public enum UnixSocket {
    public static let defaultPath = "/var/run/focuslock.sock"

    private static func makeAddr(_ path: String) -> (sockaddr_un, socklen_t)? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        #if canImport(Darwin)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        let bytes = Array(path.utf8CString)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count <= cap else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = UInt8(bitPattern: b) }
        }
        return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }

    private static func newSocket() -> Int32 {
        #if os(Linux)
        return socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
        return socket(AF_UNIX, SOCK_STREAM, 0)
        #endif
    }

    private static func readLine(_ fd: Int32, limit: Int = 4_000_000) -> Data? {
        var data = Data(); var buf = [UInt8](repeating: 0, count: 4096)
        while data.count < limit {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { return data.isEmpty ? nil : data }
            if let i = buf[0..<n].firstIndex(of: 10) { data.append(contentsOf: buf[0..<i]); return data }
            data.append(contentsOf: buf[0..<n])
        }
        return nil
    }

    private static func writeAll(_ fd: Int32, _ data: Data) {
        var d = data; d.append(10)
        d.withUnsafeBytes { p in
            var off = 0
            while off < d.count {
                let n = write(fd, p.baseAddress! + off, d.count - off)
                if n <= 0 { return }
                off += n
            }
        }
    }

    // MARK: Client
    public static func send(_ req: Request, path: String = defaultPath) -> Response? {
        guard let (addr0, len) = makeAddr(path) else { return nil }
        var addr = addr0
        let fd = newSocket()
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) } }
        guard rc == 0, let body = try? JSONEncoder().encode(req) else { return nil }
        writeAll(fd, body)
        guard let line = readLine(fd) else { return nil }
        return try? JSONDecoder().decode(Response.self, from: line)
    }

    // MARK: Server
    /// Blockiert; ruft `handler` für jede Verbindung nacheinander auf.
    public static func serve(path: String = defaultPath, mode: mode_t = 0o666, handler: @escaping (Request) -> Response) {
        unlink(path)
        guard let (addr0, len) = makeAddr(path) else { return }
        var addr = addr0
        let fd = newSocket()
        guard fd >= 0 else { return }
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        guard rc == 0 else { perror("bind"); return }
        chmod(path, mode)
        listen(fd, 16)
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 { continue }
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            if let line = readLine(c) {
                let resp: Response
                if let req = try? JSONDecoder().decode(Request.self, from: line) { resp = handler(req) }
                else { resp = Response(ok: false, error: "Ungültige Anfrage") }
                if let out = try? JSONEncoder().encode(resp) { writeAll(c, out) }
            }
            close(c)
        }
    }
}

public struct HTTPRequest {
    public var method: String
    public var path: String
    public var query: [String: String]
    public var headers: [String: String]   // Schlüssel kleingeschrieben
}

public struct HTTPResponse {
    public var status: Int
    public var contentType: String
    public var body: Data
    public init(status: Int = 200, contentType: String = "text/html; charset=utf-8", body: Data) {
        self.status = status; self.contentType = contentType; self.body = body
    }
    public init(status: Int = 200, html: String) { self.init(status: status, body: Data(html.utf8)) }
    public static func json<T: Encodable>(_ v: T, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: (try? JSONEncoder().encode(v)) ?? Data("{}".utf8))
    }
}

/// Winziger HTTP-Server nur für 127.0.0.1: liefert die Entsperr-Seite (Safari öffnet file://-Links im Finder).
public enum LocalHTTP {
    public static let defaultPort: UInt16 = 47373

    static func parse(_ raw: [UInt8]) -> HTTPRequest? {
        guard let text = String(bytes: raw, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2 else { return nil }
        let target = String(first[1])
        var path = target; var query: [String: String] = [:]
        if let i = target.firstIndex(of: "?") {
            path = String(target[..<i])
            var c = URLComponents(); c.query = String(target[target.index(after: i)...])
            for item in c.queryItems ?? [] { query[item.name] = item.value ?? "" }
        }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        return HTTPRequest(method: String(first[0]), path: path, query: query, headers: headers)
    }

    public static func serve(port: UInt16, handler: @escaping (HTTPRequest) -> HTTPResponse) {
        #if os(Linux)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { return }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard rc == 0 else { close(fd); return }
        listen(fd, 16)
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 { continue }
            var tv = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var raw = [UInt8](); var buf = [UInt8](repeating: 0, count: 4096)
            while raw.count < 32768 {
                let n = read(c, &buf, buf.count)
                if n <= 0 { break }
                raw.append(contentsOf: buf[0..<n])
                if raw.count >= 4, raw.suffix(4) == [13, 10, 13, 10] { break }
                if let r = String(bytes: raw, encoding: .utf8), r.contains("\r\n\r\n") { break }
            }
            let res: HTTPResponse = parse(raw).map(handler) ?? HTTPResponse(status: 400, html: "Bad request")
            let reason = res.status == 200 ? "OK" : (res.status == 403 ? "Forbidden" : (res.status == 404 ? "Not Found" : "Error"))
            let head = "HTTP/1.1 \(res.status) \(reason)\r\nContent-Type: \(res.contentType)\r\nContent-Length: \(res.body.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
            let out = Array(head.utf8) + Array(res.body)
            var off = 0
            while off < out.count {
                let n = out.withUnsafeBufferPointer { write(c, $0.baseAddress! + off, out.count - off) }
                if n <= 0 { break }
                off += n
            }
            close(c)
        }
    }
}
