import AppKit
import SwiftUI

/// A window's name, shown inside the real titlebar as a leading accessory view.
///
/// It used to be a 50pt bar of our own drawn under the titlebar. At the
/// standard 28pt that bar stops painting altogether — SwiftUI drops a row whose
/// height matches the top safe-area inset it was told to ignore — and a taller
/// one is not a titlebar. An `NSTitlebarAccessoryViewController` is the native
/// way to put something next to the window buttons, and it keeps the titlebar
/// at its normal height.
struct TitlebarName: View {
    var theme: Theme
    var title: String

    var body: some View {
        Text(title)
            .font(SBFont.ui(13, .semibold))
            .foregroundStyle(theme.text.color)
            .kerning(0.13)
            // Held to the leading edge: the accessory is wider than the name,
            // and centred in it the name sat ~40pt from the window buttons.
            .frame(maxWidth: .infinity, maxHeight: Metrics.toolbarHeight, alignment: .leading)
    }
}

/// What the sidebar button needs: whether the sidebar is hidden, which side
/// it lives on (the symbol follows it) and what a press does.
struct SidebarToggle {
    var isHidden: Bool
    var side: ThemeStore.SidebarSide
    var toggle: () -> Void
}

/// Keep hover feedback inside the existing hit area and preserve the
/// selected layout and broadcast colors under the pointer.
struct TitlebarHover: ViewModifier {
    let theme: Theme
    var width: CGFloat? = 24
    var height: CGFloat? = 20
    var enabled = true
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .onHover { hovered = enabled && $0 }
            .overlay {
                if hovered {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(theme.text.color.opacity(0.1))
                        .frame(width: width, height: height)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Hides and shows the sidebar, from beside the window's name.
struct TitlebarSidebarButton: View {
    var theme: Theme
    var toggle: SidebarToggle

    static let width: CGFloat = 30

    var body: some View {
        Button(action: toggle.toggle) {
            Image(systemName: toggle.side == .left ? "sidebar.left" : "sidebar.right")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: Self.width, height: Metrics.toolbarHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(TitlebarHover(theme: theme))
        .help(toggle.isHidden ? "Show the sidebar (⌘B)" : "Hide the sidebar (⌘B)")
        .accessibilityLabel(toggle.isHidden ? "Show Sidebar" : "Hide Sidebar")
    }
}

/// The gear at the trailing end of the titlebar, which opens Appearance.
///
/// It replaces the "Theme" button that used to sit in the toolbar. There is no
/// toolbar left to put it in, and a titlebar is the conventional home for a
/// single settings affordance.
struct TitlebarActions: View {
    var theme: Theme
    /// The pane layout buttons, beside the gear. Absent in a window without panes.
    var layout: PaneLayout?
    var onLayout: (PaneLayout) -> Void = { _ in }
    /// Broadcast input: on, and whether the layout allows it (split only).
    var broadcasting = false
    var canBroadcast = false
    var onBroadcast: () -> Void = {}
    var onOpenAppearance: () -> Void

    /// Wide enough for the broadcast and layout buttons and the gear.
    static func width(withLayouts: Bool) -> CGFloat {
        withLayouts ? 38 + CGFloat(PaneLayout.allCases.count + 1) * 26 + 18 : 38
    }

    var body: some View {
        HStack(spacing: 0) {
            if let layout {
                broadcastButton
                    .padding(.trailing, 8)
                HStack(spacing: 0) {
                    ForEach(PaneLayout.allCases, id: \.self) { candidate in
                        layoutButton(candidate, isOn: candidate == layout)
                    }
                }
                .padding(.trailing, 10)
            }
            gear
        }
    }

    /// Yellow while on: typing goes to several servers at once.
    private var broadcastButton: some View {
        Button(action: onBroadcast) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle((broadcasting ? theme.ansiYellow : canBroadcast ? theme.textMuted : theme.textFaint).color)
                .frame(width: 24, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(broadcasting ? theme.ansiYellow.color.opacity(0.18) : Color.clear)
                )
                .frame(width: 26, height: Metrics.toolbarHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canBroadcast)
        .modifier(TitlebarHover(theme: theme))
        .help(canBroadcast ? (broadcasting ? "Stop broadcasting input (⌥⌘I)"
                                           : "Broadcast input to every visible pane (⌥⌘I)")
                           : "Open at least two terminal panes to broadcast input")
        .accessibilityLabel("Broadcast input")
        .accessibilityAddTraits(broadcasting ? .isSelected : [])
    }

    private func layoutButton(_ candidate: PaneLayout, isOn: Bool) -> some View {
        Button { onLayout(candidate) } label: {
            Image(systemName: candidate.symbol)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle((isOn ? theme.text : theme.textMuted).color)
                .frame(width: 24, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isOn ? theme.selected.color : Color.clear)
                )
                .frame(width: 26, height: Metrics.toolbarHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(TitlebarHover(theme: theme))
        .help(candidate.help)
        .accessibilityLabel(candidate.title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var gear: some View {
        Button(action: onOpenAppearance) {
            Image(systemName: "gearshape")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: 30, height: Metrics.toolbarHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(TitlebarHover(theme: theme))
        .padding(.trailing, 8)
        .accessibilityLabel("Appearance")
    }
}

extension PaneLayout {
    var symbol: String {
        switch self {
        case .single: "rectangle"
        case .sideBySide: "rectangle.split.2x1"
        case .stacked: "rectangle.split.1x2"
        case .grid: "rectangle.split.2x2"
        }
    }

    /// The View menu's names.
    var title: String {
        switch self {
        case .single: "Single Pane"
        case .sideBySide: "Split Vertically"
        case .stacked: "Split Horizontally"
        case .grid: "Four Panes"
        }
    }

    var help: String {
        switch self {
        case .single: "One pane"
        case .sideBySide: "Two panes side by side (⌘D)"
        case .stacked: "Two panes, one above the other (⇧⌘D)"
        case .grid: "Four panes"
        }
    }
}


struct TitlebarWorkspaceAccessory: View {
    var menu: TitlebarWorkspaceMenu
    var verticalOffset: CGFloat = 0

    private let leadingInset: CGFloat = 7
    var width: CGFloat { menu.width + leadingInset }

    var body: some View {
        menu
            .frame(width: menu.width, height: Metrics.toolbarHeight)
            .overlay(alignment: .leading) {
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(menu.conflicts.isEmpty ? menu.theme.textSecondary.color : menu.theme.ansiYellow.color)
                    Text(menu.displayName)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .medium))
                }
                .foregroundStyle(menu.theme.textSecondary.color)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .modifier(TitlebarHover(theme: menu.theme, width: menu.width))
            .padding(.leading, leadingInset)
            .offset(y: verticalOffset)
    }
}

struct TitlebarWorkspaceMenu: NSViewRepresentable {
    var theme: Theme
    var workspaces: [ConnectionStore.Workspace]
    var activeID: UUID?
    struct FileConflict {
        var id: UUID
        var label: String
    }
    var conflicts: [FileConflict]
    var showTransfer: (UUID) -> Void
    var select: (UUID?) -> Void
    var save: () -> Void
    var update: () -> Void
    var rename: (ConnectionStore.Workspace) -> Void
    var delete: (ConnectionStore.Workspace) -> Void

    private var activeName: String? { workspaces.first { $0.id == activeID }?.name }
    private var font: NSFont { .systemFont(ofSize: 13) }
    private let maximumNameWidth: CGFloat = 360

    var displayName: String {
        guard !workspaces.isEmpty else { return "" }
        let name = activeName ?? "Default"
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        guard (name as NSString).size(withAttributes: attributes).width > maximumNameWidth else { return name }
        var prefix = String(name.prefix(Int(maximumNameWidth)))
        while ((prefix + "…") as NSString).size(withAttributes: attributes).width > maximumNameWidth && !prefix.isEmpty {
            prefix.removeLast()
        }
        return prefix + "…"
    }

    var width: CGFloat {
        let titleWidth = (displayName as NSString).size(withAttributes: [.font: font]).width
        return ceil(titleWidth) + (workspaces.isEmpty ? 36 : 53)
    }

    func makeNSView(context: Context) -> WorkspaceButton {
        let button = WorkspaceButton()
        button.isBordered = false
        button.title = ""
        button.target = button
        button.action = #selector(WorkspaceButton.openMenu)
        return button
    }

    func updateNSView(_ button: WorkspaceButton, context: Context) {
        button.toolTip = activeName ?? "Workspaces"
        button.setAccessibilityLabel(activeName.map { "Workspaces, \($0)" } ?? "Workspaces")
        button.workspaceMenu = makeMenu()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if !workspaces.isEmpty {
            let item = actionItem("Default") { select(nil) }
            item.state = activeID == nil ? .on : .off
            menu.addItem(item)
            for workspace in workspaces {
                let item = actionItem("\(workspace.name) (\(workspace.memory.tabs.count))") {
                    select(workspace.id)
                }
                item.state = workspace.id == activeID ? .on : .off
                item.image = NSImage(systemSymbolName: (workspace.memory.layout ?? .single).symbol,
                                     accessibilityDescription: nil)
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        menu.addItem(actionItem("Save Current Workspace…", action: save))
        if activeID != nil { menu.addItem(actionItem("Update Workspace", action: update)) }
        if !workspaces.isEmpty {
            menu.addItem(.separator())
            let manage = NSMenuItem(title: "Manage Workspaces", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for workspace in workspaces {
                let item = NSMenuItem(title: workspace.name, action: nil, keyEquivalent: "")
                let actions = NSMenu()
                actions.addItem(actionItem("Rename…") { rename(workspace) })
                actions.addItem(actionItem("Delete…") { delete(workspace) })
                item.submenu = actions
                submenu.addItem(item)
            }
            manage.submenu = submenu
            menu.addItem(manage)
        }
        if !conflicts.isEmpty {
            menu.addItem(.separator())
            for conflict in conflicts {
                let item = actionItem("Resolve File Conflict: \(conflict.label)") { showTransfer(conflict.id) }
                item.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
                menu.addItem(item)
            }
        }
        return menu
    }

    private func actionItem(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
        let item = WorkspaceMenuItem(title: title, action: #selector(WorkspaceMenuItem.performAction), keyEquivalent: "")
        item.target = item
        item.handler = action
        return item
    }

    final class WorkspaceButton: NSButton {
        var workspaceMenu: NSMenu?
        override var mouseDownCanMoveWindow: Bool { false }

        @objc func openMenu() {
            let below = isFlipped ? bounds.maxY + 3 : bounds.minY - 3
            workspaceMenu?.popUp(positioning: nil, at: NSPoint(x: 0, y: below), in: self)
        }
    }

    private final class WorkspaceMenuItem: NSMenuItem {
        var handler: (() -> Void)?
        @objc func performAction() { handler?() }
    }
}
