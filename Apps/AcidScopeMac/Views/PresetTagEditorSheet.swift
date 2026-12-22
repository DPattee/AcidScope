import AcidScopeControl
import AcidScopeProtocol
import SwiftUI

struct PresetTagEditorSheet: View {
    @Bindable var controller: AcidScopeAppController
    let presetId: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var tagInput = ""

    private var preset: PresetInfo? {
        let _ = controller.libraryRevision
        return controller.presets.first { $0.id == presetId }
    }

    private var suggestedTags: [TagSummary] {
        let current = Set(preset?.tags ?? [])
        return controller.availableTags.filter { !current.contains($0.tag) }
    }

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Edit Tags")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    if let preset {
                        Text("\(preset.title) · \(preset.author ?? "Unknown")")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)
            }

            Divider()
                .overlay(palette.bezel.opacity(0.6))

            VStack(alignment: .leading, spacing: 6) {
                Text("CURRENT TAGS")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)

                if let tags = preset?.tags, !tags.isEmpty {
                    TagWrapLayout(spacing: 6) {
                        ForEach(tags, id: \.self) { tag in
                            HStack(spacing: 4) {
                                Text("#\(tag)")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(palette.accent)
                                Button {
                                    controller.removeTag(tag, from: presetId)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(palette.secondaryText)
                                }
                                .buttonStyle(.plain)
                                .help("Remove #\(tag)")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(palette.accent.opacity(0.14))
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(palette.accent.opacity(0.45), lineWidth: 0.75)
                            )
                        }
                    }
                } else {
                    Text("No tags assigned yet.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .padding(.vertical, 4)
                }
            }

            HStack(spacing: 8) {
                TextField("Add tags (comma-separated)...", text: $tagInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitTagInput)

                Button("Add") {
                    commitTagInput()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                .foregroundStyle(palette.accentForeground)
                .disabled(tagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !suggestedTags.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("EXISTING TAGS")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)

                    ScrollView {
                        TagWrapLayout(spacing: 6) {
                            ForEach(suggestedTags) { summary in
                                Button {
                                    controller.addTag(summary.tag, to: presetId)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus")
                                            .font(.system(size: 9, weight: .bold))
                                        Text("#\(summary.tag)")
                                            .font(.system(size: 11, design: .monospaced))
                                        Text("\(summary.count)")
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                    .foregroundStyle(palette.primaryText)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(palette.controlFill)
                                    .clipShape(Capsule())
                                    .overlay(
                                        Capsule()
                                            .stroke(palette.bezel, lineWidth: 0.75)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 140)
                }
            }

            Spacer(minLength: 0)

            HStack {
                Spacer()
                Button("Done") {
                    commitTagInput()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 440, height: 340)
        .background(palette.windowBackground)
        .foregroundStyle(palette.primaryText)
        .tint(palette.accent)
        .preferredColorScheme(controller.appearanceMode.preferredColorScheme)
    }

    private func commitTagInput() {
        let tokens = tagInput.split(separator: ",").map(String.init)
        for token in tokens {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            controller.addTag(trimmed, to: presetId)
        }
        tagInput = ""
    }
}

struct TagWrapLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth > 0 && rowWidth + spacing + size.width > maxWidth {
                widest = max(widest, rowWidth)
                totalHeight += rowHeight + spacing
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth = rowWidth == 0 ? size.width : rowWidth + spacing + size.width
                rowHeight = max(rowHeight, size.height)
            }
        }
        widest = max(widest, rowWidth)
        totalHeight += rowHeight
        return CGSize(width: widest, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
