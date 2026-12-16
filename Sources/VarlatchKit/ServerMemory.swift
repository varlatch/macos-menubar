import Foundation

/// Addresses stay in servers.json until explicitly forgotten.
public struct ServerMemory: Equatable, Sendable {
    public private(set) var servers: [String]

    public init(servers: [String] = []) {
        var unique = Set<String>()
        self.servers = servers.filter { !$0.isEmpty && unique.insert($0).inserted }
    }

    /// `seen` first, then the others still remembered.
    public mutating func remember(_ seen: [String]) {
        self = ServerMemory(servers: seen + servers)
    }

    public mutating func forget(_ server: String) {
        servers.removeAll { $0 == server }
    }

    /// Where "Log in" goes with nothing stored: a remembered real deployment
    /// before a localhost one, which counts only with "show localhost" on.
    public func preferred(showLocalhost: Bool) -> String? {
        let usable = servers.filter { showLocalhost || !Sessions.isLocalhost($0) }
        return usable.first { !Sessions.isLocalhost($0) } ?? usable.first
    }

    public static func load(from url: URL) -> ServerMemory {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return ServerMemory() }
        return ServerMemory(servers: list)
    }

    public func save(to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(servers).write(to: url, options: .atomic)
    }
}
