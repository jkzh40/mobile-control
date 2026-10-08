import ArgumentParser

struct MCPCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Serve the tools over the Model Context Protocol on standard input and output.",
        discussion: "Sessions the server starts stop when its input closes.")

    @Option(name: .customLong("project-root"), help: "The mobile-control checkout that holds MobileControl.xcodeproj.")
    var projectRoot: String?

    func run() { MCPServer(tools: MCPTools(projectRoot: projectRoot)).serve() }
}
