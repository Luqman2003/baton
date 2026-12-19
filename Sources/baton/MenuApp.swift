import AppKit
import BatonCore
import IOBluetooth
import IOKit.pwr_mgt
import ServiceManagement

// IOKit's message macros aren't visible to Swift.
private let messageCanSleep: UInt32 = 0xE000_0270
private let messageWillSleep: UInt32 = 0xE000_0280
private let messagesAwakeAgain: Set<UInt32> = [0xE000_0290, 0xE000_0300, 0xE000_0320]

/// The menu bar app. Bluetooth work runs in child copies of this program, so a
/// slow call can't freeze the menu and cancelling is just stopping the child.
/// Devices are taken one at a time, since macOS handles overlapping pairings badly.
final class MenuApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let defaults = UserDefaults.standard
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Baton.log")

    /// Where this version really is: Homebrew starts it through a link that moves
    /// to the new version on an upgrade.
    private let installedPath = Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? ""

    private var job: Process?
    private var clickedJob = ""
    private var lastFailure = ""
    private var queue: [String] = []
    private var tryHardUntil = Date.distantPast
    private var nextCheck = 0
    private var releasedByHand: Set<String> = []
    private var goingToSleep = false

    private var timer: Timer?
    private var powerPort: io_connect_t = 0
    private var powerNotifier: io_object_t = 0
    private var powerSource: IONotificationPortRef?

    /// Address to last known name.
    private var devices: [String: String] {
        get { defaults.dictionary(forKey: "devices") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "devices") }
    }
    private var addresses: [String] { devices.keys.sorted() }
    private var policy: Policy {
        Policy(
            releaseOnSleep: defaults.bool(forKey: "releaseOnSleep"),
            takeOnWake: defaults.bool(forKey: "takeOnWake"),
            keepTrying: defaults.bool(forKey: "keepTrying"))
    }
    private var displayAwake: Bool { CGDisplayIsAsleep(CGMainDisplayID()) == 0 }
    private var tryingHard: Bool { Date() < tryHardUntil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: ["releaseOnSleep": true, "takeOnWake": true, "keepTrying": true])
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()
        watchPower()
        log("started with \(devices.count) device(s)")
        wake("launch")
        // Released devices have been seen to answer for at least 30 seconds.
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.check() }
    }

    // MARK: Taking devices

    private func isMissing(_ address: String) -> Bool {
        !releasedByHand.contains(address) && !BluetoothPeripheral(address: address).isConnected
    }

    /// Runs every 20 seconds: try hard for everything, or quietly for one device.
    private func check() {
        quitIfReplaced()
        guard job == nil, queue.isEmpty, !goingToSleep, displayAwake else { return }
        if tryingHard {
            queue = addresses.filter(isMissing)
        } else {
            let free = addresses.filter {
                policy.shouldCheck(
                    paired: BluetoothPeripheral(address: $0).isPaired, displayAwake: true,
                    releasedByHand: releasedByHand.contains($0))
            }
            guard !free.isEmpty else { return }
            nextCheck += 1
            queue = [free[nextCheck % free.count]]
        }
        takeNext()
    }

    /// Homebrew deletes the running version when it upgrades, which would break
    /// starting child copies. Exit with an error so launchd starts the new one.
    private func quitIfReplaced() {
        guard !FileManager.default.fileExists(atPath: installedPath) else { return }
        log("this version was removed, exiting so the new one can start")
        stop()
        exit(EXIT_FAILURE)
    }

    private func takeNext() {
        guard !goingToSleep, job == nil else { return }
        guard !queue.isEmpty else {
            updateIcon()
            // While trying hard, go straight round again until nothing is missing.
            if tryingHard, addresses.contains(where: isMissing) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.check() }
            }
            return
        }
        let address = queue.removeFirst()
        job = start("take", address, [tryingHard ? "--search" : "--once"]) { [weak self] finished, worked in
            guard let self, self.job === finished else { return }
            self.job = nil
            // Devices are usually released together, so look harder for the rest.
            if worked, !self.tryingHard { self.tryHardUntil = Date(timeIntervalSinceNow: 60) }
            self.takeNext()
        }
        if job == nil { queue = [] }
        updateIcon()
    }

    private func stop() {
        queue = []
        tryHardUntil = .distantPast
        clickedJob = ""
        job?.terminate()
        job = nil
        updateIcon()
    }

    /// A take or release chosen from the menu.
    private func runClicked(_ command: String, _ address: String) {
        stop()
        lastFailure = ""
        clickedJob = command
        job = start(command, address) { [weak self] finished, worked in
            guard let self, self.job === finished else { return }
            self.job = nil
            self.clickedJob = ""
            if !worked { self.lastFailure = "Couldn't \(command) \(self.name(of: address))" }
            self.updateIcon()
        }
        if job == nil { clickedJob = "" }
        updateIcon()
    }

    private func start(
        _ command: String, _ address: String, _ options: [String] = [],
        done: @escaping (Process, Bool) -> Void
    ) -> Process? {
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = [command, address] + options
        if let handle = logHandle() {
            process.standardOutput = handle
            process.standardError = handle
        }
        process.terminationHandler = { finished in
            DispatchQueue.main.async { done(finished, finished.terminationStatus == 0) }
        }
        do {
            try process.run()
            return process
        } catch {
            log("couldn't start \(command): \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: Sleep and wake

    private func watchPower() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        powerPort = IORegisterForSystemPower(
            context, &powerSource,
            { context, _, message, argument in
                guard let context else { return }
                Unmanaged<MenuApp>.fromOpaque(context).takeUnretainedValue()
                    .power(message, Int(bitPattern: argument))
            }, &powerNotifier)
        if let powerSource {
            CFRunLoopAddSource(
                CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(powerSource).takeUnretainedValue(),
                .commonModes)
        } else {
            log("couldn't watch for sleep, so nothing will be released on sleep")
        }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
            [weak self] _ in self?.wake("wake")
        }
        center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) {
            [weak self] _ in self?.wake("display on")
        }
    }

    private func power(_ message: UInt32, _ argument: Int) {
        if messagesAwakeAgain.contains(message) { goingToSleep = false }
        if message == messageCanSleep { IOAllowPowerChange(powerPort, argument) }
        guard message == messageWillSleep else { return }

        // macOS waits up to 30 seconds for an answer. Always give one.
        var answered = false
        let allowSleep = { [powerPort] in
            guard !answered else { return }
            answered = true
            IOAllowPowerChange(powerPort, argument)
        }
        goingToSleep = true
        stop()
        let held = addresses.filter { policy.shouldRelease(paired: BluetoothPeripheral(address: $0).isPaired) }
        log("going to sleep, releasing \(held.count) device(s)")
        let group = DispatchGroup()
        for address in held {
            group.enter()
            if start("release", address, ["--no-watch"], done: { _, _ in group.leave() }) == nil { group.leave() }
        }
        group.notify(queue: .main, execute: allowSleep)
        DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: allowSleep)
    }

    private func wake(_ reason: String) {
        goingToSleep = false
        releasedByHand = []
        // Give the display and lock screen a moment to settle.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            let locked = session?["CGSSessionScreenIsLocked"] as? Bool ?? false
            guard !devices.isEmpty, let seconds = policy.wakeDuration(displayAwake: displayAwake, locked: locked)
            else { return }
            tryHardUntil = max(tryHardUntil, Date(timeIntervalSinceNow: seconds))
            log("\(reason): locked=\(locked), looking for up to \(Int(seconds))s")
            check()
        }
    }

    // MARK: Log

    private func logHandle() -> FileHandle? {
        let path = logURL.path
        let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int ?? 0
        if size > 1_000_000 { try? FileManager.default.removeItem(atPath: path) }
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        let handle = try? FileHandle(forWritingTo: logURL)
        _ = try? handle?.seekToEnd()
        return handle
    }

    private func log(_ message: String) {
        let time = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: .withInternetDateTime)
        logHandle()?.write(Data("\(time) \(message)\n".utf8))
    }

    // MARK: Menu

    private var isBusy: Bool { !clickedJob.isEmpty || (tryingHard && job != nil) }

    private func updateIcon() {
        statusItem.button?.image = NSImage(
            systemSymbolName: isBusy ? "keyboard.badge.ellipsis" : "keyboard", accessibilityDescription: "Baton")
    }

    private func name(of address: String) -> String {
        if let name = IOBluetoothDevice(addressString: address)?.name, !name.isEmpty,
            BluetoothPeripheral.normalize(name) != address
        {
            if devices[address] != name { devices[address] = name }
            return name
        }
        return devices[address].flatMap { $0.isEmpty ? nil : $0 } ?? address
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if isBusy {
            menu.addItem(withTitle: clickedJob == "release" ? "Releasing..." : "Looking...", action: nil, keyEquivalent: "")
            add(menu, "Stop", #selector(stopClicked))
            menu.addItem(.separator())
        } else if !lastFailure.isEmpty {
            menu.addItem(withTitle: lastFailure, action: nil, keyEquivalent: "")
            menu.addItem(.separator())
        }

        for address in addresses {
            let here = BluetoothPeripheral(address: address).isConnected
            let item = menu.addItem(withTitle: name(of: address), action: nil, keyEquivalent: "")
            item.state = here ? .on : .off
            let submenu = NSMenu()
            submenu.addItem(withTitle: here ? "On this Mac" : "Not on this Mac", action: nil, keyEquivalent: "")
            add(submenu, here ? "Release" : "Take", here ? #selector(releaseClicked) : #selector(takeClicked), address)
            submenu.addItem(.separator())
            add(submenu, "Copy Address", #selector(copyAddress), address)
            add(submenu, "Remove from Baton", #selector(removeDevice), address)
            item.submenu = submenu
        }
        let addItem = menu.addItem(withTitle: "Add Device", action: nil, keyEquivalent: "")
        addItem.submenu = NSMenu()
        for device in BluetoothPeripheral.paired().filter(isInputDevice) {
            guard let address = device.addressString.map(BluetoothPeripheral.normalize), devices[address] == nil
            else { continue }
            add(addItem.submenu!, device.name ?? address, #selector(addDevice), address)
        }
        add(addItem.submenu!, "Enter Address...", #selector(enterAddress))

        menu.addItem(.separator())
        add(menu, "Release When This Mac Sleeps", #selector(toggle), "releaseOnSleep", on: policy.releaseOnSleep)
        add(menu, "Take When This Mac Wakes", #selector(toggle), "takeOnWake", on: policy.takeOnWake)
        add(menu, "Keep Trying While Awake", #selector(toggle), "keepTrying", on: policy.keepTrying)
        // Homebrew copies are started by brew services instead.
        if !installedPath.contains("/Cellar/") {
            add(menu, "Open at Login", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        }
        menu.addItem(.separator())
        add(menu, "Show Log", #selector(showLog))
        add(menu, "Quit Baton", #selector(quit))
    }

    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ value: String? = nil, on: Bool = false) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        item.state = on ? .on : .off
    }

    @objc private func takeClicked(_ item: NSMenuItem) {
        guard let address = item.representedObject as? String else { return }
        releasedByHand.remove(address)
        runClicked("take", address)
    }

    @objc private func releaseClicked(_ item: NSMenuItem) {
        guard let address = item.representedObject as? String else { return }
        releasedByHand.insert(address)
        runClicked("release", address)
    }

    @objc private func stopClicked() { stop() }

    @objc private func addDevice(_ item: NSMenuItem) {
        guard let address = item.representedObject as? String else { return }
        devices[address] = item.title
    }

    @objc private func removeDevice(_ item: NSMenuItem) {
        guard let address = item.representedObject as? String else { return }
        stop()
        devices[address] = nil
    }

    @objc private func copyAddress(_ item: NSMenuItem) {
        guard let address = item.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
    }

    @objc private func enterAddress() {
        let alert = NSAlert()
        alert.messageText = "Add a device that's on your other Mac"
        alert.informativeText = "On that Mac, choose the device in Baton's menu, then Copy Address."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "00-00-00-00-00-00"
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let address = BluetoothPeripheral.normalize(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        guard BluetoothPeripheral.isAddress(address) else {
            let problem = NSAlert()
            problem.messageText = "That isn't a Bluetooth address"
            problem.informativeText = "It should look like 00-00-00-00-00-00."
            problem.runModal()
            return
        }
        if devices[address] == nil { devices[address] = "" }
    }

    @objc private func toggle(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String else { return }
        defaults.set(!defaults.bool(forKey: key), forKey: key)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch { log("couldn't change Open at Login: \(error.localizedDescription)") }
    }

    @objc private func showLog() { NSWorkspace.shared.open(logURL) }

    @objc private func quit() {
        stop()
        NSApp.terminate(nil)
    }
}
