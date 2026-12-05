// One connected Switch 2 controller: GATT discovery, the command handshake, the keep-alive and
// the input reports. A port of SHARiT's GHOSTSwitch2Driver, split out so that several
// controllers (both Joy-Cons) can be connected at once. SHARiT's stick calibration reads are left
// out: this app only reads the battery fields.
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

    private var handshakeStarted = false
    private var failed = false
    private var commandWrite: CBCharacteristic?
    private var commandResponse: CBCharacteristic?
    private var inputReport: CBCharacteristic?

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

    init(peripheral: CBPeripheral, model: Switch2.Model) {
        self.peripheral = peripheral
        self.model = model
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

    /// Player LEDs, the feature mask, then input reports (SHARiT's order, without calibration).
    private func runHandshake() {
        sendPlayerLEDs { [weak self] _ in
            self?.enableFeaturesThenInput()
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
                if let inputReport = self.inputReport {
                    self.peripheral.setNotifyValue(true, for: inputReport)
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

    private func keepAliveTick() {
        if isConnected, !failed, !awaitingReply, commands.isEmpty,
           Self.now() - lastWriteTime >= 1.0
        {
            sendPlayerLEDs(nil)
        }
    }

    // MARK: Input

    private func handleInputReport(_ data: Data) {
        let now = Self.now()
        lastReportTime = now
        power.add(report: data, at: now)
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
            case Switch2.commandWriteUUID: commandWrite = characteristic
            case Switch2.commandResponseUUID: commandResponse = characteristic
            default: break
            }
        }
        // Services report in any order: start once all three are known. Replies come back on the
        // command-response characteristic, so subscribing to it comes before any command.
        if let commandResponse, inputReport != nil, commandWrite != nil, !handshakeStarted {
            handshakeStarted = true
            peripheral.setNotifyValue(true, for: commandResponse)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?)
    {
        guard characteristic == commandResponse || characteristic == inputReport else { return }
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
        } else if characteristic == commandResponse {
            handleReply(value)
        }
    }
}

extension JoyConLink: JoyConReadings {}
