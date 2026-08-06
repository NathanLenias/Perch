import AppKit
import ServiceManagement

/// Dedicated settings window: one pane, stacked sections. Preferences live
/// here only — the menu bar and gear menus just open this window.
class SettingsWindowController: NSWindowController {

    private var launchAtLoginCheckbox: NSButton!
    private var triggerCheckboxes: [(key: String, checkbox: NSButton)] = []
    private var screenPopUp: NSPopUpButton!

    init() {
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "settings.title", defaultValue: "Perch Settings")
        window.isReleasedWhenClosed = false
        super.init(window: window)

        let content = makeContentView()
        window.contentView = content
        window.setContentSize(content.fittingSize)
        window.center()

        // Keep the screen list current while the window is open
        // (displays get plugged and unplugged)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// The app is LSUIElement: without an explicit activation the window
    /// would order front behind the frontmost app, key-less.
    func show() {
        refreshStates()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Content

    private func makeContentView() -> NSView {
        launchAtLoginCheckbox = NSButton(
            checkboxWithTitle: String(localized: "settings.launchAtLogin", defaultValue: "Launch Perch at login"),
            target: self, action: #selector(launchAtLoginToggled(_:))
        )

        triggerCheckboxes = ShelfTriggers.triggerEntries().map { entry in
            let checkbox = NSButton(
                checkboxWithTitle: entry.title,
                target: self, action: #selector(triggerToggled(_:))
            )
            checkbox.identifier = NSUserInterfaceItemIdentifier(entry.key)
            return (entry.key, checkbox)
        }

        screenPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
        screenPopUp.target = self
        screenPopUp.action = #selector(screenChoiceChanged(_:))

        let screenLabel = NSTextField(labelWithString: String(localized: "settings.screen.appearOn", defaultValue: "Appear on:"))
        let screenRow = NSStackView(views: [screenLabel, screenPopUp])
        screenRow.orientation = .horizontal
        screenRow.spacing = 8

        let stack = NSStackView(views: [
            sectionLabel(String(localized: "settings.section.general", defaultValue: "General")),
            launchAtLoginCheckbox,
            sectionLabel(String(localized: "settings.section.showFor", defaultValue: "Show the shelf for")),
        ] + triggerCheckboxes.map(\.checkbox) + [
            sectionLabel(String(localized: "settings.section.screen", defaultValue: "Screen")),
            screenRow,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.setCustomSpacing(16, after: launchAtLoginCheckbox)
        if let lastTrigger = triggerCheckboxes.last?.checkbox {
            stack.setCustomSpacing(16, after: lastTrigger)
        }

        let container = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 340),
        ])
        return container
    }

    private func sectionLabel(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        return label
    }

    // MARK: - State

    /// Re-read everything each time the window shows: launch-at-login can
    /// change behind our back (System Settings), screens get unplugged.
    private func refreshStates() {
        launchAtLoginCheckbox.state = SMAppService.mainApp.status == .enabled ? .on : .off
        for (key, checkbox) in triggerCheckboxes {
            checkbox.state = ShelfTriggers.isEnabled(key) ? .on : .off
        }
        refreshScreenPopUp()
    }

    /// Notification handler for display changes. Skipped while the window is
    /// closed: the next `show()` refreshes via `refreshStates()` anyway, and
    /// there's no visible popup to update in the meantime.
    @objc private func screensChanged() {
        guard window?.isVisible == true else { return }
        refreshScreenPopUp()
    }

    private func refreshScreenPopUp() {
        guard let menu = screenPopUp.menu else { return }
        menu.autoenablesItems = false
        screenPopUp.removeAllItems()

        let mouseItem = NSMenuItem(
            title: String(localized: "settings.screen.mouse", defaultValue: "Screen with the mouse"),
            action: nil, keyEquivalent: ""
        )
        menu.addItem(mouseItem)

        for screen in NSScreen.screens {
            guard let uuid = ScreenPreference.uuid(for: screen) else { continue }
            let item = NSMenuItem(title: screen.localizedName, action: nil, keyEquivalent: "")
            item.representedObject = uuid
            menu.addItem(item)
        }

        switch ScreenPreference.mode {
        case .mouse:
            screenPopUp.select(mouseItem)
        case .fixed:
            let stored = ScreenPreference.fixedScreenUUID
            if let match = menu.items.first(where: { ($0.representedObject as? String) == stored }) {
                screenPopUp.select(match)
            } else {
                // Pinned screen currently unplugged: show it selected but
                // grayed out, without touching the stored preference —
                // pinning resumes when the screen comes back
                let item = NSMenuItem(
                    title: String(localized: "settings.screen.disconnected", defaultValue: "Disconnected screen"),
                    action: nil, keyEquivalent: ""
                )
                item.representedObject = stored
                item.isEnabled = false
                menu.addItem(item)
                screenPopUp.select(item)
            }
        }

        // The popup's fitting size depends on its longest title (screen
        // names vary a lot), which isn't known until it's populated above —
        // re-fit the window now instead of sizing it once at init.
        if let content = window?.contentView {
            window?.setContentSize(content.fittingSize)
        }
    }

    // MARK: - Actions

    @objc private func launchAtLoginToggled(_ sender: NSButton) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            // Registration failed — fall through and reflect the real state
        }
        sender.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func triggerToggled(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        ShelfTriggers.toggle(key)
    }

    @objc private func screenChoiceChanged(_ sender: NSPopUpButton) {
        if let uuid = sender.selectedItem?.representedObject as? String {
            ScreenPreference.mode = .fixed
            ScreenPreference.fixedScreenUUID = uuid
        } else {
            ScreenPreference.mode = .mouse
        }
    }
}
