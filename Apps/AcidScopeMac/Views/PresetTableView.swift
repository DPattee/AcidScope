import AcidScopeControl
import AcidScopeProtocol
import AppKit
import SwiftUI

private extension NSPasteboard.PasteboardType {
    static let acidScopePresetRowIndex = NSPasteboard.PasteboardType("com.acidscope.preset-row-index")
}

struct PresetTablePalette: Equatable {
    let themeMode: UIThemeMode
    let isDark: Bool
    let accentSignature: String
    let listBackground: NSColor
    let primaryText: NSColor
    let secondaryText: NSColor
    let accent: NSColor
    let accentForeground: NSColor
    let secondaryAccent: NSColor
    let danger: NSColor
    let dangerFill: NSColor
    let currentRowBackground: NSColor
    let hoverRowBackground: NSColor
    let tagFill: NSColor
    let separatorColor: NSColor

    init(themeMode: UIThemeMode, colorScheme: ColorScheme, palette: AcidScopePalette) {
        self.themeMode = themeMode
        self.isDark = (colorScheme == .dark)
        self.listBackground = NSColor(palette.listBackground)
        self.primaryText = NSColor(palette.primaryText)
        self.secondaryText = NSColor(palette.secondaryText)
        let resolvedAccent = NSColor(palette.accent)
        self.accent = resolvedAccent
        if themeMode == .nativeMac, let rgb = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
            self.accentSignature = String(format: "%.3f,%.3f,%.3f", rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
        } else {
            self.accentSignature = ""
        }
        self.accentForeground = NSColor(palette.accentForeground)
        self.secondaryAccent = NSColor(palette.secondaryAccent)
        self.danger = NSColor(palette.danger)
        self.dangerFill = NSColor(palette.danger.opacity(0.22))
        self.currentRowBackground = NSColor(palette.accent.opacity(0.14))
        self.hoverRowBackground = NSColor(palette.controlFill.opacity(0.5))
        self.tagFill = NSColor(palette.accent.opacity(0.14))
        self.separatorColor = NSColor(palette.bezel.opacity(0.35))
    }

    static func == (lhs: PresetTablePalette, rhs: PresetTablePalette) -> Bool {
        lhs.themeMode == rhs.themeMode
            && lhs.isDark == rhs.isDark
            && lhs.accentSignature == rhs.accentSignature
    }
}

struct PresetTableView: NSViewRepresentable {
    let items: [PresetInfo]
    let itemsRevision: Int
    let currentPresetId: String?
    let selectedTags: Set<String>
    let canReorder: Bool
    let browsedPlaylist: PresetPlaylist?
    let playlistsProvider: () -> [PresetPlaylist]
    let palette: PresetTablePalette
    let scrollResetToken: Int

