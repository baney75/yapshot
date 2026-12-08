import CoreGraphics
import Foundation

/// A macOS privacy list permission that Yapshot can help the user grant by dragging the app tile
/// into System Settings.
public enum PermissionKind: String, Equatable, CaseIterable, Sendable {
    case screenRecording
    case accessibility

    /// Deep-link URL to the matching System Settings pane.
    public var settingsURLString: String {
        switch self {
        case .screenRecording:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .accessibility:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        }
    }

    /// Screen Recording requires relaunching the process before `CGPreflightScreenCaptureAccess` turns true.
    public var requiresRelaunch: Bool {
        self == .screenRecording
    }
}

/// Lifecycle state of the floating drag-into-System-Settings guide.
public enum PermissionGuidePhase: Equatable, Sendable {
    case waiting
    case showing
    case done
    case closed
}

/// A single window entry reported by `CGWindowListCopyWindowInfo`.
public struct WindowEntry: Equatable, Sendable {
    public let owner: String
    public let layer: Int
    public let frame: CGRect
    public let onScreen: Bool
    public let alpha: Double

    public init(owner: String, layer: Int, frame: CGRect, onScreen: Bool = true, alpha: Double = 1) {
        self.owner = owner
        self.layer = layer
        self.frame = frame
        self.onScreen = onScreen
        self.alpha = alpha
    }
}

/// Result of inspecting the macOS window list while guiding a permission grant.
public struct WindowSnapshot: Equatable, Sendable {
    /// Main System Settings window frame in CoreGraphics top-left coordinates, if visible.
    public let settingsFrame: CGRect?
    /// True when Touch ID, a password sheet, or another modal dialog is on screen and the helper must hide.
    public let modalOpen: Bool

    public init(settingsFrame: CGRect?, modalOpen: Bool) {
        self.settingsFrame = settingsFrame
        self.modalOpen = modalOpen
    }
}

/// Pure geometry, window-server classification, and state transitions for Yapshot's
/// floating drag-into-System-Settings permission helper.
public enum PermissionGuide {
    public static let systemSettingsOwners: Set<String> = [
        "System Settings",
        "System Preferences",
    ]

    public static let modalOwners: Set<String> = [
        "SecurityAgent",
        "CoreServicesUIAgent",
        "LocalAuthenticationUIAgent",
        "UniversalAccessAuthWarn",
        "UserNotificationCenter",
        "Open and Save Panel Service",
    ]

    /// True on macOS 27.3+ where System Settings protects the list with a `+` picker flow
    /// and the guide sits cleanly above Settings.
    public static func isProtectedMode(major: Int, minor: Int) -> Bool {
        major > 27 || (major == 27 && minor >= 3)
    }

    /// Plain-language list name shown in System Settings for this OS version.
    public static func listName(for kind: PermissionKind, major: Int, minor: Int) -> String {
        switch kind {
        case .screenRecording:
            return major >= 15 ? "Screen & System Audio Recording" : "Screen Recording"
        case .accessibility:
            if isProtectedMode(major: major, minor: minor) {
                return "System & App Protection Override"
            }
            if major == 27 {
                return "Device Control and Data Access"
            }
            return "Accessibility"
        }
    }

    /// Returns the bundle URL only when running from an actual `.app` bundle that can be dragged into System Settings.
    public static func dragBundleURL(_ bundleURL: URL) -> URL? {
        bundleURL.pathExtension.lowercased() == "app" ? bundleURL : nil
    }

