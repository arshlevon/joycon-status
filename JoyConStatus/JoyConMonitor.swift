// Finds Switch 2 Joy-Cons, keeps one link per side and publishes their state.
// On the iPad: over Bluetooth LE. Discovery and connection follow -=S=-'s driver; unlike it,
// this keeps a left and a right Joy-Con connected at the same time.
// On the Mac: over USB only (USBJoyConLink.swift), so the Mac never takes a Joy-Con's Bluetooth
// link from the iPad or a console.

import CoreBluetooth
import Foundation
import Observation

enum JoyConSide: CaseIterable, Hashable {
    case left, right

    init?(model: Switch2.Model) {
        switch model {
        case .joyConL: self = .left
        case .joyConR: self = .right
        case .pro, .gameCube: return nil
        }
    }

    var title: String {
        switch self {
        case .left: "Left Joy-Con"
        case .right: "Right Joy-Con"
        }
    }
}

struct JoyConStatus: Equatable {
    enum Link: Equatable { case notConnected, connecting, connected }

    let side: JoyConSide
    var link: Link = .notConnected
    /// The Joy-Con's own battery level, 0-9.
    var level: Int?
    /// That level as a percentage, in steps of 10 %.
    var percent: Int?
    var power: PowerSource?
    /// Raw values for the Help sheet's readings.
    var powerInfoRaw: UInt8?
    /// Smoothed battery voltage, rounded to 10 mV.
    var millivolts: Int?
}

@MainActor
@Observable
final class JoyConMonitor: NSObject {
    enum BluetoothState: Equatable { case starting, on, off, unauthorized, unsupported }

    private(set) var bluetooth: BluetoothState = .starting
    private(set) var left = JoyConStatus(side: .left)
    private(set) var right = JoyConStatus(side: .right)
    /// Buttons and sticks, apart from the status so that only the button view redraws as they
    /// change (up to every report).
    private(set) var leftInput = JoyConInput()
    private(set) var rightInput = JoyConInput()

    var isSearching: Bool {
        #if os(macOS)
        active && (left.link != .connected || right.link != .connected)
        #else
        bluetooth == .on && (left.link != .connected || right.link != .connected)
        #endif
    }

    func status(_ side: JoyConSide) -> JoyConStatus {
        side == .left ? left : right
    }

    func input(_ side: JoyConSide) -> JoyConInput {
        side == .left ? leftInput : rightInput
    }

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var links: [JoyConSide: JoyConLink] = [:]
    /// When each side's current connect attempt began, for the log.
    @ObservationIgnored private var connectStart: [JoyConSide: CFAbsoluteTime] = [:]
    @ObservationIgnored private var tick: DispatchSourceTimer?
    private var active = false
    @ObservationIgnored private var diagnosticsStarted = false
    #if os(macOS)
    @ObservationIgnored private var usb: USBJoyConWatcher?
    #endif

    // MARK: App lifecycle

    #if DEBUG
    /// Debug builds only, for checking the layout in the simulator (which has no Bluetooth):
    /// launched with `-JoyConLayoutSample`, the screen shows made-up readings.
    private let layoutSample = ProcessInfo.processInfo.arguments.contains("-JoyConLayoutSample")
    #else
    private let layoutSample = false
    #endif

