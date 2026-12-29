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

        Self.configureShelfWindow(window)
        window.contentViewController = ShelfViewController()

        // The window server sometimes drops the all-spaces tag (historically:
        // the shelf would end up captive of a single desktop). Watch space
        // changes so we can re-assert it whenever that happens.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(activeSpaceDidChange),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )

        installSpacesDiagnostics()
        installWindowObservers(window)

        let watchdog = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.captureWatchdogTick()
        }
        watchdog.tolerance = 0.5
    }

    /// Shared between init and the capture repair: a rebuilt window must be
    /// configured identically to the original.
    private static func configureShelfWindow(_ window: NSWindow) {
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.collectionBehavior = shelfCollectionBehavior
        window.isMovableByWindowBackground = false
        window.hidesOnDeactivate = false
    }

    // MARK: - Spaces-capture diagnostics (episode 3)

    /// Logs every event that could correlate with the tag loss: sleep/wake
    /// cycles (system, screens, session — the prime suspects). Wake events
    /// also arm a capture check: episode 4 logs showed the capture engaging
    /// during sleep/wake with no app activity in between.
    private func installSpacesDiagnostics() {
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
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.logWindowState("screen-parameters-changed")
        }
    }

    /// Observers bound to a specific window object; re-registered on rebuild.
    private var windowObserverTokens: [NSObjectProtocol] = []

    private func installWindowObservers(_ window: NSWindow) {
        let center = NotificationCenter.default
        windowObserverTokens = [
            center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                self?.logWindowState("occlusion-changed")
            },
            center.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                self?.logWindowState("window-changed-screen")
            },
        ]
    }

    private func removeWindowObservers() {
        windowObserverTokens.forEach(NotificationCenter.default.removeObserver)
        windowObserverTokens = []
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

    // MARK: - Spaces-capture detection and repair (episodes 4-5)

    private var captureStrikes = 0
    private var lastRebuildDate = Date.distantPast

    /// Periodic watchdog, NOT event-driven: episode 5 showed that resetting
    /// an event-scheduled check on every show/space-change lets the user's
    /// own space hunting starve the confirmation forever. A fixed-cadence
    /// sampler cannot be starved.
    ///
    /// Signals (episode 4-5 logs): a healthy canJoinAllSpaces window is on
    /// the active space by definition, so `isOnActiveSpace == false` that
    /// PERSISTS across samples means the tag is functionally dead (episode 2
    /// documented this API lying in the other direction, so occlusion is
    /// kept as a second detection arm). Transition flickers last about a
    /// second; two consecutive bad samples 2 s apart rule them out.
    private func captureWatchdogTick() {
        guard isShelfVisible, let window = window else {
            captureStrikes = 0
            return
        }
        // Mid-animation frames (slide-in/out) legitimately read as occluded;
        // only sample a settled window (episode 6 logs: strikes at alpha 0.33)
        guard window.alphaValue == 1 else { return }
        let occluded = !window.occlusionState.contains(.visible)
        let offActiveSpace = !window.isOnActiveSpace
        guard occluded || offActiveSpace else {
            captureStrikes = 0
            return
        }
        captureStrikes += 1
        logWindowState("capture-strike-\(self.captureStrikes)")
        if captureStrikes >= 2 {
            captureStrikes = 0
            logWindowState("capture-confirmed")
            // A rebuild storm would mean the detection is broken; cap the rate
            // (a false positive — e.g. another floating panel covering the shelf —
            // is harmless but must not loop)
            guard Date().timeIntervalSince(lastRebuildDate) > 10 else {
                spacesLog.notice("rebuild-skipped: last rebuild under 10s ago")
                return
            }
            rebuildShelfWindow()
        }
    }

    /// Last-resort repair: the window server sometimes permanently ignores
    /// our collectionBehavior (episode 4: the property reads back correctly
    /// while the window stays bound to one space, and re-setting it changes
    /// nothing — 19 failed reasserts on record). A brand-new window gets a
    /// fresh, honored registration, which is what every relaunch proved.
    /// The content view controller is re-hosted as-is: items survive.
    private func rebuildShelfWindow() {
        guard let oldWindow = window else { return }
        lastRebuildDate = Date()
        logWindowState("rebuild-window-begin")

        let viewController = oldWindow.contentViewController
        oldWindow.contentViewController = nil

        let newWindow = ShelfPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        Self.configureShelfWindow(newWindow)
        newWindow.contentViewController = viewController

        removeWindowObservers()
        window = newWindow
        installWindowObservers(newWindow)

        oldWindow.orderOut(nil)

        if isShelfVisible {
            animationGeneration += 1
            newWindow.setFrame(shelfFrame(for: currentScreen, offScreen: false), display: true)
            newWindow.alphaValue = 1
            newWindow.orderFront(nil)
        } else {
            newWindow.setFrame(shelfFrame(for: currentScreen, offScreen: true), display: false)
        }
        logWindowState("rebuild-window-done")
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
        guard var window = window else { return }
        logWindowState("show-shelf")
        if isShelfVisible {
            reassertVisible(window)
            return
        }
        // A captured window reports itself off the active space while still
        // hidden (episode 7 logs: this predicted every invisible show, and
        // the capture survives hide/show cycles). Swap in a fresh window
        // before showing instead of letting the watchdog notice 2-4 s later,
        // or never if the drag is shorter than that. Rebuilding a healthy
        // window by mistake only costs a few milliseconds.
        if !window.isOnActiveSpace {
            rebuildShelfWindow()
            guard let freshWindow = self.window else { return }
            window = freshWindow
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