    let onActivatePreset: (String, TransitionType) -> Void
    let onToggleFavorite: (String) -> Void
    let onToggleTagFilter: (String) -> Void
    let onEditTags: (String) -> Void
    let onRemoveFromPlaylist: (String, String) -> Void
    let onCopySlug: (String) -> Void
    let onTogglePlaylistMembership: (String, String, Bool) -> Void
    let onCreatePlaylistWithPreset: (String) -> Void
    let onMovePresets: (String, IndexSet, Int) -> Void
    let onClearQuarantine: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = true
        scrollView.backgroundColor = palette.listBackground
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)

        let tableView = PresetNSTableView()
        tableView.headerView = nil
        tableView.rowHeight = 46
        tableView.usesAutomaticRowHeights = false
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .none
        tableView.backgroundColor = .clear
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.allowsColumnSelection = false
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = false
        tableView.focusRingType = .none
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.registerForDraggedTypes([.acidScopePresetRowIndex])
        tableView.draggingDestinationFeedbackStyle = .gap

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("PresetColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let coordinator = context.coordinator
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        tableView.onHoverRowChanged = { [weak coordinator] newRow in
            coordinator?.handleHoverRowChanged(newRow)
        }
        tableView.onActivateRow = { [weak coordinator] row, hard in
            coordinator?.activateRow(row, transition: hard ? .hard : .soft)
        }

        let contextMenu = NSMenu()
        contextMenu.delegate = coordinator
        tableView.menu = contextMenu

        scrollView.documentView = tableView
        scrollView.contentView.postsBoundsChangedNotifications = true
        coordinator.attach(scrollView: scrollView, tableView: tableView)

        tableView.reloadData()
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        let tableView = coordinator.tableView

        let itemsChanged = coordinator.itemsRevision != itemsRevision
        let oldCurrentId = coordinator.currentPresetId
        let currentChanged = oldCurrentId != currentPresetId
        let paletteChanged = coordinator.palette != palette
        let metaChanged = paletteChanged
            || coordinator.selectedTags != selectedTags
            || coordinator.canReorder != canReorder
            || coordinator.browsedPlaylist?.id != browsedPlaylist?.id
            || coordinator.browsedPlaylist?.name != browsedPlaylist?.name
        let shouldResetScroll = coordinator.scrollResetToken != scrollResetToken

        coordinator.parent = self
        coordinator.itemsRevision = itemsRevision
        coordinator.currentPresetId = currentPresetId
        coordinator.selectedTags = selectedTags
        coordinator.canReorder = canReorder
        coordinator.browsedPlaylist = browsedPlaylist
        coordinator.palette = palette
        coordinator.scrollResetToken = scrollResetToken

        if paletteChanged, let scrollViewAppearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua) {
            scrollView.appearance = scrollViewAppearance
            scrollView.backgroundColor = palette.listBackground
        }

        if let tableView {
            if itemsChanged {
                coordinator.items = items
                coordinator.hoveredRow = -1
                tableView.reloadData()
                tableView.refreshHoverRow()
            } else if metaChanged {
                coordinator.reconfigureVisibleRows(in: tableView)
            } else if currentChanged {
                coordinator.reconfigureCurrentTransition(
                    in: tableView,
                    oldCurrentId: oldCurrentId,
                    newCurrentId: currentPresetId
                )
            }
        } else if itemsChanged {
            coordinator.items = items
        }

        if shouldResetScroll {
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
            coordinator.tableView?.refreshHoverRow()
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        private static let cellIdentifier = NSUserInterfaceItemIdentifier("PresetTableCellView")

        var parent: PresetTableView
        var items: [PresetInfo]
        var itemsRevision: Int
        var currentPresetId: String?
        var selectedTags: Set<String>
        var canReorder: Bool
        var browsedPlaylist: PresetPlaylist?
        var palette: PresetTablePalette
        var scrollResetToken: Int
        var hoveredRow: Int = -1

        weak var scrollView: NSScrollView?
        weak var tableView: PresetNSTableView?
        nonisolated(unsafe) private var boundsObserver: (any NSObjectProtocol)?

        init(parent: PresetTableView) {
            self.parent = parent
            self.items = parent.items
            self.itemsRevision = parent.itemsRevision
            self.currentPresetId = parent.currentPresetId
            self.selectedTags = parent.selectedTags
            self.canReorder = parent.canReorder
            self.browsedPlaylist = parent.browsedPlaylist
            self.palette = parent.palette
            self.scrollResetToken = parent.scrollResetToken
            super.init()
        }

        deinit {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
        }

        func attach(scrollView: NSScrollView, tableView: PresetNSTableView) {
            self.scrollView = scrollView
            self.tableView = tableView
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.tableView?.refreshHoverRow()
                }
            }
        }

        func activateRow(_ row: Int, transition: TransitionType) {
            guard row >= 0, row < items.count else { return }
            parent.onActivatePreset(items[row].id, transition)
        }

        func handleHoverRowChanged(_ newRow: Int) {
            guard hoveredRow != newRow, let tableView else { return }
            let oldRow = hoveredRow
            hoveredRow = newRow

            updateBackground(forRow: oldRow, in: tableView)
            updateBackground(forRow: newRow, in: tableView)
        }

        private func updateBackground(forRow row: Int, in tableView: NSTableView) {
            guard row >= 0, row < items.count,
                  let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? PresetTableCellView else {
                return
            }
            let isCurrent = items[row].id == currentPresetId
            let isHovered = row == hoveredRow
            cell.updateBackground(isCurrent: isCurrent, isHovered: isHovered, palette: palette)
        }

        func reconfigureVisibleRows(in tableView: NSTableView) {
            let range = tableView.rows(in: tableView.visibleRect)
            guard range.location != NSNotFound, range.length > 0 else { return }
            let upper = min(items.count, range.location + range.length)
            for row in range.location..<upper {
                if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? PresetTableCellView {
                    configure(cell: cell, row: row)
                }
            }
        }

        func reconfigureCurrentTransition(
            in tableView: NSTableView,
            oldCurrentId: String?,
            newCurrentId: String?
        ) {
            let range = tableView.rows(in: tableView.visibleRect)
            guard range.location != NSNotFound, range.length > 0 else { return }
            let upper = min(items.count, range.location + range.length)
            for row in range.location..<upper {
                let id = items[row].id
                if id == oldCurrentId || id == newCurrentId {
                    if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? PresetTableCellView {
                        configure(cell: cell, row: row)
                    }
                }
            }
        }

        private func configure(cell: PresetTableCellView, row: Int) {
            let preset = items[row]
            let isCurrent = preset.id == currentPresetId
            let isHovered = row == hoveredRow
            cell.configure(
                preset: preset,
                isCurrent: isCurrent,
                isHovered: isHovered,
                canReorder: canReorder,
                selectedTags: selectedTags,
                browsedPlaylistName: browsedPlaylist?.name,
                palette: palette,
                onToggleFavorite: { [weak self] presetId in
                    self?.parent.onToggleFavorite(presetId)
                },
                onToggleTagFilter: { [weak self] tag in
                    self?.parent.onToggleTagFilter(tag)
                },
                onEditTags: { [weak self] presetId in
                    self?.parent.onEditTags(presetId)
                },
                onRemoveFromPlaylist: { [weak self] presetId in
                    guard let self, let playlistId = self.browsedPlaylist?.id else { return }
                    self.parent.onRemoveFromPlaylist(presetId, playlistId)
                }
            )
        }

        // MARK: NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            items.count
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard canReorder, row >= 0, row < items.count else { return nil }
            let item = NSPasteboardItem()
            item.setString(String(row), forType: .acidScopePresetRowIndex)
            return item
        }

        func tableView(
            _ tableView: NSTableView,
            validateDrop info: any NSDraggingInfo,
            proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            guard canReorder,
                  info.draggingPasteboard.types?.contains(.acidScopePresetRowIndex) == true else {
                return []
            }
            if dropOperation == .on {
                tableView.setDropRow(row, dropOperation: .above)
            }
            return .move
        }

        func tableView(
            _ tableView: NSTableView,
            acceptDrop info: any NSDraggingInfo,
            row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            guard canReorder,
                  let playlistId = browsedPlaylist?.id,
                  let raw = info.draggingPasteboard.string(forType: .acidScopePresetRowIndex),
                  let sourceRow = Int(raw),
                  sourceRow >= 0,
                  sourceRow < items.count,
                  row != sourceRow,
                  row != sourceRow + 1 else {
                return false
            }
            parent.onMovePresets(playlistId, IndexSet(integer: sourceRow), row)
            return true
        }

        // MARK: NSTableViewDelegate

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < items.count else { return nil }
            let cell: PresetTableCellView
            if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: nil) as? PresetTableCellView {
                cell = reused
            } else {
                cell = PresetTableCellView()
                cell.identifier = Self.cellIdentifier
            }
            configure(cell: cell, row: row)
            return cell
        }

        // MARK: NSMenuDelegate

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let tableView else { return }
            let row = tableView.clickedRow
            guard row >= 0, row < items.count else { return }

            let preset = items[row]
            let parent = self.parent
            let playlists = parent.playlistsProvider()

            menu.addItem(ClosureMenuItem(title: "Play (Queue)") {
                parent.onActivatePreset(preset.id, .soft)
            })
            menu.addItem(ClosureMenuItem(title: "Play (Immediately)") {
                parent.onActivatePreset(preset.id, .hard)
            })
            menu.addItem(ClosureMenuItem(title: preset.isFavorite ? "Remove Favorite" : "Add Favorite") {
                parent.onToggleFavorite(preset.id)
            })
            menu.addItem(ClosureMenuItem(title: "Edit Tags…") {
                parent.onEditTags(preset.id)
            })
            menu.addItem(ClosureMenuItem(title: "Copy API Name") {
                parent.onCopySlug(preset.slug)
            })

            let playlistSubmenu = NSMenu(title: "Add to Playlist")
            for playlist in playlists {
                let isMember = playlist.presetIds.contains(preset.id)
                let item = ClosureMenuItem(title: playlist.name) {
                    parent.onTogglePlaylistMembership(preset.id, playlist.id, isMember)
                }
                item.state = isMember ? .on : .off
                playlistSubmenu.addItem(item)
            }
            if !playlists.isEmpty {
                playlistSubmenu.addItem(.separator())
            }
            playlistSubmenu.addItem(ClosureMenuItem(title: "New Playlist with Preset…") {
                parent.onCreatePlaylistWithPreset(preset.id)
            })

            let addToPlaylistItem = NSMenuItem(title: "Add to Playlist", action: nil, keyEquivalent: "")
            addToPlaylistItem.submenu = playlistSubmenu
            menu.addItem(addToPlaylistItem)

            if let browsedPlaylist {
                menu.addItem(.separator())
                if canReorder {
                    let moveUpItem = ClosureMenuItem(title: "Move Up") {
                        parent.onMovePresets(browsedPlaylist.id, IndexSet(integer: row), max(0, row - 1))
                    }
                    moveUpItem.isEnabled = row > 0
                    menu.addItem(moveUpItem)

                    let moveDownItem = ClosureMenuItem(title: "Move Down") {
                        parent.onMovePresets(browsedPlaylist.id, IndexSet(integer: row), min(self.items.count, row + 2))
                    }
                    moveDownItem.isEnabled = row < items.count - 1
                    menu.addItem(moveDownItem)
                }

                menu.addItem(ClosureMenuItem(title: "Remove from \"\(browsedPlaylist.name)\"") {
                    parent.onRemoveFromPlaylist(preset.id, browsedPlaylist.id)
                })
            }

            if preset.isQuarantined {
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem(title: "Clear Quarantine") {
                    parent.onClearQuarantine(preset.id)
                })
            }
        }
    }
}

