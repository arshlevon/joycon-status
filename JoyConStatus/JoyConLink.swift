// One connected Switch 2 controller: GATT discovery, the command handshake, the keep-alive and
// the input reports. A port of the Switch 2 driver in -=S=- (Blender for iPad), split out so that
// several controllers (both Joy-Cons) can be connected at once. Unlike -=S=- it subscribes to
// Nintendo's default input report (0x07/0x08), which has the Joy-Con's own battery level next to
// its buttons and stick, instead of report 0x05: a Joy-Con streams one report characteristic at a
// time, and enabling the second one stops the first (seen on 2026-12-04). The voltage, which only
// 0x05 has, is asked for every 30 s with command 0x0B/0x03. The stick calibration is read at
// connect, as in -=S=-.
//
// Everything runs on the main queue (the central manager is created with queue nil).

import CoreBluetooth
import Foundation

@MainActor
final class JoyConLink: NSObject {
    let peripheral: CBPeripheral
    let model: Switch2.Model

    /// Called when something worth showing changed (streaming started, a new power reading).
    var onUpdate: (() -> Void)?
    /// Called once when the link has to be dropped.
    var onFailure: ((String) -> Void)?

    private(set) var isConnected = false
    private(set) var isStreaming = false
    private(set) var lastReportTime: TimeInterval = 0
    private(set) var power = PowerFilter()
    private(set) var input = JoyConInput()
    private let side: JoyConSide?
    private var calibration = StickCalibration()

    private var handshakeStarted = false
    private var failed = false
    private var commandWrite: CBCharacteristic?
    private var commandResponse: CBCharacteristic?
    private var inputReport: CBCharacteristic?
    private var statusReport: CBCharacteristic?

    private struct Command {
        let id: Int
        let command: UInt8
        let frame: Data
        let reply: ((Data?) -> Void)?
    }

    private var commands: [Command] = []
    private var nextCommandID = 0
    private var awaitingReply = false
    private var lastWriteTime: TimeInterval = 0
    private var keepAlive: DispatchSourceTimer?
    private var lastVoltageQuery: TimeInterval = 0

    // Report switch test (Diagnostics.switchTest).
    /// The monitor doesn't drop the link for silence while this is true.
    private(set) var isSwitchTesting = false
    private var switchTestStart: TimeInterval = 0
    private var switchStep = 0
    private var switchedAt: TimeInterval = 0
    private var awaitingFirst: CBCharacteristic?
    private var switchRetried = false
    /// Diagnostics: reports of each kind since the last count was logged.
    private var count05 = 0
    private var countStatus = 0
    private var lastCountLog: TimeInterval = 0

    init(peripheral: CBPeripheral, model: Switch2.Model) {
        self.peripheral = peripheral
        self.model = model
        side = JoyConSide(model: model)
        super.init()
    }

    private static func now() -> TimeInterval { CFAbsoluteTimeGetCurrent() }

    // MARK: Lifetime

    func didConnect() {
        isConnected = true
        peripheral.delegate = self
        peripheral.discoverServices(nil)
    }

    /// Stops everything; the owner cancels the Bluetooth connection.
    func close() {
        failed = true
        keepAlive?.cancel()
        keepAlive = nil
        if peripheral.delegate === self {
            peripheral.delegate = nil
        }
        commands.removeAll()
        awaitingReply = false
        isStreaming = false
        isConnected = false
    }

    private func fail(_ reason: String) {
        guard !failed else { return }
        failed = true
        NSLog("Joy-Con Status: %@: %@", model.name, reason)
        onFailure?(reason)
    }

    // MARK: Commands (one in flight at a time, replies matched on the command id)

    private func send(_ command: UInt8, sub: UInt8, payload: [UInt8], reply: ((Data?) -> Void)?) {
        nextCommandID += 1
        commands.append(Command(id: nextCommandID, command: command,
                                frame: Switch2.frame(command, sub: sub, payload: payload),
                                reply: reply))
        pump()
    }

