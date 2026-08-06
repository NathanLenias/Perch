import AppKit

/// Which screen the shelf appears on. User-configurable from the settings
/// window, persisted across launches.
///
/// The pinned screen is identified by its hardware UUID
/// (CGDisplayCreateUUIDFromDisplayID), which is stable across reconnections
/// and reboots — display index and localized name are not.
enum ScreenPreference {
    private static let modeKey = "shelfScreenMode"
    private static let uuidKey = "shelfScreenUUID"

    enum Mode: String {
        /// Follow the mouse: the shelf appears on the screen hosting the
        /// cursor when the drag starts. Default, historical behavior.
        case mouse
        /// Always appear on one specific screen.
        case fixed
    }

    static var mode: Mode {
        get { Mode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .mouse }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: modeKey) }
    }

    static var fixedScreenUUID: String? {
        get { UserDefaults.standard.string(forKey: uuidKey) }
        set { UserDefaults.standard.set(newValue, forKey: uuidKey) }
    }

    /// Hardware UUID for a screen, or nil for screens without one
    /// (virtual displays can lack an ID).
    static func uuid(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let cfUUID = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, cfUUID) as String
    }

    /// The screen the preference pins the shelf to, nil when it doesn't
    /// (mouse mode, or the pinned screen is unplugged). Callers fall back
    /// to mouse behavior on nil; the stored preference is never modified,
    /// so pinning resumes as soon as the screen comes back.
    static func pinnedScreen() -> NSScreen? {
        guard mode == .fixed, let stored = fixedScreenUUID else { return nil }
        return NSScreen.screens.first { uuid(for: $0) == stored }
    }
}
