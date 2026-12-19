import Foundation

/// What the transfer logic needs from a Bluetooth device. The real one wraps
/// IOBluetooth; tests use a simulated keyboard.
public protocol Peripheral: AnyObject {
    var isPaired: Bool { get }
    var isConnected: Bool { get }
    /// Delete this Mac's pairing record. Reports nothing, so callers must check.
    func forget()
    /// Listen for the device, stopping as soon as it connects or announces itself.
    func find(timeout: TimeInterval) -> Sighting
    /// Reconnect using an existing pairing.
    func connect()
    /// Pair from scratch, waiting at most `timeout` seconds. Returns an error, or nil.
    func pair(timeout: TimeInterval) -> String?
}

public enum Sighting { case connected, announcing, notSeen }

public protocol Clock: AnyObject {
    var now: TimeInterval { get }
    func wait(_ seconds: TimeInterval)
}

public enum ReleaseResult: Equatable {
    /// `bounces`: how often the device came back and had to be removed again.
    /// `wasConnected` false means the device never heard it was let go.
    case released(bounces: Int, wasConnected: Bool)
    case notPairedHere
    case stillHeld
}

public enum TakeResult: Equatable {
    case taken(attempts: Int)
    case alreadyHere
    /// `seen`: whether the device ever announced itself.
    case failed(lastError: String, seen: Bool)
}

/// What it took to get a released device to answer, easiest first.
public enum Wakeup: CaseIterable, Equatable {
    case callingIt, listening, pressingKeys, powerCycling
}

public final class Transfer {
    /// macOS can sit on an unpair request: 8.3 seconds has been seen on a real
    /// keyboard. Giving up sooner means fighting a release that is working.
    public static let removalTimeout: TimeInterval = 20

    private let device: Peripheral
    private let clock: Clock
    private let log: (String) -> Void

    public init(device: Peripheral, clock: Clock, log: @escaping (String) -> Void) {
        self.device = device
        self.clock = clock
        self.log = log
    }

    private var isHeld: Bool { device.isPaired || device.isConnected }

    /// Let go of the device, and prove it. Being disconnected isn't enough: a
    /// Magic device returns to any Mac that still holds its pairing. So this
    /// removes the pairing even when the device is idle, then watches for it
    /// coming back.
    public func release(
        maxRemovals: Int = 4, removalTimeout: TimeInterval = Transfer.removalTimeout, watch: TimeInterval = 12,
        onFree: () -> Void = {}
    ) -> ReleaseResult {
        guard isHeld else { return .notPairedHere }
        let wasConnected = device.isConnected
        var removals = 0
        var bounces = 0
        var announced = false

        while removals < maxRemovals {
            removals += 1
            log("removing pairing (try \(removals))")
            device.forget()
            guard waitUntil(removalTimeout, { !self.isHeld }) else {
                log("still \(device.isConnected ? "connected" : "paired") after \(Int(removalTimeout))s")
                continue
            }
            log("pairing is gone")
            if !announced {
                announced = true
                onFree()
            }
            guard waitUntil(watch, { self.isHeld }) else {
                return .released(bounces: bounces, wasConnected: wasConnected)
            }
            bounces += 1
            log("came back: paired=\(device.isPaired) connected=\(device.isConnected)")
        }
        return .stillHeld
    }