    private func pump() {
        guard !failed, !awaitingReply, let first = commands.first, let commandWrite else { return }
        awaitingReply = true
        peripheral.writeValue(first.frame, for: commandWrite, type: .withoutResponse)
        lastWriteTime = Self.now()

        // No reply in 2 s: the command failed.
        let id = first.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.awaitingReply, self.commands.first?.id == id else { return }
                self.finishCommand(nil)
            }
        }
    }

    private func finishCommand(_ payload: Data?) {
        guard !commands.isEmpty else { return }
        let reply = commands.removeFirst().reply
        awaitingReply = false
        reply?(payload)
        pump()
    }

    private func handleReply(_ data: Data) {
        guard awaitingReply, let first = commands.first else { return }
        let p = [UInt8](data)
        // Byte 0 echoes the command; byte 1 is 0x01 (success) or 0x02 (status reply).
        let ok = p.count >= 8 && p[0] == first.command && (p[1] == 0x01 || p[1] == 0x02)
        finishCommand(ok ? data.subdata(in: data.startIndex + 8 ..< data.endIndex) : nil)
    }

    private func sendPlayerLEDs(_ reply: ((Data?) -> Void)?) {
        send(Switch2.cmdLEDs, sub: Switch2.subLEDsSetPlayer, payload: [0x01, 0x00, 0x00, 0x00],
             reply: reply)
    }

    /// Stick calibration, player LEDs, the feature mask, then input reports (-=S=-'s order).
    private func runHandshake() {
        readCalibration { [weak self] in
            self?.sendPlayerLEDs { [weak self] _ in
                self?.enableFeaturesThenInput()
            }
        }
    }

    /// The user calibration if set, else the factory one, else the defaults (as in -=S=-).
    private func readCalibration(then: @escaping () -> Void) {
        readCalibrationBlock(at: Switch2.userStickCalibration) { [weak self] user in
            guard let self else { return }
            if let user {
                self.calibration = user
                NSLog("Joy-Con Status: %@ stick calibration (user)", self.model.name)
                then()
                return
            }
            self.readCalibrationBlock(at: Switch2.factoryStickCalibration) { [weak self] factory in
                guard let self else { return }
                if let factory { self.calibration = factory }
                NSLog("Joy-Con Status: %@ stick calibration (%@)", self.model.name,
                      factory != nil ? "factory" : "defaults")
                then()
            }
        }
    }

    private func readCalibrationBlock(at address: UInt32,
                                      reply: @escaping (StickCalibration?) -> Void)
    {
        let length = Switch2.stickCalibrationLength
        send(Switch2.cmdMemory, sub: Switch2.subMemoryRead,
             payload: Switch2.memoryReadPayload(address, length: length)) { data in
            let block = data.flatMap { Switch2.memoryReadData([UInt8]($0), length: length) }
            reply(block.flatMap { StickCalibration(block: $0) })
        }
    }

    private func enableFeaturesThenInput() {
        let flags: [UInt8] = [Switch2.featureFlags, 0x00, 0x00, 0x00]
        send(Switch2.cmdFeature, sub: Switch2.subFeatureInit, payload: flags) { [weak self] reply in
            guard let self else { return }
            guard reply != nil else { self.fail("feature setup failed"); return }
            self.send(Switch2.cmdFeature, sub: Switch2.subFeatureEnable, payload: flags) { [weak self] reply in
                guard let self else { return }
                guard reply != nil else { self.fail("feature enable failed"); return }
                if let report = self.statusReport ?? self.inputReport {
                    self.peripheral.setNotifyValue(true, for: report)
                }
            }
        }
    }

    /// CoreBluetooth hosts lose the link ~15 s after the host's last write, so once a second
    /// with nothing else written, rewrite the player LEDs.
    private func startKeepAlive() {
        guard keepAlive == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250),
                       leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.keepAliveTick()
            }
        }
        timer.resume()
        keepAlive = timer
    }

    /// Command 0x0B/0x03: the battery voltage in mV (u16 little-endian) after the reply header.
    private func queryVoltage() {
        lastVoltageQuery = Self.now()
        send(0x0B, sub: 0x03, payload: []) { [weak self] reply in
            guard let self, let reply, reply.count >= 2 else { return }
            let mv = Int(reply[reply.startIndex]) | (Int(reply[reply.startIndex + 1]) << 8)
            self.power.add(millivolts: mv, at: Self.now())
            self.onUpdate?()
        }
    }

    private func switchTestTick() {
        guard Diagnostics.switchTest, isStreaming, !failed,
              let inputReport, let statusReport else { return }
        let now = Self.now()
        if switchTestStart == 0 {
            switchTestStart = now
            isSwitchTesting = true
            NSLog("Joy-Con Status diag: %@ switch test starts; switches at 8, 16, 24, 32 s", model.name)
            return
        }
        if switchStep < 4, now >= switchTestStart + Double(switchStep + 1) * 8 {
            switchStep += 1
            let toInput = switchStep % 2 == 1
            let off = toInput ? statusReport : inputReport
            let on = toInput ? inputReport : statusReport
            NSLog("Joy-Con Status diag: %@ switch %ld: %@ off, %@ on", model.name, switchStep,
                  toInput ? "status" : "0x05", toInput ? "0x05" : "status")
            peripheral.setNotifyValue(false, for: off)
            peripheral.setNotifyValue(true, for: on)
            switchedAt = now
            awaitingFirst = on
            switchRetried = false
        }
        if let awaiting = awaitingFirst, !switchRetried, now - switchedAt > 3 {
            switchRetried = true
            NSLog("Joy-Con Status diag: %@ switch %ld: no report after 3 s, enabling again",
                  model.name, switchStep)
            peripheral.setNotifyValue(true, for: awaiting)
        }
        if let awaiting = awaitingFirst, switchRetried, now - switchedAt > 8 {
            NSLog("Joy-Con Status diag: %@ switch %ld: still no report after 8 s", model.name, switchStep)
            awaitingFirst = nil
            _ = awaiting
        }
    }

    /// The first report on the characteristic a switch turned on.
    private func switchTestReport(on characteristic: CBCharacteristic) {
        guard Diagnostics.switchTest, awaitingFirst == characteristic else { return }
        awaitingFirst = nil
        NSLog("Joy-Con Status diag: %@ switch %ld: first %@ report after %.0f ms%@", model.name,
              switchStep, characteristic == inputReport ? "0x05" : "status",
              (Self.now() - switchedAt) * 1000, switchRetried ? " (after a retry)" : "")
        if switchStep == 4 {
            isSwitchTesting = false
            NSLog("Joy-Con Status diag: %@ switch test done", model.name)
        }
    }

    private func keepAliveTick() {
        switchTestTick()
        if isStreaming, !failed, Self.now() - lastVoltageQuery >= 30 {
            queryVoltage()
        }
        if Diagnostics.enabled, Self.now() - lastCountLog >= 5 {
            lastCountLog = Self.now()
            NSLog("Joy-Con Status diag: %@ last 5 s: %ld reports 0x05, %ld status reports (power info 0x%02x), voltage %ld mV",
                  model.name, count05, countStatus, power.powerInfo?.raw ?? 0xFF,
                  Int(power.smoothedMillivolts ?? 0))
            count05 = 0
            countStatus = 0
        }
        if isConnected, !failed, !awaitingReply, commands.isEmpty,
           Self.now() - lastWriteTime >= 1.0
        {
            sendPlayerLEDs(nil)
        }
    }

    // MARK: Input

    /// Nintendo's default report: byte 0 counter, byte 1 Power Info.
    /// Either report keeps the link alive: the Joy-Con may stream only one of them.
    private func handleStatusReport(_ data: Data) {
        guard data.count >= 2 else { return }
        lastReportTime = Self.now()
        countStatus += 1
        if let statusReport { switchTestReport(on: statusReport) }
        let raw = data[data.startIndex + 1]
        if power.powerInfo == nil {
            NSLog("Joy-Con Status: %@ power info 0x%02x", model.name, raw)
        }
        power.add(powerInfo: raw)
        if let side, let new = JoyConInput(defaultReport: [UInt8](data), side: side,
                                           calibration: calibration)
        {
            input = new
        }
        onUpdate?()
    }

    private func handleInputReport(_ data: Data) {
        let now = Self.now()
        if Diagnostics.enabled, power.latestReading == nil {
            NSLog("Joy-Con Status diag: %@ first report 0x05 (%ld bytes)", model.name, data.count)
        }
        lastReportTime = now
        count05 += 1
        if let inputReport { switchTestReport(on: inputReport) }
        power.add(report: data, at: now)
        // The buttons come from here only when the default report isn't streaming.
        if statusReport?.isNotifying != true, let side,
           let new = JoyConInput(report05: [UInt8](data), side: side, calibration: calibration)
        {
            input = new
        }
        onUpdate?()
    }
}