// MARK: - Custom NSTableView

@MainActor
final class PresetNSTableView: NSTableView {
    var onHoverRowChanged: ((Int) -> Void)?
    var onActivateRow: ((Int, Bool) -> Void)?

    private var hoverTrackingArea: NSTrackingArea?
    private var lastHoverRow: Int = -1

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(forWindowPoint: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        reportHoverRow(-1)
    }

    func refreshHoverRow() {
        guard let window else {
            reportHoverRow(-1)
            return
        }
        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        updateHover(forWindowPoint: windowPoint)
    }

    private func updateHover(forWindowPoint windowPoint: NSPoint) {
        guard let enclosingScrollView else {
            reportHoverRow(-1)
            return
        }
        let clipPoint = enclosingScrollView.contentView.convert(windowPoint, from: nil)
        guard enclosingScrollView.contentView.bounds.contains(clipPoint) else {
            reportHoverRow(-1)
            return
        }
        let tablePoint = convert(windowPoint, from: nil)
        let row = self.row(at: tablePoint)
        reportHoverRow(row)
    }

    private func reportHoverRow(_ row: Int) {
        guard lastHoverRow != row else { return }
        lastHoverRow = row
        onHoverRowChanged?(row)
    }

    override func mouseDown(with event: NSEvent) {
        if let hitView = window?.contentView?.hitTest(event.locationInWindow),
           isInsideButton(hitView) {
            super.mouseDown(with: event)
            return
        }

        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0 {
            let optionHeld = event.modifierFlags.contains(.option)
            if event.clickCount == 2 {
                onActivateRow?(row, optionHeld)
                return
            }
            if event.clickCount == 1 && optionHeld {
                onActivateRow?(row, true)
                return
            }
        }

        super.mouseDown(with: event)
    }