    /// Take the device, and only report success once it has stayed connected.
    ///
    /// A just-released device answers a direct call, perhaps only briefly, so
    /// for `callOnly` seconds this calls back to back: start it before the other
    /// Mac releases and a call is already in progress when the device is free.
    /// After that it also listens, for a device that was turned off and on.
    public func take(
        timeout: TimeInterval = 90, callOnly: TimeInterval = 45, pairTimeout: TimeInterval = 15,
        settle: TimeInterval = 4
    ) -> TakeResult {
        if device.isPaired && device.isConnected { return .alreadyHere }
        let start = clock.now
        let deadline = start + timeout
        var attempts = 0
        var seen = false
        var lastError = "it never answered"

        if device.isPaired {
            // Calling means pairing afresh, which an old pairing would block.
            log("this Mac has an old pairing, checking if it still works")
            if device.find(timeout: 3) == .connected && staysConnected(settle) {
                return .taken(attempts: 0)
            }
            log("removing the old pairing")
            device.forget()
            if !waitUntil(Self.removalTimeout, { !self.isHeld }) {
                return .failed(lastError: "couldn't remove the old pairing", seen: false)
            }
        }

        log("calling it")
        while clock.now < deadline {
            var announcing = false
            if clock.now - start >= callOnly {
                if attempts > 0 && !seen { log("no answer yet, listening for it too") }
                announcing = device.find(timeout: min(4, deadline - clock.now)) == .announcing
                if announcing {
                    seen = true
                    log("found it")
                }
            }
            let remaining = deadline - clock.now
            guard remaining > 0 else { break }
            attempts += 1
            if let error = device.pair(timeout: min(announcing ? pairTimeout : 6, remaining)) {
                lastError = error
                log("call \(attempts): \(error)")
                // Instant failures would otherwise spin.
                clock.wait(0.1)
            } else {
                seen = true
                log("call \(attempts): it answered and paired")
                if !device.isConnected { device.connect() }
                if staysConnected(settle) { return .taken(attempts: attempts) }
                lastError = "paired, but the connection dropped"
                log(lastError)
            }
        }
        return .failed(lastError: lastError, seen: seen)
    }

    /// Take the device without anyone asking, such as after a wake. Unlike
    /// `take`, this keeps an existing pairing until the device shows it's stale
    /// by announcing itself, since it may just be asleep and about to reconnect.
    public func takeInBackground(timeout: TimeInterval) -> TakeResult {
        let deadline = clock.now + timeout
        while device.isPaired && !device.isConnected {
            let remaining = deadline - clock.now
            guard remaining > 0 else { return .failed(lastError: "it never reconnected", seen: false) }
            if device.find(timeout: min(10, remaining)) == .announcing {
                log("it has forgotten this Mac, pairing again")
                device.forget()
                if !waitUntil(Self.removalTimeout, { !self.isHeld }) {
                    return .failed(lastError: "couldn't remove the old pairing", seen: true)
                }
            }
        }
        // Someone may turn it on at any point, so listen from the start too.
        return take(timeout: max(0, deadline - clock.now), callOnly: 0)
    }

    /// Release the device, then try to get it back on this same Mac, one step at
    /// a time, to learn what a released device responds to. Returns nil if
    /// nothing worked. Call with the device connected.
    public func findWakeup(onStep: (Wakeup) -> Void) -> Wakeup? {
        device.forget()
        guard waitUntil(Self.removalTimeout, { !self.isHeld }) else {
            log("this Mac didn't let go of it")
            return nil
        }
        log("released")
        for step in Wakeup.allCases {
            onStep(step)
            let deadline = clock.now + (step == .powerCycling ? 60 : 18)
            while clock.now < deadline {
                // Calling goes straight to pairing. The other steps wait for the
                // device to announce itself; key presses also get called.
                if step != .callingIt {
                    let sighting = device.find(timeout: min(6, deadline - clock.now))
                    if sighting == .announcing { log("it's announcing itself") }
                    if sighting == .notSeen && step != .pressingKeys { continue }
                }
                if let error = device.pair(timeout: 6) {
                    log("no luck: \(error)")
                    clock.wait(0.5)
                    continue
                }
                if !device.isConnected { device.connect() }
                if staysConnected(4) { return step }
                log("paired, but the connection dropped")
            }
        }
        return nil
    }

    private func staysConnected(_ seconds: TimeInterval) -> Bool {
        guard waitUntil(5, { self.device.isConnected }) else { return false }
        return !waitUntil(seconds, { !self.device.isConnected })
    }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = clock.now + timeout
        while true {
            if condition() { return true }
            if clock.now >= deadline { return false }
            clock.wait(0.25)
        }
    }
}
