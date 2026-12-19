import XCTest

@testable import BatonCore

/// A simulated keyboard, with events scheduled on simulated time.
final class FakeKeyboard: Peripheral, Clock {
    var now: TimeInterval = 0
    var isPaired: Bool
    var isConnected: Bool
    var forgets = 0
    var ignoredForgets = 0
    var forgetDelay: TimeInterval = 0
    var pairResults: [String?] = []
    var connectWorks = true
    var events: [(at: TimeInterval, run: (FakeKeyboard) -> Void)] = []
    var onForget: (FakeKeyboard) -> Void = { _ in }
    var onPair: (FakeKeyboard) -> Void = { _ in }

    init(paired: Bool, connected: Bool) {
        isPaired = paired
        isConnected = connected
    }

    func wait(_ seconds: TimeInterval) {
        now += seconds
        let due = events.filter { $0.at <= now }
        events.removeAll { $0.at <= now }
        due.forEach { $0.run(self) }
    }
    func forget() {
        forgets += 1
        if forgets <= ignoredForgets { return }
        if forgetDelay > 0 {
            events.append((now + forgetDelay, { $0.isPaired = false; $0.isConnected = false }))
            return
        }
        isPaired = false
        isConnected = false
        onForget(self)
    }
    /// When it starts announcing itself, if ever.
    var announcesAt: TimeInterval? = 0
    func find(timeout: TimeInterval) -> Sighting {
        let deadline = now + timeout
        while now < deadline {
            if isConnected { return .connected }
            if let announcesAt, now >= announcesAt { return .announcing }
            wait(0.25)
        }
        return .notSeen
    }
    func connect() { if isPaired && connectWorks { isConnected = true } }
    /// When set, it only answers calls in this window, like a just-released one.
    var answers: ClosedRange<TimeInterval>?
    func pair(timeout: TimeInterval) -> String? {
        if let answers {
            let deadline = now + timeout
            while !answers.contains(now) {
                if now >= deadline { return "no answer" }
                wait(0.1)
            }
        }
        let error = pairResults.isEmpty ? nil : pairResults.removeFirst()
        wait(error == nil ? 1 : timeout)
        if error == nil {
            isPaired = true
            isConnected = true
            onPair(self)
        }
        return error
    }
    var transfer: Transfer { Transfer(device: self, clock: self, log: { _ in }) }
}

final class BatonTests: XCTestCase {
    func testCleanRelease() {
        let k = FakeKeyboard(paired: true, connected: true)
        XCTAssertEqual(k.transfer.release(), .released(bounces: 0, wasConnected: true))
        XCTAssertEqual(k.forgets, 1)
    }

    func testIdleKeyboardIsStillUnpaired() {
        let k = FakeKeyboard(paired: true, connected: false)
        XCTAssertEqual(k.transfer.release(), .released(bounces: 0, wasConnected: false))
        XCTAssertFalse(k.isPaired)
    }

    func testKeyboardThatComesBackIsRemovedAgain() {
        let k = FakeKeyboard(paired: true, connected: true)
        k.onForget = { k in
            guard k.forgets == 1 else { return }
            k.events.append((k.now + 2, { $0.isPaired = true; $0.isConnected = true }))
        }
        var announcements = 0
        XCTAssertEqual(
            k.transfer.release(onFree: { announcements += 1 }), .released(bounces: 1, wasConnected: true))
        XCTAssertEqual(k.forgets, 2)
        XCTAssertEqual(announcements, 1)
    }

    func testSlowRemovalIsWaitedForNotRepeated() {
        let k = FakeKeyboard(paired: true, connected: true)
        k.forgetDelay = 8.3
        XCTAssertEqual(k.transfer.release(), .released(bounces: 0, wasConnected: true))
        XCTAssertEqual(k.forgets, 1)
    }

    func testFindWakeupSurvivesSlowRemoval() {
        let k = FakeKeyboard(paired: true, connected: true)
        k.forgetDelay = 8.3
        XCTAssertEqual(k.transfer.findWakeup { _ in }, .callingIt)
    }

    func testIgnoredRemovalIsRetried() {
        let k = FakeKeyboard(paired: true, connected: true)
        k.ignoredForgets = 1
        XCTAssertEqual(k.transfer.release(), .released(bounces: 0, wasConnected: true))
        XCTAssertEqual(k.forgets, 2)
    }

