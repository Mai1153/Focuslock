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

/// Winziger HTTP-Server nur für 127.0.0.1: zeigt die „Gesperrt“-Seite (Safari öffnet file://-Links im Finder).
public enum LocalHTTP {
    public static let defaultPort: UInt16 = 47373

    public static let page = """
    <!doctype html><html lang="de"><head><meta charset="utf-8"><title>Gesperrt – FocusLock</title>
    <meta name="viewport" content="width=device-width"><style>
    body{font:16px -apple-system,system-ui,sans-serif;display:grid;place-items:center;height:100vh;margin:0;background:#f6f6fb;color:#1b1b2f;text-align:center}
    @media(prefers-color-scheme:dark){body{background:#0f0f1a;color:#ececf7}}h1{font-size:28px;margin:.2em}p{opacity:.7}.i{font-size:56px}</style></head>
    <body><div><div class="i">🔒</div><h1>Gesperrt</h1><p id="t">Diese Seite ist gerade gesperrt.</p></div>
    <script>var n=new URLSearchParams(location.search).get('n');if(n)document.getElementById('t').textContent=n+' ist gerade gesperrt.'</script></body></html>
    """

    public static func serve(port: UInt16) {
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
        let body = Array(page.utf8)
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        let response = Array(head.utf8) + body
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 { continue }
            var tv = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var buf = [UInt8](repeating: 0, count: 2048)
            _ = read(c, &buf, buf.count)
            var off = 0
            while off < response.count {
                let n = response.withUnsafeBufferPointer { write(c, $0.baseAddress! + off, response.count - off) }
                if n <= 0 { break }
                off += n
            }
            close(c)
        }
    }
}
