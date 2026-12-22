import ArgumentParser

@main
struct MobileControl: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mobile-control",
        abstract: "Drive an installed iOS app on a device or simulator through a signed XCUITest runner.",
        version: "1.0.0",
        subcommands: [
            DevicesCommand.self, ActivateDeviceCommand.self, AppsCommand.self, InstallCommand.self,
            UninstallCommand.self, ResetAppCommand.self, PushCommand.self, StatusBarCommand.self,
            ClipboardCommand.self, BiometricCommand.self, KeychainCommand.self, AddMediaCommand.self,
            ContentSizeCommand.self, IncreaseContrastCommand.self, NetworkCommand.self, ClockCommand.self,
            DeviceStateCommand.self, ConfigureCommand.self,
            BuildCommand.self, SessionCommand.self, RunCommand.self, DiffCommand.self, StepsCommand.self,
            CrawlCommand.self, DeepLinksCommand.self,
            TreeCommand.self,
            TapCommand.self,
            TapAtCommand.self, ElementAtCommand.self, TypeCommand.self, KeyCommand.self, HideKeyboardCommand.self,
            AccessibilityActionCommand.self, AdjustCommand.self,
            WaitCommand.self,
            ExistsCommand.self,
            PressCommand.self, HomeCommand.self, ButtonCommand.self, OpenURLCommand.self, SiriCommand.self,
            AppearanceCommand.self, ShowCommand.self, AlertCommand.self, PermissionCommand.self, SwipeCommand.self,
            ScrollToCommand.self,
            DragCommand.self, ScreenshotCommand.self,
            DescribeCommand.self, AuditCommand.self, SeeCommand.self, FindCommand.self, CompareCommand.self,
            WaitStableCommand.self, WatchCommand.self, WaitScreenCommand.self,
            OrientationCommand.self, LocationCommand.self, FramesCommand.self, RecordCommand.self,
            RecordWorkerCommand.self, NarrateWorkerCommand.self, ClipCommand.self, JournalCommand.self,
            ReportCommand.self,
            MCPCommand.self,
        ]
    )
}
