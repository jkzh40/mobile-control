import Foundation

struct MobileControlConfig: Codable, Equatable {
    var device: String?
    var team: String?
}

struct MobileControlConfigStore {
    let file: URL

    init(file: URL = XDGDirectories.configuration) {
        self.file = file
    }

    func load() throws -> MobileControlConfig {
        if FileManager.default.fileExists(atPath: file.path) {
            return try decode(file)
        }
        return MobileControlConfig()
    }

    func save(_ config: MobileControlConfig) throws {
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