    func testNeverClaimsReleaseWhileStillPaired() {
        let k = FakeKeyboard(paired: true, connected: true)
        k.ignoredForgets = .max
        var announced = false
        XCTAssertEqual(k.transfer.release(onFree: { announced = true }), .stillHeld)
        XCTAssertFalse(announced)
    }

    func testReleaseWhenNotPaired() {
        let k = FakeKeyboard(paired: false, connected: false)
        XCTAssertEqual(k.transfer.release(), .notPairedHere)
        XCTAssertEqual(k.forgets, 0)
    }

    func testTakeRetriesUntilPaired() {
        let k = FakeKeyboard(paired: false, connected: false)
        k.pairResults = ["busy", "busy", nil]
        XCTAssertEqual(k.transfer.take(), .taken(attempts: 3))
    }

    func testTakeCatchesABriefWindowWheneverTheOtherMacReleases() {
        for releasedAt in stride(from: 0.5, through: 40, by: 0.5) {
            let k = FakeKeyboard(paired: false, connected: false)
            k.announcesAt = nil
            k.answers = releasedAt...(releasedAt + 1)
            guard case .taken = k.transfer.take() else {
                XCTFail("missed a release at \(releasedAt)s")
                continue
            }
        }
    }

    func testTakeFindsAPowerCycledKeyboardLate() {
        let k = FakeKeyboard(paired: false, connected: false)
        k.announcesAt = 60
        k.answers = 60...200
        guard case .taken = k.transfer.take() else { return XCTFail("not taken") }
    }

    func testTakeClearsAnOldPairingSoItCanCall() {
        let k = FakeKeyboard(paired: true, connected: false)
        k.announcesAt = nil
        k.answers = 8...9
        guard case .taken = k.transfer.take() else { return XCTFail("not taken") }
        XCTAssertEqual(k.forgets, 1)
    }

    func testKeyboardThatStillKnowsThisMacJustConnects() {
        let k = FakeKeyboard(paired: true, connected: false)
        k.announcesAt = nil
        k.events.append((1, { $0.isConnected = true }))
        XCTAssertEqual(k.transfer.take(), .taken(attempts: 0))
        XCTAssertEqual(k.forgets, 0)
    }

    func testTakeStillTriesAnUnseenKeyboardWhenNotPaired() {
        let k = FakeKeyboard(paired: false, connected: false)
        k.announcesAt = nil
        XCTAssertEqual(k.transfer.take(), .taken(attempts: 1))
    }

    func testTakeDoesNotCountAConnectionThatDrops() {
        let k = FakeKeyboard(paired: false, connected: false)
        var pairs = 0
        k.onPair = { k in
            pairs += 1
            if pairs == 1 { k.events.append((k.now + 2, { $0.isConnected = false })) }
        }
        XCTAssertEqual(k.transfer.take(), .taken(attempts: 2))
    }

    func testTakeGivesUp() {
        let k = FakeKeyboard(paired: false, connected: false)
        k.announcesAt = nil
        k.pairResults = Array(repeating: "busy", count: 50)
        XCTAssertEqual(k.transfer.take(), .failed(lastError: "busy", seen: false))
        XCTAssertLessThan(k.now, 100)
    }

    func testFindWakeupReportsDirectCall() {
        let k = FakeKeyboard(paired: true, connected: true)
        k.announcesAt = nil
        XCTAssertEqual(k.transfer.findWakeup { _ in }, .callingIt)
        XCTAssertTrue(k.isConnected)
    }

    func testFindWakeupReportsPowerCycle() {
        let k = FakeKeyboard(paired: true, connected: true)
        k.announcesAt = nil
        k.pairResults = Array(repeating: "no answer", count: 100)
        var steps: [Wakeup] = []
        let result = k.transfer.findWakeup { step in
            steps.append(step)
            if step == .powerCycling {
                k.announcesAt = k.now + 5
                k.pairResults = []
            }
        }
        XCTAssertEqual(result, .powerCycling)
        XCTAssertEqual(steps, Wakeup.allCases)
    }

