import AppKit
import Combine
import SwiftUI

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private var menuItem: NSMenuItem?
    private var hosting: MenuHostingView?
    private var contentObserver: AnyCancellable?

    var onOpenEditor: (() -> Void)?
    var onOpenPreferences: (() -> Void)?

    init(model: AppModel) {
        self.model = model
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu = NSMenu(title: AppIdentity.displayName)
        super.init()

        // Menu bar menus ignore the app's appearance.
        menu.appearance = NSAppearance(named: .darkAqua)
        menu.autoenablesItems = false
        menu.showsStateColumn = false
        menu.delegate = self
        statusItem.menu = menu

        if let button = statusItem.button {
            button.setAccessibilityLabel(AppIdentity.displayName)
        }

        installContent()
        refresh()
    }

    func refresh() {
        model.refresh()
        guard let button = statusItem.button else { return }

        let active = model.isActive && model.isTrusted
        let healthy =
            model.isTrusted && (!model.isEnabled || model.problem?.showsInMenuBar != true)
        if healthy, let mark = NSImage(named: "TenuoTemplate") {
            button.image = mark
        } else {
            button.image = NSImage(
                systemSymbolName: "exclamationmark.triangle",
                accessibilityDescription: AppIdentity.displayName)
        }
        button.image?.isTemplate = true
        button.appearsDisabled = !active

        button.toolTip = "\(AppIdentity.displayName) \(statusText)"
    }

    private var statusText: String {
        guard model.isTrusted else { return "needs Accessibility access" }
        guard model.isEnabled else { return "is disabled" }
        if let problem = model.problem { return "– \(problem.status)" }
        return "is active"
    }

    private func installContent() {
        let hosting = MenuHostingView(rootView: makePanelView())
        hosting.autoresizingMask = [.width, .height]
        hosting.setFrameSize(hosting.fittingSize)

        let item = NSMenuItem()
        item.view = hosting
        menu.addItem(item)

        self.menuItem = item
        self.hosting = hosting
        contentObserver = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateContentSize() }
        }
    }

    private func makePanelView() -> MenuPanelView {
        MenuPanelView(model: model, updates: model.updates) { [weak self] in
            self?.closePanel()
            self?.onOpenEditor?()
        } onOpenPreferences: { [weak self] in
            self?.closePanel()
            self?.onOpenPreferences?()
        } onViewUpdate: { [weak self] in
            self?.closePanel()
            self?.model.updates.check()
        } onQuit: { [weak self] in
            self?.closePanel()
            // Let the menu action return before terminating the application.
            DispatchQueue.main.async { [weak self] in self?.model.quit() }
        } onPreviewChange: { [weak self] in
            // Layers with different numbers of swipes need different heights.
            DispatchQueue.main.async { self?.updateContentSize() }
        }
    }

    private func updateContentSize() {
        guard let hosting, let menuItem else { return }
        hosting.layoutSubtreeIfNeeded()

        let size = hosting.fittingSize
        guard size.width > 1, size.height > 1, size != hosting.frame.size else { return }

        hosting.setFrameSize(size)
        menu.itemChanged(menuItem)
    }

    func presentForPreview() {
        refresh()
        guard let button = statusItem.button else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.menu.popUp(
                positioning: nil,
                at: NSPoint(x: button.bounds.midX, y: button.bounds.minY),
                in: button)
        }
    }

    func closePanel() {
        menu.cancelTrackingWithoutAnimation()
        refresh()
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        refresh()
        updateContentSize()
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        refresh()
    }
}

/// Covers the menu's translucent material, which is hard to read over bright windows.
private final class MenuHostingView: NSHostingView<MenuPanelView> {
    private let backdrop: NSBox = {
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0
        box.fillColor = NSColor(DS.Surface.window)
        box.autoresizingMask = [.width, .height]
        return box
    }()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let content = window?.contentView else { return }
        backdrop.frame = content.bounds
        content.addSubview(backdrop, positioned: .below, relativeTo: nil)
    }
}
