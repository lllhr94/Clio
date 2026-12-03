#if DEBUG || CLIO_OAUTH_STANDALONE
import Foundation
import Network

// All listener and connection callbacks run on the main queue.
final class OAuthLoopback {
    private let listener: NWListener
    private var peers: [UUID: NWConnection] = [:]
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }
    func start(ready: @escaping (String) -> Void, receive: @escaping (String) -> Void,
               failed: @escaping () -> Void) {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let port = listener.port { ready("http://127.0.0.1:\(port.rawValue)/auth/callback") }
                else { failed() }
            case .failed: failed()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, self.peers.count < 8 else { connection.cancel(); return }
            let id = UUID()
            peers[id] = connection
            connection.start(queue: .main)
            read(id, Data(), receive)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.close(id) }
        }
        listener.start(queue: .main)
    }
    private func read(_ id: UUID, _ prefix: Data, _ receive: @escaping (String) -> Void) {
        guard let peer = peers[id] else { return }
        peer.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, eof, error in
            guard let self, let data, error == nil else { self?.close(id); return }
            let buffer = prefix + data
            guard buffer.count <= 16384 else { close(id); return }
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if eof { close(id) } else { read(id, buffer, receive) }
                return
            }
            let lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let first = lines[0].split(separator: " ")
            let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
            guard let port = listener.port, hosts.count == 1,
                  hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == "127.0.0.1:\(port.rawValue)",
                  first.count == 3, first[0] == "GET", first[1].hasPrefix("/auth/callback?") else { close(id); return }
            let reply = "HTTP/1.1 200 OK\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            peer.send(content: Data(reply.utf8), completion: .contentProcessed { [weak self] _ in
                guard let self, self.peers[id] != nil else { return }
                close(id)
                receive(String(first[1]))
            })
        }
    }
    private func close(_ id: UUID) { peers.removeValue(forKey: id)?.cancel() }
    func stop() {
        listener.cancel()
        peers.values.forEach { $0.cancel() }
        peers.removeAll()
    }
}
#endif
