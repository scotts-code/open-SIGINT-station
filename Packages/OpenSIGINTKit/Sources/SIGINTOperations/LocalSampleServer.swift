// open-SIGINT-station
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Hands a stream of bytes to programs on this computer over TCP. It
/// listens on 127.0.0.1 only, so nothing outside the computer can connect.
/// Not thread-safe: one caller at a time.
package final class LocalSampleServer {
    package struct Failure: Error, Equatable {
        package var text: String
    }

    package let port: UInt16
    private let listener: Int32
    private var clients: [(socket: Int32, waiting: Data)] = []
    /// Bytes a program may fall behind before it is disconnected.
    package let maximumWaiting: Int

    package var clientCount: Int { clients.count }

    /// - Parameter port: 0 picks a free one.
    package init(port: UInt16, maximumWaiting: Int = 4_000_000) throws {
        #if canImport(Darwin)
        let kind = SOCK_STREAM
        #else
        let kind = Int32(SOCK_STREAM.rawValue)
        #endif
        let s = socket(AF_INET, kind, 0)
        guard s >= 0 else { throw Failure(text: "Could not open a connection: \(String(cString: strerror(errno))).") }
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(s, generic, length) == 0 && listen(s, 4) == 0 && getsockname(s, generic, &length) == 0
            }
        }
        guard bound else {
            let code = errno
            close(s)
            throw Failure(text: code == EADDRINUSE ? "Port \(port) is in use by another program. Choose another port."
                : "Could not use port \(port): \(String(cString: strerror(code))).")
        }
        Self.makeNonblocking(s)
        listener = s
        self.port = UInt16(bigEndian: address.sin_port)
        self.maximumWaiting = maximumWaiting
    }

    deinit {
        for client in clients { close(client.socket) }
        close(listener)
    }

    private static func makeNonblocking(_ s: Int32) {
        _ = fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK)
    }

    /// Takes in programs waiting to connect. They get what is sent from now on.
    package func acceptWaiting() {
        while true {
            let s = accept(listener, nil, nil)
            guard s >= 0 else { return }
            Self.makeNonblocking(s)
            #if canImport(Darwin)
            var on: Int32 = 1
            setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            #endif
            clients.append((s, Data()))
        }
    }

    /// Sends to every program without waiting; one that left, or fell too
    /// far behind, is dropped.
    package func send(_ data: Data) {
        var kept: [(socket: Int32, waiting: Data)] = []
        for var client in clients {
            client.waiting.append(data)
            if Self.flush(&client), client.waiting.count <= maximumWaiting {
                kept.append(client)
            } else {
                close(client.socket)
            }
        }
        clients = kept
    }

    /// False when the program has gone.
    private static func flush(_ client: inout (socket: Int32, waiting: Data)) -> Bool {
        #if canImport(Darwin)
        let flags: Int32 = 0
        #else
        let flags = Int32(MSG_NOSIGNAL)
        #endif
        // A closed connection reads as 0 bytes; anything it sends is ignored.
        var scrap = [UInt8](repeating: 0, count: 256)
        while true {
            let got = recv(client.socket, &scrap, scrap.count, 0)
            if got == 0 { return false }
            if got < 0 { break }
        }
        guard errno == EAGAIN || errno == EWOULDBLOCK else { return false }
        while !client.waiting.isEmpty {
            let socket = client.socket
            #if canImport(Darwin)
            let sent = client.waiting.withUnsafeBytes { Darwin.send(socket, $0.baseAddress, $0.count, flags) }
            #else
            let sent = client.waiting.withUnsafeBytes { Glibc.send(socket, $0.baseAddress, $0.count, flags) }
            #endif
            if sent < 0 { return errno == EAGAIN || errno == EWOULDBLOCK }
            client.waiting = Data(client.waiting.dropFirst(sent))
        }
        return true
    }
}