    private func isInsideButton(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let candidate = current, candidate !== self {
            if candidate is NSButton {
                return true
            }
            current = candidate.superview
        }
        return false
    }
}

// MARK: - Cell View

@MainActor
private final class PresetDragHandleView: NSImageView {
    override func resetCursorRects() {
        super.resetCursorRects()
        if !isHidden {
            addCursorRect(bounds, cursor: .openHand)
        }
    }
}

@MainActor
private final class PresetTagPillButton: NSButton {
    var tagName: String = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .inline
        wantsLayer = true
        layer?.masksToBounds = true
        font = .monospacedSystemFont(ofSize: 9, weight: .medium)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 10, height: max(14, base.height + 2))
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }
}

@MainActor
private final class PresetQuarantineBadgeView: NSView {
    private let label = NSTextField(labelWithString: "QUARANTINED")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 3
        layer?.masksToBounds = true
        label.font = .monospacedSystemFont(ofSize: 9, weight: .bold)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(textColor: NSColor, fillColor: NSColor, appearance: NSAppearance) {
        label.textColor = textColor
        appearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = fillColor.cgColor
        }
    }
}

@MainActor
private final class PresetTableCellView: NSTableCellView {
    private let rootStack = NSStackView()
    private let dragHandle = PresetDragHandleView()
    private let favoriteButton = NSButton()
    private let centerStack = NSStackView()
    private let titleLineStack = NSStackView()
    private let titleField = NSTextField(labelWithString: "")
    private let quarantineBadge = PresetQuarantineBadgeView()
    private let quarantineReasonField = NSTextField(labelWithString: "")
    private let subtitleLineStack = NSStackView()
    private let subtitleField = NSTextField(labelWithString: "")
    private let tagsButton = NSButton()
    private let removeButton = NSButton()
    private let separatorView = NSView()

