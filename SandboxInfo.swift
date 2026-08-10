import Foundation

/// Whether the app runs inside the App Sandbox (Mac App Store build).
/// The sandbox container id is injected in the environment by the system;
/// its absence means the direct-download build.
enum SandboxInfo {
    static let isSandboxed =
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
}
