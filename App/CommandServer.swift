import Foundation

/// Unix socket the CLI talks to: one JSON request line in, one JSON response out, then the connection
/// closes. Requests are handled on the main queue, where the SwiftData context lives.
final class CommandServer {
    private let fd: Int32
    private let source: DispatchSourceRead

    init(path: String, handler: @escaping (Request) -> Response) throws {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw IPCError(description: "socket() falhou") }
        var addr = unixAddress(path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
            close(fd)
            throw IPCError(description: "Não consegui escutar em \(path): \(String(cString: strerror(errno)))")
        }
        self.fd = fd
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                defer { close(client) }
                setTimeout(client, seconds: 2)
                let response: Response
                if let data = readMessage(client), let request = try? IPC.decoder.decode(Request.self, from: data) {
                    response = handler(request)
                } else {
                    response = Response(ok: false, message: "Pedido inválido")
                }
                writeAll(client, (try? IPC.encoder.encode(response)) ?? Data())
            }
        }
        source.resume()
    }

    deinit {
        source.cancel()
        close(fd)
    }
}
