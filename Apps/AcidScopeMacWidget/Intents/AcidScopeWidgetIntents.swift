import AppIntents

struct NextPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Preset"
    static let description = IntentDescription("Advance AcidScope to the next preset.")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        await WidgetActionExecutor.perform(.nextPreset)
        return .result()
    }
}

struct PrevPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "Previous Preset"
    static let description = IntentDescription("Return AcidScope to the previous preset.")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        await WidgetActionExecutor.perform(.previousPreset)
        return .result()
    }
}

struct ToggleLockIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Preset Lock"
    static let description = IntentDescription("Lock or unlock automatic preset switching.")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        await WidgetActionExecutor.perform(.toggleLock)
        return .result()
    }
}

struct ToggleNDIIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle NDI Output"
    static let description = IntentDescription("Start or stop AcidScope NDI video output.")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        await WidgetActionExecutor.perform(.toggleNDI)
        return .result()
    }
}

struct ToggleVisualizerIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Local Visualizer"
    static let description = IntentDescription("Open or close the AcidScope visualizer window.")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        await WidgetActionExecutor.perform(.toggleVisualizer)
        return .result()
    }
}

struct ToggleMuteIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Audio Mute"
    static let description = IntentDescription("Mute or unmute AcidScope audio reactivity.")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        await WidgetActionExecutor.perform(.toggleMute)
        return .result()
    }
}

struct SelectFavoriteIntent: AppIntent {
    static let title: LocalizedStringResource = "Select Favorite Preset"
    static let description = IntentDescription("Load a pinned favorite preset in AcidScope.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Preset ID")
    var presetId: String

    init() {
        self.presetId = ""
    }

    init(presetId: String) {
        self.presetId = presetId
    }

    func perform() async throws -> some IntentResult {
        guard !presetId.isEmpty else { return .result() }
        await WidgetActionExecutor.perform(.selectPreset, presetId: presetId)
        return .result()
    }
}
