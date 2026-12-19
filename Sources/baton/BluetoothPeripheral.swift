import Foundation
import BatonCore
import IOBluetooth

final class SystemClock: Clock {
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    // Spin the run loop rather than sleep: IOBluetooth delivers its callbacks on it.
    func wait(_ seconds: TimeInterval) {
        let end = now + seconds
        while now < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: min(0.05, end - now))) }
    }
}

final class BluetoothPeripheral: NSObject, Peripheral, IOBluetoothDevicePairDelegate,
    IOBluetoothDeviceInquiryDelegate
{
    private let address: String
    private let clock = SystemClock()
    private var activePair: IOBluetoothDevicePair?
    private var outcome: IOReturn?
    private var needsCode = false
    private var sighted: IOBluetoothDevice?
    private var scanning = false

    init(address: String) { self.address = address }

    private var device: IOBluetoothDevice? { IOBluetoothDevice(addressString: address) }

    static func paired() -> [IOBluetoothDevice] {
        (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
    }

    static func normalize(_ address: String) -> String {
        address.lowercased().replacingOccurrences(of: ":", with: "-")
    }

    static func isAddress(_ text: String) -> Bool {
        text.range(of: "^([0-9a-f]{2}-){5}[0-9a-f]{2}$", options: .regularExpression) != nil
    }

    // Check the system's paired list as well as the device's own flag.
    var isPaired: Bool {
        (device?.isPaired() ?? false)
            || Self.paired().contains { Self.normalize($0.addressString ?? "") == address }
    }

    var isConnected: Bool { device?.isConnected() ?? false }

    func forget() {
        // Apple has no public call for "Forget This Device"; this private one
        // is what blueutil and similar tools use.
        let remove = NSSelectorFromString("remove")
        guard let device, device.responds(to: remove) else { return }
        _ = device.perform(remove)
    }

    func find(timeout: TimeInterval) -> Sighting {
        sighted = nil
        guard let inquiry = IOBluetoothDeviceInquiry(delegate: self) else { return .notSeen }
        inquiry.updateNewDeviceNames = false
        defer {
            inquiry.delegate = nil
            inquiry.stop()
        }
        scanning = false
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if isConnected { return .connected }
            if sighted != nil { return .announcing }
            if !scanning { scanning = inquiry.start() == kIOReturnSuccess }
            clock.wait(0.25)
        }
        return .notSeen
    }

    func deviceInquiryDeviceFound(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!) {
        if Self.normalize(device.addressString ?? "") == address { sighted = device }
    }

    func deviceInquiryComplete(_ sender: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) {
        scanning = false
    }

    func connect() { _ = device?.openConnection() }

    func pair(timeout: TimeInterval) -> String? {
        guard let device = sighted ?? device, let pair = IOBluetoothDevicePair(device: device) else {
            return "couldn't start pairing"
        }
        pair.delegate = self
        activePair = pair
        outcome = nil
        needsCode = false
        defer {
            pair.delegate = nil
            activePair = nil
        }
        let started = pair.start()
        guard started == kIOReturnSuccess else { return Self.describe(started) }

        let deadline = clock.now + timeout
        while outcome == nil, !needsCode, clock.now < deadline { clock.wait(0.1) }
        if let outcome { return outcome == kIOReturnSuccess ? nil : Self.describe(outcome) }
        pair.stop()
        return needsCode ? "the device wants a typed code" : "no answer within \(Int(timeout))s"
    }

    private static func describe(_ code: IOReturn) -> String {
        String(format: "Bluetooth error 0x%08x", UInt32(bitPattern: code))
    }

    func devicePairingFinished(_ sender: Any!, error: IOReturn) {
        if (sender as? IOBluetoothDevicePair) === activePair { outcome = error }
    }

    // Only confirm a pairing this process started.
    func devicePairingUserConfirmationRequest(_ sender: Any!, numericValue: BluetoothNumericValue) {
        guard let pair = sender as? IOBluetoothDevicePair else { return }
        pair.replyUserConfirmation(pair === activePair)
    }

    func devicePairingPINCodeRequest(_ sender: Any!) { needsCode = true }
}