    func testBackgroundTakeWaitsForAKeyboardTurnedOnMuchLater() {
        let k = FakeKeyboard(paired: false, connected: false)
        k.announcesAt = 400
        k.answers = 400...1000
        guard case .taken = k.transfer.takeInBackground(timeout: 600) else { return XCTFail("not taken") }
    }

    func testBackgroundTakeKeepsAPairingThatMayStillWork() {
        let k = FakeKeyboard(paired: true, connected: false)
        k.announcesAt = nil
        guard case .failed = k.transfer.takeInBackground(timeout: 120) else { return XCTFail("unexpected") }
        XCTAssertEqual(k.forgets, 0)
    }

    func testBackgroundTakeReplacesAPairingTheKeyboardForgot() {
        let k = FakeKeyboard(paired: true, connected: false)
        k.announcesAt = 50
        guard case .taken = k.transfer.takeInBackground(timeout: 120) else { return XCTFail("not taken") }
        XCTAssertEqual(k.forgets, 1)
    }

    func testQuickReleaseFitsInTheTimeMacOSAllowsBeforeSleep() {
        let k = FakeKeyboard(paired: true, connected: true)
        k.forgetDelay = 8.3
        XCTAssertEqual(k.transfer.release(watch: 0), .released(bounces: 0, wasConnected: true))
        XCTAssertLessThan(k.now, 10)
    }

    func testPolicy() {
        let on = Policy(releaseOnSleep: true, takeOnWake: true, keepTrying: true)
        let off = Policy(releaseOnSleep: false, takeOnWake: false, keepTrying: false)
        XCTAssertTrue(on.shouldRelease(paired: true))
        XCTAssertFalse(on.shouldRelease(paired: false))
        XCTAssertFalse(off.shouldRelease(paired: true))
        XCTAssertEqual(on.wakeDuration(displayAwake: true, locked: true), 600)
        XCTAssertEqual(on.wakeDuration(displayAwake: true, locked: false), 120)
        XCTAssertNil(on.wakeDuration(displayAwake: false, locked: true))
        XCTAssertNil(off.wakeDuration(displayAwake: true, locked: true))
    }

    func testQuietChecks() {
        let on = Policy(releaseOnSleep: true, takeOnWake: true, keepTrying: true)
        let off = Policy(releaseOnSleep: true, takeOnWake: true, keepTrying: false)
        XCTAssertTrue(on.shouldCheck(paired: false, displayAwake: true, releasedByHand: false, sinceWake: 60))
        XCTAssertFalse(on.shouldCheck(paired: true, displayAwake: true, releasedByHand: false, sinceWake: 60))
        XCTAssertFalse(on.shouldCheck(paired: false, displayAwake: false, releasedByHand: false, sinceWake: 60))
        XCTAssertFalse(on.shouldCheck(paired: false, displayAwake: true, releasedByHand: true, sinceWake: 60))
        XCTAssertTrue(on.shouldCheck(paired: false, displayAwake: true, releasedByHand: false, sinceWake: 599))
        XCTAssertFalse(on.shouldCheck(paired: false, displayAwake: true, releasedByHand: false, sinceWake: 600))
        XCTAssertFalse(off.shouldCheck(paired: false, displayAwake: true, releasedByHand: false, sinceWake: 60))
    }

    func testSingleCheckIsShort() {
        let k = FakeKeyboard(paired: false, connected: false)
        k.announcesAt = nil
        k.answers = 100...101
        guard case .failed = k.transfer.take(timeout: 6, callOnly: 6) else { return XCTFail("unexpected") }
        XCTAssertLessThan(k.now, 7)
    }

    /// The app repeats short searches, so together they must catch a device
    /// turned on at any moment.
    func testRepeatedSearchesCatchADeviceTurnedOnAtAnyMoment() {
        for turnedOnAt in stride(from: 0.5, through: 60, by: 0.5) {
            let k = FakeKeyboard(paired: turnedOnAt.truncatingRemainder(dividingBy: 1) == 0, connected: false)
            k.announcesAt = turnedOnAt
            k.answers = turnedOnAt...1000
            var taken = false
            while !taken, k.now < 120 {
                if case .taken = k.transfer.takeInBackground(timeout: 10) { taken = true }
            }
            XCTAssertTrue(taken, "missed a device turned on at \(turnedOnAt)s")
        }
    }
}