    private var tagButtons: [PresetTagPillButton] = []
    private var currentPresetId: String = ""
    private var onToggleFavorite: ((String) -> Void)?
    private var onToggleTagFilter: ((String) -> Void)?
    private var onEditTags: ((String) -> Void)?
    private var onRemoveFromPlaylist: ((String) -> Void)?

    private static let starConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
    private static let handleConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
    private static let tagIconConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
    private static let removeConfig = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold)

    private static let starEmptyImage = NSImage(systemSymbolName: "star", accessibilityDescription: "Favorite")?.withSymbolConfiguration(starConfig)
    private static let starFilledImage = NSImage(systemSymbolName: "star.fill", accessibilityDescription: "Favorite")?.withSymbolConfiguration(starConfig)
    private static let handleImage = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: "Drag to reorder")?.withSymbolConfiguration(handleConfig)
    private static let tagEmptyImage = NSImage(systemSymbolName: "tag", accessibilityDescription: "Edit Tags")?.withSymbolConfiguration(tagIconConfig)
    private static let tagFilledImage = NSImage(systemSymbolName: "tag.fill", accessibilityDescription: "Edit Tags")?.withSymbolConfiguration(tagIconConfig)
    private static let removeImage = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Remove")?.withSymbolConfiguration(removeConfig)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        rootStack.orientation = .horizontal
        rootStack.alignment = .centerY
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)

        dragHandle.image = Self.handleImage
        dragHandle.toolTip = "Drag to reorder"
        dragHandle.translatesAutoresizingMaskIntoConstraints = false
        dragHandle.setContentHuggingPriority(.required, for: .horizontal)
        dragHandle.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            dragHandle.widthAnchor.constraint(equalToConstant: 20),
            dragHandle.heightAnchor.constraint(equalToConstant: 24)
        ])

        favoriteButton.isBordered = false
        favoriteButton.imagePosition = .imageOnly
        favoriteButton.target = self
        favoriteButton.action = #selector(favoriteTapped)
        favoriteButton.setContentHuggingPriority(.required, for: .horizontal)
        favoriteButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            favoriteButton.widthAnchor.constraint(equalToConstant: 18),
            favoriteButton.heightAnchor.constraint(equalToConstant: 18)
        ])

        centerStack.orientation = .vertical
        centerStack.alignment = .leading
        centerStack.spacing = 2
        centerStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        centerStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        titleLineStack.orientation = .horizontal
        titleLineStack.alignment = .centerY
        titleLineStack.spacing = 6

        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        titleField.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        quarantineReasonField.font = .systemFont(ofSize: 10)
        quarantineReasonField.lineBreakMode = .byTruncatingTail
        quarantineReasonField.maximumNumberOfLines = 1
        quarantineReasonField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        quarantineReasonField.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)

        titleLineStack.addArrangedSubview(titleField)
        titleLineStack.addArrangedSubview(quarantineBadge)
        titleLineStack.addArrangedSubview(quarantineReasonField)

        subtitleLineStack.orientation = .horizontal
        subtitleLineStack.alignment = .centerY
        subtitleLineStack.spacing = 6

        subtitleField.font = .systemFont(ofSize: 10)
        subtitleField.lineBreakMode = .byTruncatingTail
        subtitleField.maximumNumberOfLines = 1
        subtitleField.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        subtitleField.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(249), for: .horizontal)

        subtitleLineStack.addArrangedSubview(subtitleField)

        centerStack.addArrangedSubview(titleLineStack)
        centerStack.addArrangedSubview(subtitleLineStack)

        tagsButton.isBordered = false
        tagsButton.imagePosition = .imageOnly
        tagsButton.toolTip = "Edit Tags"
        tagsButton.target = self
        tagsButton.action = #selector(tagsTapped)
        tagsButton.setContentHuggingPriority(.required, for: .horizontal)
        tagsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            tagsButton.widthAnchor.constraint(equalToConstant: 18),
            tagsButton.heightAnchor.constraint(equalToConstant: 18)
        ])

        removeButton.isBordered = false
        removeButton.imagePosition = .imageOnly
        removeButton.image = Self.removeImage
        removeButton.target = self
        removeButton.action = #selector(removeTapped)
        removeButton.setContentHuggingPriority(.required, for: .horizontal)
        removeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            removeButton.widthAnchor.constraint(equalToConstant: 16),
            removeButton.heightAnchor.constraint(equalToConstant: 16)
        ])

        rootStack.addArrangedSubview(dragHandle)
        rootStack.addArrangedSubview(favoriteButton)
        rootStack.addArrangedSubview(centerStack)
        rootStack.addArrangedSubview(tagsButton)
        rootStack.addArrangedSubview(removeButton)

        separatorView.wantsLayer = true
        separatorView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separatorView)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            rootStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLineStack.widthAnchor.constraint(lessThanOrEqualTo: centerStack.widthAnchor),
            subtitleLineStack.widthAnchor.constraint(lessThanOrEqualTo: centerStack.widthAnchor),
            separatorView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            separatorView.trailingAnchor.constraint(equalTo: trailingAnchor),
            separatorView.bottomAnchor.constraint(equalTo: bottomAnchor),
            separatorView.heightAnchor.constraint(equalToConstant: 0.5)
        ])
    }

    func configure(
        preset: PresetInfo,
        isCurrent: Bool,
        isHovered: Bool,
        canReorder: Bool,
        selectedTags: Set<String>,
        browsedPlaylistName: String?,
        palette: PresetTablePalette,
        onToggleFavorite: @escaping (String) -> Void,
        onToggleTagFilter: @escaping (String) -> Void,
        onEditTags: @escaping (String) -> Void,
        onRemoveFromPlaylist: @escaping (String) -> Void
    ) {
        self.currentPresetId = preset.id
        self.onToggleFavorite = onToggleFavorite
        self.onToggleTagFilter = onToggleTagFilter
        self.onEditTags = onEditTags
        self.onRemoveFromPlaylist = onRemoveFromPlaylist

        let appearance = self.effectiveAppearance

        dragHandle.isHidden = !canReorder
        dragHandle.contentTintColor = palette.secondaryText.withAlphaComponent(0.75)

        favoriteButton.image = preset.isFavorite ? Self.starFilledImage : Self.starEmptyImage
        favoriteButton.contentTintColor = preset.isFavorite ? palette.secondaryAccent : palette.secondaryText
        favoriteButton.toolTip = preset.isFavorite ? "Remove Favorite" : "Add Favorite"

        titleField.stringValue = preset.title
        titleField.font = .monospacedSystemFont(ofSize: 12, weight: isCurrent ? .bold : .regular)
        titleField.textColor = isCurrent ? palette.accent : palette.primaryText

        quarantineBadge.isHidden = !preset.isQuarantined
        if preset.isQuarantined {
            let reason = preset.quarantineReason
            quarantineBadge.toolTip = reason ?? "Preset failed to load or compile"
            quarantineBadge.apply(textColor: palette.danger, fillColor: palette.dangerFill, appearance: appearance)
            if let reason, !reason.isEmpty {
                quarantineReasonField.isHidden = false
                quarantineReasonField.stringValue = reason
                quarantineReasonField.textColor = palette.danger
                quarantineReasonField.toolTip = reason
            } else {
                quarantineReasonField.isHidden = true
            }
        } else {
            quarantineReasonField.isHidden = true
        }

        subtitleField.stringValue = "\(preset.author ?? "Unknown") · \(preset.folder)"
        subtitleField.textColor = palette.secondaryText

        configureTagPills(tags: preset.tags, selectedTags: selectedTags, palette: palette, appearance: appearance)

        tagsButton.image = preset.tags.isEmpty ? Self.tagEmptyImage : Self.tagFilledImage
        tagsButton.contentTintColor = preset.tags.isEmpty ? palette.secondaryText.withAlphaComponent(0.7) : palette.accent

        if let browsedPlaylistName {
            removeButton.isHidden = false
            removeButton.contentTintColor = palette.secondaryText
            removeButton.toolTip = "Remove from \(browsedPlaylistName)"
        } else {
            removeButton.isHidden = true
        }

        appearance.performAsCurrentDrawingAppearance {
            self.separatorView.layer?.backgroundColor = palette.separatorColor.cgColor
        }
        updateBackground(isCurrent: isCurrent, isHovered: isHovered, palette: palette)
    }

    func updateBackground(isCurrent: Bool, isHovered: Bool, palette: PresetTablePalette) {
        let color: NSColor
        if isCurrent {
            color = palette.currentRowBackground
        } else if isHovered {
            color = palette.hoverRowBackground
        } else {
            color = .clear
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = color.cgColor
        }
    }

    private func configureTagPills(
        tags: [String],
        selectedTags: Set<String>,
        palette: PresetTablePalette,
        appearance: NSAppearance
    ) {
        while tagButtons.count < tags.count {
            let pill = PresetTagPillButton()
            pill.target = self
            pill.action = #selector(tagPillTapped(_:))
            tagButtons.append(pill)
            subtitleLineStack.addArrangedSubview(pill)
        }

        for (index, pill) in tagButtons.enumerated() {
            if index < tags.count {
                let tag = tags[index]
                let isFiltered = selectedTags.contains(tag)
                pill.isHidden = false
                pill.tagName = tag
                pill.title = "#\(tag)"
                pill.font = .monospacedSystemFont(ofSize: 9, weight: isFiltered ? .bold : .medium)
                pill.toolTip = "Filter by #\(tag)"
                let textColor = isFiltered ? palette.accentForeground : palette.accent
                let bgColor = isFiltered ? palette.accent : palette.tagFill
                pill.attributedTitle = NSAttributedString(
                    string: "#\(tag)",
                    attributes: [
                        .font: NSFont.monospacedSystemFont(ofSize: 9, weight: isFiltered ? .bold : .medium),
                        .foregroundColor: textColor
                    ]
                )
                appearance.performAsCurrentDrawingAppearance {
                    pill.layer?.backgroundColor = bgColor.cgColor
                }
            } else {
                pill.isHidden = true
            }
        }
    }

    @objc private func favoriteTapped() {
        onToggleFavorite?(currentPresetId)
    }

    @objc private func tagsTapped() {
        onEditTags?(currentPresetId)
    }

    @objc private func removeTapped() {
        onRemoveFromPlaylist?(currentPresetId)
    }

    @objc private func tagPillTapped(_ sender: PresetTagPillButton) {
        guard !sender.tagName.isEmpty else { return }
        onToggleTagFilter?(sender.tagName)
    }
}

// MARK: - Closure NSMenuItem

@MainActor
private final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        self.target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func invoke() {
        handler()
    }
}
