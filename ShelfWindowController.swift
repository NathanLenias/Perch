import AppKit
import os

/// Diagnostic logging for the Spaces-capture bug (episode 3). Every event
/// that could correlate with the window server dropping the all-spaces tag
/// gets a timestamped entry in the unified log. Read back with:
///   log show --predicate 'subsystem == "com.perchformac.perch"' --last 2d --style compact
private let spacesLog = Logger(subsystem: "com.perchformac.perch", category: "spaces")

class ShelfWindowController: NSWindowController {

    init() {
        let window = ShelfPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)

        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.collectionBehavior = Self.shelfCollectionBehavior
        window.isMovableByWindowBackground = false
        window.hidesOnDeactivate = false

        let viewController = ShelfViewController()
        window.contentViewController = viewController

        // The window server sometimes drops the all-spaces tag (historically:
        // the shelf would end up captive of a single desktop). Watch space
        // changes so we can re-assert it whenever that happens.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(activeSpaceDidChange),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )

        installSpacesDiagnostics(window)
    }

    // MARK: - Spaces-capture diagnostics (episode 3)

    /// Logs every event that could correlate with the tag loss: sleep/wake
    /// cycles (system, screens, session — the prime suspects), occlusion and
    /// screen changes on the shelf window itself.
    private func installSpacesDiagnostics(_ window: NSWindow) {
        let screens = NSScreen.screens.map(\.localizedName).joined(separator: ", ")
        spacesLog.notice("init: screens=[\(screens, privacy: .public)]")

        let workspaceEvents: [(Notification.Name, String)] = [
            (NSWorkspace.willSleepNotification, "system-will-sleep"),
            (NSWorkspace.didWakeNotification, "system-did-wake"),
            (NSWorkspace.screensDidSleepNotification, "screens-did-sleep"),
            (NSWorkspace.screensDidWakeNotification, "screens-did-wake"),
            (NSWorkspace.sessionDidBecomeActiveNotification, "session-active"),
            (NSWorkspace.sessionDidResignActiveNotification, "session-resigned"),
        ]
        for (name, label) in workspaceEvents {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.logWindowState(label)
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            self?.logWindowState("occlusion-changed")
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
            self?.logWindowState("window-changed-screen")
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.logWindowState("screen-parameters-changed")
        }
    }

    /// One-line snapshot of everything we know about the window's real state.
    /// `occluded` is the candidate honest signal: a window captive of another
    /// space is not visible in the occlusion sense, while `isOnActiveSpace`
    /// is known to lie (it derives from the collectionBehavior we set).
    private func logWindowState(_ event: String) {
        guard let window = window else {
            spacesLog.notice("\(event, privacy: .public): no window")
            return
        }
        let occluded = !window.occlusionState.contains(.visible)
        let screen = window.screen?.localizedName ?? "nil"
        spacesLog.notice("\(event, privacy: .public): shouldBeVisible=\(self.isShelfVisible) isVisible=\(window.isVisible) occluded=\(occluded) onActiveSpace=\(window.isOnActiveSpace) behavior=\(window.collectionBehavior.rawValue) alpha=\(window.alphaValue) frame=\(String(describing: window.frame), privacy: .public) screen=\(screen, privacy: .public)")
    }

    /// One window shown on every desktop: .canJoinAllSpaces spans all spaces,
    /// .fullScreenAuxiliary lets it appear over full-screen apps.
    private static let shelfCollectionBehavior: NSWindow.CollectionBehavior =
        [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]

    /// Re-assert the all-spaces behavior on every space change, without
    /// conditions: `isOnActiveSpace` computes its answer from the collection
    /// behavior we set, so it keeps saying yes even when the window server
    /// has captured the window on a single space. Don't ask — re-assert.
    /// Idempotent and cheap.
    @objc private func activeSpaceDidChange() {
        logWindowState("space-changed")
        guard isShelfVisible, let window = window else { return }
        reassertVisible(window)
    }

    /// Fully restores the "visible shelf" state: behavior tag, on-screen
    /// frame, opacity, ordering. Repair paths must restore everything —
    /// re-ordering a window stuck at alpha 0 or off screen shows nothing.
    private func reassertVisible(_ window: NSWindow) {
        logWindowState("reassert-before")
        animationGeneration += 1
        window.collectionBehavior = Self.shelfCollectionBehavior
        window.setFrame(shelfFrame(for: currentScreen, offScreen: false), display: true)
        window.alphaValue = 1
        window.orderFront(nil)
        logWindowState("reassert-after")
        // The recapture (episode 3) happens asynchronously after the
        // reassert; snapshot the state once the window server has had
        // time to yank the window back
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.logWindowState("reassert-verdict-1s")
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Positioning

    private let shelfWidth: CGFloat = 380
    private let shelfHeight: CGFloat = 540

    private var currentScreen: NSScreen {
        // Pinned screen first; silent fallback to the mouse screen when the
        // preference doesn't resolve (mouse mode, or screen unplugged)
        if let pinned = ScreenPreference.pinnedScreen() { return pinned }
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func shelfFrame(for screen: NSScreen, offScreen: Bool) -> NSRect {
        let visibleFrame = screen.visibleFrame
        let y = visibleFrame.origin.y + (visibleFrame.height - shelfHeight) / 2
        let x = offScreen ? visibleFrame.origin.x - shelfWidth : visibleFrame.origin.x + 12

        return NSRect(x: x, y: y, width: shelfWidth, height: shelfHeight)
    }

    // MARK: - Show / Hide with animation

    var isShelfVisible = false

    /// Incremented on every show/hide so a stale hide animation's completion
    /// handler can't order the window out after a newer show started.
    private var animationGeneration = 0

    func showShelf() {
        guard let window = window else { return }
        logWindowState("show-shelf")
        if isShelfVisible {
            reassertVisible(window)
            return
        }
        let screen = currentScreen
        isShelfVisible = true
        animationGeneration += 1

        // Re-assert on every show: the tag can get dropped by the window
        // server (e.g. when ordering front during a space transition)
        window.collectionBehavior = Self.shelfCollectionBehavior
        window.setFrame(shelfFrame(for: screen, offScreen: true), display: false)
        window.alphaValue = 0
        window.orderFront(nil)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(shelfFrame(for: screen, offScreen: false), display: true)
            window.animator().alphaValue = 1
        }
    }

    func hideShelf() {
        guard isShelfVisible else { return }
        guard let window = window else { return }
        logWindowState("hide-shelf")
        let screen = currentScreen
        isShelfVisible = false
        animationGeneration += 1
        let generation = animationGeneration

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().setFrame(self.shelfFrame(for: screen, offScreen: true), display: true)
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // A newer show/hide started during this animation — don't touch the window
            guard let self, generation == self.animationGeneration else { return }
            window.orderOut(nil)
            window.alphaValue = 1
        })
    }

    func toggleShelf() {
        if isShelfVisible { hideShelf() } else { showShelf() }
    }

}

// MARK: - ShelfPanel (non-activating panel)

private class ShelfPanel: NSPanel {
    // Accepting key status lets the shelf receive Cmd+V/Cmd+C after a click;
    // the .nonactivatingPanel style keeps the app from stealing activation.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              let vc = contentViewController as? ShelfViewController else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "v":
            vc.pasteFromClipboard()
            return true
        case "c":
            vc.copySelection()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}
