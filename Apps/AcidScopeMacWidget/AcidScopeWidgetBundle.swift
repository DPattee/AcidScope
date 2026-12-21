import AcidScopeProtocol
import SwiftUI
import WidgetKit

struct AcidScopePlaceholderEntry: TimelineEntry {
    let date: Date
    let title: String
}

struct AcidScopePlaceholderProvider: TimelineProvider {
    func placeholder(in context: Context) -> AcidScopePlaceholderEntry {
        AcidScopePlaceholderEntry(date: .now, title: "AcidScope")
    }

    func getSnapshot(in context: Context, completion: @escaping (AcidScopePlaceholderEntry) -> Void) {
        completion(AcidScopePlaceholderEntry(date: .now, title: "AcidScope Ready"))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AcidScopePlaceholderEntry>) -> Void) {
        let entry = AcidScopePlaceholderEntry(date: .now, title: "AcidScope Ready")
        completion(Timeline(entries: [entry], policy: .never))
    }
}

struct AcidScopeWidgetView: View {
    let entry: AcidScopePlaceholderEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title)
                .font(.system(.headline, design: .monospaced))
            Text("API v\(AcidScopeBonjourConstants.apiVersion)")
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct AcidScopeStatusWidget: Widget {
    let kind = "com.acidscope.widget.status"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: AcidScopePlaceholderProvider()) { entry in
            AcidScopeWidgetView(entry: entry)
        }
        .configurationDisplayName("AcidScope")
        .description("Quick status and controls for AcidScope.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct AcidScopeWidgetBundle: WidgetBundle {
    var body: some Widget {
        AcidScopeStatusWidget()
    }
}