extension JoyConLink: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            fail("service discovery: \(error.localizedDescription)")
            return
        }
        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?)
    {
        if let error {
            fail("characteristic discovery: \(error.localizedDescription)")
            return
        }
        for characteristic in service.characteristics ?? [] {
            switch characteristic.uuid {
            case Switch2.inputReportUUID: inputReport = characteristic
            case let uuid where uuid == model.statusReportUUID: statusReport = characteristic
            case Switch2.commandWriteUUID: commandWrite = characteristic
            case Switch2.commandResponseUUID: commandResponse = characteristic
            default: break
            }
        }
        // Services report in any order: start once all three are known. Replies come back on the
        // command-response characteristic, so subscribing to it comes before any command.
        if let commandResponse, inputReport != nil || statusReport != nil, commandWrite != nil,
           !handshakeStarted
        {
            handshakeStarted = true
            peripheral.setNotifyValue(true, for: commandResponse)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?)
    {
        if switchStep > 0, characteristic == inputReport || characteristic == statusReport {
            NSLog("Joy-Con Status diag: %@ switch %ld: %@ notifying %@%@", model.name, switchStep,
                  characteristic == inputReport ? "0x05" : "status",
                  characteristic.isNotifying ? "on" : "off",
                  error.map { " error \($0.localizedDescription)" } ?? "")
            return
        }
        if characteristic == statusReport, let error, let inputReport {
            // Without the default report, fall back to 0x05 (voltage and charge code, no level).
            NSLog("Joy-Con Status: %@ status report: %@", model.name, error.localizedDescription)
            statusReport = nil
            peripheral.setNotifyValue(true, for: inputReport)
            return
        }
        guard characteristic == commandResponse || characteristic == inputReport
            || characteristic == statusReport
        else { return }
        if let error {
            fail("subscribe: \(error.localizedDescription)")
            return
        }
        if characteristic == commandResponse {
            runHandshake()
        } else {
            isStreaming = true
            lastReportTime = Self.now()
            startKeepAlive()
            NSLog("Joy-Con Status: %@ ready", model.name)
            onUpdate?()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?)
    {
        guard error == nil, let value = characteristic.value else { return }
        if characteristic == inputReport {
            handleInputReport(value)
        } else if characteristic == statusReport {
            handleStatusReport(value)
        } else if characteristic == commandResponse {
            handleReply(value)
        }
    }
}

extension JoyConLink: JoyConReadings {}
