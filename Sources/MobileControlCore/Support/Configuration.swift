import Foundation

public struct MobileControlConfig: Codable, Equatable, Sendable {
    public var device: String?
    public var team: String?

    public init(device: String? = nil, team: String? = nil) {
        self.device = device
        self.team = team
    }
}

public struct MobileControlConfigStore: Sendable {
    public let file: URL

    public init(file: URL = XDGDirectories.configuration) {
        self.file = file
    }

    public func load() throws -> MobileControlConfig {
        if FileManager.default.fileExists(atPath: file.path) {
            return try decode(file)
        }
        return MobileControlConfig()
    }

    public func save(_ config: MobileControlConfig) throws {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder.prettyPrinted.encode(config).write(
                to: file,
                options: .atomic
            )
        } catch {
            throw MobileControlError.message("cannot write \(file.path): \(error)")
        }
    }

    private func decode(_ source: URL) throws -> MobileControlConfig {
        do {
            return try JSONDecoder().decode(
                MobileControlConfig.self,
                from: Data(contentsOf: source)
            )
        } catch {
            throw MobileControlError.message("cannot read \(source.path): \(error)")
        }
    }
}
