#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Dispatch

/// A connected IPv4 UDP socket whose reads are delivered on a dispatch queue.
///
/// Plain BSD sockets rather than Network.framework so the same code builds
/// and is tested on Linux, and so the per-datagram overhead stays minimal
/// for the scope stream.
final class UDPSocket: @unchecked Sendable {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private let fd: Int32
    private let queue: DispatchQueue
    private var source: DispatchSourceRead?
    private var closed = false

    /// Resolves `host` (name or dotted IPv4) and connects to `port`.
    init(host: String, port: UInt16, queue: DispatchQueue) throws {
        self.queue = queue

        var hints = addrinfo()
        hints.ai_family = AF_INET
        #if canImport(Darwin)
        hints.ai_socktype = SOCK_DGRAM
        #else
        hints.ai_socktype = Int32(SOCK_DGRAM.rawValue)
        #endif

        var result: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, String(port), &hints, &result)
        guard rc == 0, let info = result else {
            throw Failure(description: "Cannot resolve \(host): \(String(cString: gai_strerror(rc)))")
        }
        defer { freeaddrinfo(result) }

        let s = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        guard s >= 0 else { throw Failure(description: "socket(): \(Self.errorString(errno))") }

        guard posixConnect(s, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 else {
            let e = errno
            posixClose(s)
            throw Failure(description: "Cannot reach \(host): \(Self.errorString(e))")
        }

        _ = fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK)
        fd = s
    }

    deinit {
        if source == nil, !closed { posixClose(fd) }
    }

    /// Local UDP port chosen by the system.
    var localPort: UInt16 {
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let rc = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        return rc == 0 ? UInt16(bigEndian: addr.sin_port) : 0
    }

    /// Starts delivering datagrams. `onError` receives errno values from
    /// recv (for example ECONNREFUSED when nothing listens on the port).
    /// Must be called on `queue`.
    func start(onReceive: @escaping ([UInt8]) -> Void, onError: @escaping (Int32) -> Void) {
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let fd = self.fd
        var buffer = [UInt8](repeating: 0, count: 65536)
        src.setEventHandler {
            while true {
                let n = buffer.withUnsafeMutableBytes { posixRecv(fd, $0.baseAddress!, $0.count) }
                if n > 0 {
                    onReceive(Array(buffer[0..<n]))
                } else if n < 0 {
                    let e = errno
                    if e != EAGAIN && e != EWOULDBLOCK && e != EINTR { onError(e) }
                    if e != EINTR { break }
                } else {
                    break
                }
            }
        }
        src.setCancelHandler { posixClose(fd) }
        source = src
        src.resume()
    }

    /// Sends one datagram. Returns nil on success, or the errno value.
    @discardableResult
    func send(_ bytes: [UInt8]) -> Int32? {
        guard !closed else { return EBADF }
        let n = bytes.withUnsafeBytes { posixSend(fd, $0.baseAddress!, $0.count) }
        return n == bytes.count ? nil : errno
    }

    func close() {
        guard !closed else { return }
        closed = true
        if let source { source.cancel() } else { posixClose(fd) }
        source = nil
    }

    static func errorString(_ e: Int32) -> String {
        String(cString: strerror(e))
    }
}

// The socket calls are wrapped so they never collide with methods of the
// same name (send, close, connect) inside the types that use them.

private func posixConnect(_ fd: Int32, _ addr: UnsafePointer<sockaddr>?, _ len: socklen_t) -> Int32 {
    #if canImport(Darwin)
    return Darwin.connect(fd, addr, len)
    #else
    return Glibc.connect(fd, addr, len)
    #endif
}

private func posixSend(_ fd: Int32, _ buf: UnsafeRawPointer, _ len: Int) -> Int {
    #if canImport(Darwin)
    return Darwin.send(fd, buf, len, 0)
    #else
    return Glibc.send(fd, buf, len, 0)
    #endif
}

private func posixRecv(_ fd: Int32, _ buf: UnsafeMutableRawPointer, _ len: Int) -> Int {
    #if canImport(Darwin)
    return Darwin.recv(fd, buf, len, 0)
    #else
    return Glibc.recv(fd, buf, len, 0)
    #endif
}

private func posixClose(_ fd: Int32) {
    #if canImport(Darwin)
    _ = Darwin.close(fd)
    #else
    _ = Glibc.close(fd)
    #endif
}
