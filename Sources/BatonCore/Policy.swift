import Foundation

/// When to let go of a device, and when to go and get it.
public struct Policy: Equatable {
    public var releaseOnSleep: Bool
    public var takeOnWake: Bool
    public var keepTrying: Bool

    public init(releaseOnSleep: Bool, takeOnWake: Bool, keepTrying: Bool) {
        self.releaseOnSleep = releaseOnSleep
        self.takeOnWake = takeOnWake
        self.keepTrying = keepTrying
    }

    public func shouldRelease(paired: Bool) -> Bool { releaseOnSleep && paired }

    /// Whether an awake Mac should quietly check if a device has come free, such
    /// as when the other Mac has just gone to sleep. Not if it's paired here
    /// (it's only idle and will reconnect), and not if it was released here by
    /// hand, or this Mac would take back what was just given away.
    public func shouldCheck(paired: Bool, displayAwake: Bool, releasedByHand: Bool) -> Bool {
        keepTrying && !paired && displayAwake && !releasedByHand
    }

    /// How long to try hard for after a wake, or nil not to. A locked Mac with no
    /// keyboard is one someone can't log in to, so it tries much longer. A Mac
    /// whose display is off (a closed laptop waking briefly by itself) must not
    /// grab anything.
    public func wakeDuration(displayAwake: Bool, locked: Bool) -> TimeInterval? {
        guard takeOnWake, displayAwake else { return nil }
        return locked ? 600 : 120
    }
}