    /// Starts (or resumes) looking for Joy-Cons. The first call asks for Bluetooth access.
    func start() {
        if layoutSample {
            bluetooth = .on
            left = JoyConStatus(side: .left, link: .connected, level: 5, percent: 60,
                                power: .charging, powerInfoRaw: 0x17, millivolts: 3_870)
            leftInput = JoyConInput(buttons: [.zl, .up], stickX: 0.55, stickY: 0.45)
            if ProcessInfo.processInfo.arguments.contains("-JoyConLayoutSampleOneMissing") {
                right = JoyConStatus(side: .right)
            } else {
                right = JoyConStatus(side: .right, link: .connected, level: 1, percent: 10,
                                     power: .battery, powerInfoRaw: 0x04, millivolts: 3_620)
                rightInput = JoyConInput(buttons: [.a, .r, .stick], stickX: -0.3, stickY: -0.7)
            }
            return
        }
        guard !active else { return }
        active = true
        #if os(macOS)
        if usb == nil {
            let usb = USBJoyConWatcher()
            usb.onChange = { [weak self] side, urgent in self?.publish(side, force: urgent) }
            self.usb = usb
        }
        usb?.start()
        startTick()
        #else
        if central == nil {
            central = CBCentralManager(delegate: self, queue: nil,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
        startTick()
        updateScanning()
        if Diagnostics.enabled {
            Diagnostics.logUSBDevices()
            if !diagnosticsStarted {
                diagnosticsStarted = true
                Diagnostics.startGameControllerLog()
            }
        }
        #endif
    }

    /// Lets go of the Joy-Cons while the app is in the background, so another app (-=S=-, a
    /// console) can have them.
    func stop() {
        guard active else { return }
        active = false
        tick?.cancel()
        tick = nil
        #if os(macOS)
        usb?.stop()
        #else
        for side in JoyConSide.allCases {
            drop(side, reason: "app in background")
        }
        updateScanning()
        #endif
    }

    // MARK: Scanning and connection

    private func updateScanning() {
        guard let central, central.state == .poweredOn else { return }
        // No scan while a connect is pending, as in -=S=-'s driver: the first connect after a
        // button press often hung for the full timeout while the scan ran.
        let wanted = active && JoyConSide.allCases.contains { links[$0] == nil }
            && links.values.allSatisfy(\.isConnected)
        if wanted, !central.isScanning {
            central.scanForPeripherals(withServices: nil,
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        } else if !wanted, central.isScanning {
            central.stopScan()
        }
    }

    private func side(of peripheral: CBPeripheral) -> JoyConSide? {
        links.first { $0.value.peripheral.identifier == peripheral.identifier }?.key
    }

    /// Forgets a side's link (after a disconnect or a failure) and looks for one again.
    private func drop(_ side: JoyConSide, reason: String) {
        guard let link = links.removeValue(forKey: side) else { return }
        NSLog("Joy-Con Status: dropped %@: %@", link.model.name, reason)
        link.close()
        central?.cancelPeripheralConnection(link.peripheral)
        publish(side, force: true)
        updateScanning()
    }

    private func startTick() {
        guard tick == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.tickFired()
            }
        }
        timer.resume()
        tick = timer
    }

    private func tickFired() {
        let now = CFAbsoluteTimeGetCurrent()
        #if os(macOS)
        // A USB link stays until the Joy-Con is unplugged; silence shows as "Starting".
        usb?.checkLinks(now: now)
        for side in JoyConSide.allCases {
            publish(side, force: true)
        }
        #else
        for side in JoyConSide.allCases {
            guard let link = links[side] else { continue }
            // Reports stream continuously; two silent seconds means the link is gone.
            if link.isStreaming, !link.isSwitchTesting, now - link.lastReportTime > 2 {
                drop(side, reason: "reports stopped")
                continue
            }
            publish(side, force: true)
        }
        #endif
    }

    // MARK: Publishing

    /// Recomputes a side's status. Readings arrive at 30-250 Hz: between ticks only changes the
    /// user should see at once (connected, charging) are published.
    private func publish(_ side: JoyConSide, force: Bool) {
        // Buttons and sticks go out with every report: they are only stored when they change.
        let link = source(side)
        let input = link.flatMap { $0.isStreaming ? $0.input : nil } ?? JoyConInput()
        if input != self.input(side) {
            if side == .left { leftInput = input } else { rightInput = input }
        }

        let old = status(side)
        var new = JoyConStatus(side: side)
        if let link {
            new.link = link.isStreaming ? .connected : .connecting
            if link.isStreaming {
                let power = link.power
                new.power = power.power
                if let info = power.powerInfo {
                    new.level = info.level
                    new.percent = info.percent
                    new.powerInfoRaw = info.raw
                }
                if let mv = power.smoothedMillivolts {
                    new.millivolts = Int((mv / 10).rounded()) * 10
                }
            }
        }
        let urgent = new.link != old.link || new.power != old.power
            || (old.percent == nil) != (new.percent == nil)
        guard new != old, force || urgent else { return }
        if side == .left { left = new } else { right = new }
    }

    private func source(_ side: JoyConSide) -> (any JoyConReadings)? {
        #if os(macOS)
        usb?.links[side]
        #else
        links[side]
        #endif
    }
}

extension JoyConMonitor: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            bluetooth = .on
        case .poweredOff, .resetting:
            bluetooth = .off
        case .unauthorized:
            bluetooth = .unauthorized
        case .unsupported:
            bluetooth = .unsupported
        case .unknown:
            bluetooth = .starting
        @unknown default:
            bluetooth = .starting
        }
        if central.state != .poweredOn {
            for side in JoyConSide.allCases {
                drop(side, reason: "Bluetooth unavailable")
            }
        }
        updateScanning()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber)
    {
        if Diagnostics.enabled, let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            Diagnostics.advert(peripheral, manufacturer: data, rssi: RSSI,
                               accepted: Switch2.model(fromManufacturerData: data) != nil)
        }
        guard active,
              let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              let model = Switch2.model(fromManufacturerData: manufacturer),
              let side = JoyConSide(model: model),
              links[side] == nil,
              self.side(of: peripheral) == nil
        else { return }

        NSLog("Joy-Con Status: found %@ (RSSI %@), connecting", model.name, RSSI)
        let link = JoyConLink(peripheral: peripheral, model: model)
        connectStart[side] = CFAbsoluteTimeGetCurrent()
        link.onUpdate = { [weak self] in self?.publish(side, force: false) }
        link.onFailure = { [weak self, weak link] reason in
            guard let self, let link, self.links[side] === link else { return }
            self.drop(side, reason: reason)
        }
        links[side] = link
        central.connect(peripheral, options: nil)
        publish(side, force: true)
        updateScanning()

        // A connect attempt can hang. A good one takes well under a second, so give up after
        // 3 s and scan again: the Joy-Con is usually still advertising and connects on the next
        // try, where a 10 s wait outlasted its advertising and needed another button press.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak link] in
            MainActor.assumeIsolated {
                guard let self, let link, self.links[side] === link, !link.isConnected else { return }
                self.drop(side, reason: "connect timed out")
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let side = side(of: peripheral), let link = links[side] else { return }
        let elapsed = connectStart[side].map { (CFAbsoluteTimeGetCurrent() - $0) * 1000 } ?? -1
        NSLog("Joy-Con Status: connected %@ after %.0f ms", link.model.name, elapsed)
        link.didConnect()
        updateScanning()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?)
    {
        guard let side = side(of: peripheral) else { return }
        drop(side, reason: "connect failed: \(error?.localizedDescription ?? "no error")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?)
    {
        guard let side = side(of: peripheral) else { return }
        drop(side, reason: "disconnected: \(error?.localizedDescription ?? "no error")")
    }
}
