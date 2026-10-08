import ArgumentParser

@main
struct MobileControlCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mobile-control",
        abstract: "Drive an installed iOS app through a signed XCUITest runner.",
        version: "0.6.0",
        subcommands: [
            DevicesCommand.self,
            ActivateDeviceCommand.self,
            AppsCommand.self,
            ConfigureCommand.self,
            BuildCommand.self,
            RunPlanCommand.self,
            TreeCommand.self,
            TapCommand.self,
            TapAtCommand.self,
            TypeTextCommand.self,
            SwipeCommand.self,
            SwipeFromCommand.self,
            ScreenshotCommand.self,
            SeeCommand.self,
            FindCommand.self,
            AuditCommand.self,
        ]
    )
}
