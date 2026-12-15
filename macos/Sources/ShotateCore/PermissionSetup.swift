/// A drop is only a request. Advance when macOS reports the grant, or on an explicit skip.
public struct PermissionSetup: Equatable {
    public enum Step: Int, CaseIterable {
        case screen, accessibility, microphone, camera
    }

    public private(set) var granted: Set<Step>
    public private(set) var skipped: Set<Step> = []
    public private(set) var approving: Step?
    private var enteredSettings = false
    public static func shouldPresent(onboarded: Bool, arguments: [String], resumedGrant: Bool) -> Bool {
        !onboarded || arguments.contains("--welcome") || resumedGrant
    }

    public var current: Step? {
        Step.allCases.first { !granted.contains($0) && !skipped.contains($0) }
    }

    public init(granted: Set<Step>) { self.granted = granted }

    public mutating func refresh(_ grants: Set<Step>) {
        granted = grants
        if approving != current { cancel() }
    }

    public mutating func approve() { approving = current }
    public mutating func cancel() {
        approving = nil
        enteredSettings = false
    }

    public mutating func focusChanged(settings: Bool, authenticating: Bool) {
        guard approving != nil else { return }
        if settings { enteredSettings = true }
        else if enteredSettings && !authenticating { cancel() }
    }

    public mutating func skip() {
        guard let current, current != .screen, approving == nil else { return }
        skipped.insert(current)
    }

    public func showDragIcon(settingsVisible: Bool) -> Bool {
        settingsVisible && (approving == .screen || approving == .accessibility)
    }
}