    /// Inspects on-screen windows to locate System Settings and detect auth/modal sheets.
    public static func analyzeWindows(_ entries: [WindowEntry]) -> WindowSnapshot {
        var bestSettings: CGRect?
        var bestArea: CGFloat = 0
        var settingsWindowCount = 0
        var modalOpen = false

        for entry in entries {
            guard entry.onScreen, entry.alpha > 0.01 else { continue }
            let w = entry.frame.width
            let h = entry.frame.height
            if w < 10 || h < 10 { continue }

            if modalOwners.contains(entry.owner) {
                if w >= 80 && h >= 50 {
                    modalOpen = true
                }
                continue
            }

            if systemSettingsOwners.contains(entry.owner) {
                if entry.layer == 0 && w >= 300 && h >= 300 {
                    settingsWindowCount += 1
                    let area = w * h
                    if area > bestArea {
                        bestArea = area
                        bestSettings = entry.frame
                    }
                } else if entry.layer > 0 && w >= 140 && h >= 80 {
                    // Sheet or modal prompt attached to System Settings.
                    modalOpen = true
                }
                continue
            }

            // High-layer modal panels (e.g. Touch ID or auth sheets at modal/status layer).
            if entry.layer >= 8 && entry.layer < 25 && w >= 180 && h >= 100 {
                modalOpen = true
            }
        }

        if settingsWindowCount >= 2 {
            modalOpen = true
        }

        return WindowSnapshot(settingsFrame: bestSettings, modalOpen: modalOpen)
    }

    /// Converts a CoreGraphics top-left rect into AppKit bottom-left coordinates using the primary display height.
    public static func appKitRect(fromCG cgRect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(
            x: cgRect.origin.x,
            y: primaryHeight - cgRect.maxY,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    /// Places the floating helper beside System Settings (left preferred, right fallback) or above it
    /// in macOS 27.3+ protected mode, clamped inside the screen containing Settings so it never obscures
    /// the Privacy list on the right half of Settings.
    public static func panelFrame(
        beside settings: CGRect,
        screens: [CGRect],
        size: CGSize,
        gap: CGFloat = 14,
        protectedMode: Bool = false
    ) -> CGRect {
        let screen = screens.max(by: { intersectionArea(settings, $0) < intersectionArea(settings, $1) })
            ?? CGRect(x: settings.minX - size.width - gap, y: settings.minY, width: settings.width + size.width + gap * 2, height: settings.height + size.height + gap * 2)

        if protectedMode {
            let x = clamp(settings.midX - size.width / 2, min: screen.minX + gap, max: screen.maxX - size.width - gap)
            let aboveY = settings.maxY + gap
            let y: CGFloat
            if aboveY + size.height <= screen.maxY - gap {
                y = aboveY
            } else {
                y = clamp(settings.maxY - size.height, min: screen.minY + gap, max: screen.maxY - size.height - gap)
            }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }

        // Align near the top-middle of System Settings so the drag row lines up comfortably with the Privacy list.
        let idealY = clamp(
            settings.maxY - size.height - 64,
            min: screen.minY + gap,
            max: screen.maxY - size.height - gap
        )

        let leftX = settings.minX - size.width - gap
        if leftX >= screen.minX + gap {
            return CGRect(x: leftX, y: idealY, width: size.width, height: size.height)
        }

        let rightX = settings.maxX + gap
        if rightX + size.width <= screen.maxX - gap {
            return CGRect(x: rightX, y: idealY, width: size.width, height: size.height)
        }

        // Tight screen fallback: tuck against the left edge of Settings rather than covering the list on the right.
        let fallbackX = clamp(settings.minX + gap, min: screen.minX + gap, max: screen.maxX - size.width - gap)
        return CGRect(x: fallbackX, y: idealY, width: size.width, height: size.height)
    }

    /// Computes the next lifecycle phase from live permission and window-server state.
    public static func nextPhase(
        current: PermissionGuidePhase,
        granted: Bool,
        hasSettings: Bool,
        modalOpen: Bool,
        dismissed: Bool
    ) -> PermissionGuidePhase {
        if dismissed || current == .closed { return .closed }
        if granted { return .done }
        if modalOpen || !hasSettings { return .waiting }
        return .showing
    }

    private static func intersectionArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let r = a.intersection(b)
        return r.isNull ? 0 : r.width * r.height
    }

    private static func clamp(_ value: CGFloat, min low: CGFloat, max high: CGFloat) -> CGFloat {
        if high < low { return low }
        return Swift.min(Swift.max(value, low), high)
    }
}
