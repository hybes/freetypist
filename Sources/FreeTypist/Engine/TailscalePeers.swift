import Foundation
import Network

struct TailscalePeer: Sendable, Equatable {
    let id: String
    let name: String
    let address: String

    private struct Status: Decodable {
        struct Node: Decodable {
            let ID: String?
            let HostName: String?
            let TailscaleIPs: [String]?
            let Online: Bool?
            let InNetworkMap: Bool?
            let Expired: Bool?
        }
        let BackendState: String
        let TUN: Bool?
        let `Self`: Node
        let Peer: [String: Node]?
    }

    static func onlinePeers(from data: Data) throws -> [Self] {
        guard let status = try? JSONDecoder().decode(Status.self, from: data),
              status.BackendState == "Running", status.TUN == true,
              let localID = status.Self.ID, !localID.isEmpty, status.Self.Online == true else {
            throw OllamaError.tailscaleDisconnected
        }
        let localAddresses = Set((status.Self.TailscaleIPs ?? []).compactMap(numericAddress))
        guard !localAddresses.isEmpty else { throw OllamaError.tailscaleDisconnected }
        let peers: [Self] = (status.Peer ?? [:]).values.compactMap { node in
            guard let id = node.ID, !id.isEmpty, id != localID, node.Online == true,
                  node.InNetworkMap != false, node.Expired != true else { return nil }
            let addresses = (node.TailscaleIPs ?? []).compactMap(numericAddress)
            guard localAddresses.isDisjoint(with: addresses),
                  let address = addresses.first(where: { !$0.contains(":") }) ?? addresses.first else { return nil }
            let name = (node.HostName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let readable = !name.isEmpty && name.count <= 128 && name.rangeOfCharacter(from: .controlCharacters) == nil
            return Self(id: id, name: readable ? name : address, address: address)
        }
        // Reject ambiguous identity rather than choosing a device by display name.
        let byID = Dictionary(grouping: peers, by: \.id)
        let byAddress = Dictionary(grouping: peers, by: \.address)
        let byName = Dictionary(grouping: peers, by: { $0.name.lowercased() })
        return peers.compactMap { peer in
            guard byID[peer.id]?.count == 1, byAddress[peer.address]?.count == 1 else { return nil }
            guard byName[peer.name.lowercased()]?.count == 1 else {
                return Self(id: peer.id, name: "\(peer.name) (\(peer.address))", address: peer.address)
            }
            return peer
        }
    }

    /// Only numeric addresses assigned by Tailscale. Never resolve a peer's
    /// display name, follow a subnet route or accept a user-supplied URL.
    private static func numericAddress(_ value: String) -> String? {
        guard !value.contains("%") else { return nil }
        if let ip = IPv4Address(value), ip.rawValue[0] == 100, (64...127).contains(ip.rawValue[1]) {
            return ip.debugDescription
        }
        if let ip = IPv6Address(value), ip.rawValue.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]) {
            return "[\(ip.debugDescription)]"
        }
        return nil
    }

    static func readStatus() async throws -> Data {
        let paths = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale",
                     "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale"]
        guard let path = paths.first(where: FileManager.default.isExecutableFile) else {
            throw OllamaError.tailscaleMissing
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["status", "--json"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        try Task.checkCancellation()
        do { try process.run() } catch { throw OllamaError.tailscaleDisconnected }
        let queue = DispatchQueue.global(qos: .userInitiated)
        queue.asyncAfter(deadline: .now() + 2) {
            if process.isRunning { process.terminate() }
        }
        // Drain the pipe before waiting. A large tailnet can fill the pipe,
        // and blocking the cooperative executor would stall other suggestions.
        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    let output = try? pipe.fileHandleForReading.readToEnd()
                    process.waitUntilExit()
                    guard let output, process.terminationStatus == 0 else {
                        continuation.resume(throwing: OllamaError.tailscaleDisconnected)
                        return
                    }
                    continuation.resume(returning: output)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
        return data
    }
}
