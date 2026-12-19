import AppKit
import Foundation
import BatonCore
import IOBluetooth

setvbuf(stdout, nil, _IOLBF, 0)

let usage = """
    baton list                 show paired keyboards, mice and trackpads
    baton release <address>    let go of a device on this Mac
    baton take <address>       bring a device to this Mac
    baton test <address>       release it, then see what it takes to get it back
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func isInputDevice(_ device: IOBluetoothDevice) -> Bool {
    device.deviceClassMajor == UInt32(kBluetoothDeviceClassMajorPeripheral)
}

func list() {
    let devices = BluetoothPeripheral.paired().filter(isInputDevice)
    if devices.isEmpty { print("No paired keyboards, mice or trackpads found.") }
    for device in devices {
        print("\(device.addressString ?? "?")  \(device.isConnected() ? "connected    " : "not connected")  \(device.name ?? "?")")
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty, Bundle.main.bundlePath.hasSuffix(".app") {
    let app = NSApplication.shared
    let delegate = MenuApp()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    // NSApplication doesn't keep its delegate alive.
    withExtendedLifetime(delegate) { app.run() }
    exit(0)
}
if arguments == ["list"] {
    list()
    exit(0)
}
guard arguments.count >= 2, ["release", "take", "test"].contains(arguments[0]) else { fail(usage) }

let address = BluetoothPeripheral.normalize(arguments[1])
guard BluetoothPeripheral.isAddress(address) else {
    fail("\"\(arguments[1])\" isn't a Bluetooth address. Run: baton list")
}
guard IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON else {
    fail("Bluetooth is off, or this terminal app isn't allowed to use it (System Settings > Privacy & Security > Bluetooth).")
}
if let known = BluetoothPeripheral.paired().first(where: { BluetoothPeripheral.normalize($0.addressString ?? "") == address }),
    !isInputDevice(known)
{
    fail("\(known.name ?? address) isn't a keyboard, mouse or trackpad.")
}

// Short tries for the app to repeat, which say nothing unless they work.
let once = arguments.contains("--once")
let search = arguments.contains("--search")
let clock = SystemClock()
let start = clock.now
let transfer = Transfer(device: BluetoothPeripheral(address: address), clock: clock) { message in
    if once || search { return }
    print(String(format: "%6.1fs  ", clock.now - start) + message)
}

switch arguments[0] {
case "release":
    let quick = arguments.contains("--no-watch")
    let result = transfer.release(watch: quick ? 0 : 12) {
        if quick { return }
        print("\n  FREE. On the other Mac, run now:  baton take \(address)\n  Watching in case it comes back...\n")
    }
    switch result {
    case .released(let bounces, let wasConnected):
        print("Released. It came back \(bounces) time(s).")
        if !wasConnected { print("It wasn't connected, so it may still look for this Mac: turn it off and on before taking it.") }
    case .notPairedHere: print("It isn't paired with this Mac, so there's nothing to release.")
    case .stillHeld: fail("This Mac wouldn't let go of it.")
    }
case "test":
    let device = BluetoothPeripheral(address: address)
    guard device.isPaired, device.isConnected else {
        fail("Connect the device to this Mac first, then run this again.")
    }
    print("Don't touch the device until asked. This takes up to 2 minutes.\n")
    let wakeup = transfer.findWakeup { step in
        switch step {
        case .callingIt: print("\nSTEP 1: calling it directly. Don't touch it.")
        case .listening: print("\nSTEP 2: listening for it. Don't touch it.")
        case .pressingKeys: print("\nSTEP 3: PRESS ANY KEY or click it a few times. Don't turn it off.")
        case .powerCycling: print("\nSTEP 4: TURN IT OFF AND ON now.")
        }
    }
    switch wakeup {
    case .callingIt: print("\nRESULT 1: it came back when called directly.")
    case .listening: print("\nRESULT 2: it came back by announcing itself.")
    case .pressingKeys: print("\nRESULT 3: it needed a key press or click.")
    case .powerCycling: print("\nRESULT 4: it needed turning off and on.")
    case nil: fail("\nRESULT 5: nothing brought it back. Use the charging cable to reconnect it.")
    }
default:
    if once || search {
        let result = search ? transfer.takeInBackground(timeout: 10) : transfer.take(timeout: 6, callOnly: 6)
        guard case .taken = result else { exit(1) }
        print("Took \(address).")
        exit(0)
    }
    print("Release it on the other Mac now. Trying for up to 90 seconds.\nLeave it alone for the first 45; if it hasn't connected by then, turn it off and on.")
    switch transfer.take() {
    case .taken(let attempts): print("Taken after \(attempts) pairing attempt(s).")
    case .alreadyHere: print("It's already connected to this Mac.")
    case .failed(let error, let seen):
        fail(
            "Couldn't take it: \(error).\n"
                + (seen
                    ? "This Mac could see it, but pairing failed."
                    : "This Mac never saw it. Check it's on, charged and nearby, and not connected to another Mac."))
    }
}
