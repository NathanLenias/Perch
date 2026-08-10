import AppKit
import Carbon.HIToolbox

extension NSColor {
    /// Perch's amber accent, adaptive light/dark (defined in Assets.xcassets).
    static var perchAccent: NSColor { NSColor(named: "AccentAmber") ?? .controlAccentColor }
}

class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem!
    private lazy var shelfWindowController = ShelfWindowController()
    private lazy var settingsWindowController = SettingsWindowController()
    private let dragDetector = DragDetector()
    private var showShelfHotKey: HotKey?
    private var appNapActivity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The bundle id changed from com.perch.app in 2.3.1; defaults live in
        // a per-bundle-id domain, so existing users would lose their settings
        // without this one-time copy. Runs before anything reads a preference.
        migrateDefaultsFromOldBundleID()

        // A menu bar app with no visible window is a prime App Nap target;
        // napping throttles the event monitors, timers and animations the
        // shelf depends on. Opt out (doesn't prevent system sleep).
        appNapActivity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Monitoring drags for the shelf"
        )

        DropStore.cleanOrphans()
        setupMenuBar()
        setupShelfCallbacks()
        dragDetector.delegate = self
        dragDetector.start()

        // ⌥⌘P shows/hides the shelf from anywhere
        showShelfHotKey = HotKey(
            keyCode: UInt32(kVK_ANSI_P),
            modifiers: UInt32(cmdKey | optionKey)
        ) { [weak self] in
            self?.toggleShelf()
        }
    }

    private func migrateDefaultsFromOldBundleID() {
        let defaults = UserDefaults.standard
        let markerKey = "didMigrateFromComPerchApp"
        guard !defaults.bool(forKey: markerKey) else { return }
        defaults.set(true, forKey: markerKey)
        guard let old = defaults.persistentDomain(forName: "com.perch.app") else { return }
        for (key, value) in old where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
    }

    private func setupShelfCallbacks() {
        if let vc = shelfWindowController.window?.contentViewController as? ShelfViewController {
            vc.onBecameEmpty = { [weak self] in
                guard let self else { return }
                self.shelfWindowController.hideShelf()
                self.updateMenuItemTitle()
            }
            vc.onHideRequested = { [weak self] in
                guard let self else { return }
                self.shelfWindowController.hideShelf()
                self.updateMenuItemTitle()
            }
        }
    }

    // MARK: - Menu Bar

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.image = NSImage(named: "MenuBarIcon")
        }

        let menu = NSMenu()

        let showItem = NSMenuItem(
            title: String(localized: "menu.showPerch", defaultValue: "Show Perch"),
            action: #selector(toggleShelf), keyEquivalent: "p"
        )
        showItem.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(showItem)
        menu.addItem(NSMenuItem(
            title: String(localized: "menu.clearPerch", defaultValue: "Clear Perch"),
            action: #selector(clearShelf), keyEquivalent: ""
        ))

        menu.addItem(NSMenuItem.separator())

        menu.addItem(NSMenuItem(
            title: String(localized: "menu.settings", defaultValue: "Settings…"),
            action: #selector(showSettings), keyEquivalent: ","
        ))

        menu.addItem(NSMenuItem.separator())

        menu.addItem(NSMenuItem(
            title: String(localized: "menu.about", defaultValue: "About Perch"),
            action: #selector(showAbout), keyEquivalent: ""
        ))
        menu.addItem(NSMenuItem(
            title: String(localized: "menu.quit", defaultValue: "Quit Perch"),
            action: #selector(quitApp), keyEquivalent: "q"
        ))

        menu.items.forEach { $0.target = self }
        menu.delegate = self
        statusItem.menu = menu
    }

    // MARK: - Actions

    @objc private func toggleShelf() {
        shelfWindowController.toggleShelf()
        updateMenuItemTitle()
    }

    @objc private func clearShelf() {
        if let vc = shelfWindowController.window?.contentViewController as? ShelfViewController {
            vc.clearAll()
        }
    }

    @objc func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc func showSettings() {
        settingsWindowController.show()
    }

    @objc func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    private func updateMenuItemTitle() {
        if let menu = statusItem.menu, let item = menu.items.first {
            item.title = shelfWindowController.isShelfVisible
                ? String(localized: "menu.hidePerch", defaultValue: "Hide Perch")
                : String(localized: "menu.showPerch", defaultValue: "Show Perch")
        }
    }
}

// MARK: - NSMenuDelegate

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        updateMenuItemTitle()
    }
}

// MARK: - DragDetectorDelegate

extension AppDelegate: DragDetectorDelegate {

    func dragDetectorDidDetectDragStart() {
        shelfWindowController.showShelf()
        updateMenuItemTitle()
    }

    func dragDetectorDidDetectDragEnd() {
        // Keep the shelf visible if it has items
        if let vc = shelfWindowController.window?.contentViewController as? ShelfViewController, vc.hasItems {
            return
        }
        shelfWindowController.hideShelf()
        updateMenuItemTitle()
    }
}
