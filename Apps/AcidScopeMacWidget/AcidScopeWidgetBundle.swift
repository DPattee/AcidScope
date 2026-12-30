import AcidScopeProtocol
import SwiftUI
import WidgetKit

struct AcidScopeStatusWidget: Widget {
    let kind = AcidScopeAppGroupConstants.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: AcidScopeWidgetTimelineProvider()) { entry in
            AcidScopeWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("AcidScope")
        .description("Control AcidScope presets, playback, audio mute, and NDI output from your desktop.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

@main
struct AcidScopeWidgetBundle: WidgetBundle {
    var body: some Widget {
        AcidScopeStatusWidget()
    }
}
