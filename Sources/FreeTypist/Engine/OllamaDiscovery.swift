import Foundation

struct OllamaServer: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let models: [String]
}

enum OllamaError: LocalizedError {
    case tailscaleMissing, tailscaleDisconnected, peerOffline, unreachable, missingModel, invalidResponse

    var errorDescription: String? {
        switch self {
        case .tailscaleMissing: "Install Tailscale on this Mac."
        case .tailscaleDisconnected: "Connect this Mac to Tailscale."
        case .peerOffline: "The selected device is offline."
        case .unreachable: "Ollama is unavailable."
        case .missingModel: "Choose an installed model."
        case .invalidResponse: "Ollama returned an invalid response."
        }
    }
}

/// Discovery is explicit and read-only. The only persistent identifier needed
/// for a remote selection is its stable Tailscale node ID.
struct OllamaDiscovery: Sendable {
    static let shared = OllamaDiscovery()

    let session: URLSession
    private let loadStatus: @Sendable () async throws -> Data
    private static let loopback = URL(string: "http://127.0.0.1:11434")!

    init(session: URLSession = PrivateInferenceSession.shared,
         loadStatus: @escaping @Sendable () async throws -> Data = TailscalePeer.readStatus) {
        self.session = session
        self.loadStatus = loadStatus
    }

    func localModels() async throws -> [String] {
        try await models(at: Self.loopback)
    }

    func discoverTailnet() async throws -> [OllamaServer] {
        let peers = try TailscalePeer.onlinePeers(from: await loadStatus())
        return try await withThrowingTaskGroup(of: OllamaServer?.self) { group in
            var remaining = peers.makeIterator()
            func enqueueNext() {
                guard let peer = remaining.next() else { return }
                _ = group.addTaskUnlessCancelled {
                    guard let url = Self.url(for: peer),
                          let names = try? await models(at: url), !names.isEmpty else { return nil }
                    return OllamaServer(id: peer.id, name: peer.name, models: names)
                }
            }
            // Most devices won't run Ollama. Bound concurrent connections and
            // replace each probe as soon as it completes.
            for _ in 0..<6 { enqueueNext() }
            var found = [OllamaServer]()
            for try await server in group {
                try Task.checkCancellation()
                if let server { found.append(server) }
                enqueueNext()
            }
            try Task.checkCancellation()
            return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// Re-resolve just the selected peer before generation. A device that
    /// takes over an old IP or name must never inherit the user's selection.
    func endpoint(peerID: String?, model: String) async throws -> URL {
        let url: URL
        if let peerID {
            guard !peerID.isEmpty else { throw OllamaError.peerOffline }
            let peers = try TailscalePeer.onlinePeers(from: await loadStatus())
            guard let peer = peers.first(where: { $0.id == peerID }),
                  let resolved = Self.url(for: peer) else { throw OllamaError.peerOffline }
            url = resolved
        } else {
            url = Self.loopback
        }
        guard try await models(at: url).contains(model) else { throw OllamaError.missingModel }
        return url.appendingPathComponent("api/generate")
    }

    private static func url(for peer: TailscalePeer) -> URL? {
        URL(string: "http://\(peer.address):11434")
    }

    private func models(at url: URL) async throws -> [String] {
        try Task.checkCancellation()
        var request = URLRequest(url: url.appendingPathComponent("api/tags"))
        request.timeoutInterval = 0.85
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw OllamaError.unreachable }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 1_048_576 else { throw OllamaError.invalidResponse }
                data.append(byte)
            }
            try Task.checkCancellation()
            return try Self.installedModels(from: data)
        } catch let error as OllamaError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw OllamaError.unreachable
        }
    }

    static func installedModels(from data: Data) throws -> [String] {
        struct Tags: Decodable {
            struct Model: Decodable {
                let name: String
                let model: String?
                let remote_model: String?
                let remote_host: String?

                var installed: Bool {
                    guard (remote_model ?? "").isEmpty, (remote_host ?? "").isEmpty else { return false }
                    for value in [name, model ?? name] {
                        guard !value.isEmpty, value.utf8.count <= 256,
                              value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                              value.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
                        let components = value.lowercased().split(whereSeparator: { $0 == ":" || $0 == "/" })
                        if components.contains(where: { $0 == "cloud" || $0.hasSuffix("-cloud") }) { return false }
                    }
                    return true
                }
            }
            let models: [Model]
        }
        guard let tags = try? JSONDecoder().decode(Tags.self, from: data) else { throw OllamaError.invalidResponse }
        return Set(tags.models.filter(\.installed).map(\.name)).sorted()
    }
}
