// Nintendo Switch 2 controller protocol over Bluetooth LE.
//
// Ported from SHARiT's GHOST_Switch2ControllerIOS.mm (intern/ghost in ~/Developer/blender-ios-5.3),
// which was written from the community's protocol notes: ndeadly/switch2_controller_research,
// trevlars/switch2-controllers-linux and Peterksharma/switch2mac. The GATT UUIDs, the "0x91"
// command framing, the advertisement check and the handshake are SHARiT's.
//
// SHARiT's driver never reads the battery. The battery fields below come from the same
// research notes (ndeadly hid_reports.md) and were checked on hardware on 2026-12-04:
//
// - Nintendo's default input report (0x07 on the left Joy-Con, 0x08 on the right) has a
//   "Power Info" byte at offset 1: bit 0 external power, bit 1 charging, bits 2-5 the battery
//   level 0-9. This is the Joy-Con's own reading, and the one the app shows. Over Bluetooth it
//   comes on its own characteristic (handle 0x000E), next to report 0x05.
// - Input report 0x05 (SHARiT's report) has the battery voltage in mV at 0x1F, a charge-state
//   code at 0x21 and an unlabelled "Battery Current?" field at 0x22. These are shown in Help only:
//   a voltage curve read 15-25 % on Joy-Cons that reported level 8 of 9 and were nearly full.
//
// Over USB (the Mac build) reports arrive through HID with the report id in front, so every
// offset is one byte later. See USBJoyConLink.swift.

import CoreBluetooth
import Foundation

enum Switch2 {
    static let nintendoCompanyID: UInt16 = 0x0553
    static let nintendoVendorID: UInt16 = 0x057E

    enum Model: UInt16 {
        case joyConR = 0x2066
        case joyConL = 0x2067
        case pro = 0x2069
        case gameCube = 0x2073

        /// Nintendo's default input report id, which carries the Power Info byte.
        var statusReportID: UInt8 {
            switch self {
            case .joyConL: 0x07
            case .joyConR: 0x08
            case .pro: 0x09
            case .gameCube: 0x0A
            }
        }

        var statusReportUUID: CBUUID? {
            switch self {
            case .joyConL: Switch2.leftStatusReportUUID
            case .joyConR: Switch2.rightStatusReportUUID
            case .pro, .gameCube: nil
            }
        }

        var name: String {
            switch self {
            case .joyConL: "Joy-Con 2 (L)"
            case .joyConR: "Joy-Con 2 (R)"
            case .pro: "Pro Controller 2"
            case .gameCube: "NSO GameCube Controller"
            }
        }
    }

    // GATT characteristics.
    /// Input report 0x05 (handle 0x000A).
    static let inputReportUUID = CBUUID(string: "AB7DE9BE-89FE-49AD-828F-118F09DF7FD2")
    /// Nintendo's default input report (handle 0x000E): 0x07 on the left Joy-Con, 0x08 on the right.
    static let leftStatusReportUUID = CBUUID(string: "CC1BBBB5-7354-4D32-A716-A81CB241A32A")
    static let rightStatusReportUUID = CBUUID(string: "D5A9E01E-2FFC-4CCA-B20C-8B67142BF442")
    static let commandWriteUUID = CBUUID(string: "649D4AC9-8EB7-4E6C-AF44-1EA54FE5F005")
    static let commandResponseUUID = CBUUID(string: "C765A961-D9D8-4D36-A20A-5315B111836A")

    // Commands (byte 0) and sub-commands (byte 3) of the 0x91 protocol.
    static let cmdLEDs: UInt8 = 0x09
    static let subLEDsSetPlayer: UInt8 = 0x07
    static let cmdFeature: UInt8 = 0x0C
    static let subFeatureInit: UInt8 = 0x02
    static let subFeatureEnable: UInt8 = 0x04

    /// SHARiT's feature mask, known to stream on every model: buttons + sticks (0x03), motion
    /// (0x04), battery current (0x20), magnetometer (0x80).
    static let featureFlags: UInt8 = 0xA7

    /// Input reports shorter than this are ignored (as in SHARiT).
    static let minimumReportLength = 0x3C

    /// The model a Nintendo advertisement announces, or nil for anything else.
    /// Manufacturer data: company id (2 bytes), then vendor id at 3, product id at 5.
    static func model(fromManufacturerData data: Data) -> Model? {
        let p = [UInt8](data)
        guard p.count >= 2 + 16 else { return nil }
        func u16(_ i: Int) -> UInt16 { UInt16(p[i]) | (UInt16(p[i + 1]) << 8) }
        guard u16(0) == nintendoCompanyID, u16(2 + 3) == nintendoVendorID else { return nil }
        return Model(rawValue: u16(2 + 5))
    }

    /// A command frame: command, 0x91 (host request), 0x01 (Bluetooth), sub-command, 0x00,
    /// payload length, 0x00, 0x00, then the payload.
    static func frame(_ command: UInt8, sub: UInt8, payload: [UInt8]) -> Data {
        Data([command, 0x91, 0x01, sub, 0x00, UInt8(payload.count), 0x00, 0x00] + payload)
    }
}

/// What a Joy-Con says about its power supply.
enum PowerSource: Equatable {
    case battery
    case charging
    /// On external power but not charging.
    case pluggedIn

    /// From report 0x05's charge-state code, used only until a Power Info byte arrives. Seen:
    /// 0x00 on battery, 0x34 while charging, 0x20 otherwise.
    init(chargeState: UInt8) {
        switch chargeState {
        case 0x00: self = .battery
        case 0x20: self = .pluggedIn
        default: self = .charging
        }
    }
}

/// The Power Info byte of Nintendo's default input report (0x07/0x08, offset 1).
struct PowerInfo: Equatable {
    let raw: UInt8

    var hasExternalPower: Bool { raw & 0x01 != 0 }
    var isCharging: Bool { raw & 0x02 != 0 }
    /// The Joy-Con's battery level, 0 (empty) to 9 (full).
    var level: Int { min(Int((raw >> 2) & 0x0F), 9) }

    var power: PowerSource {
        isCharging ? .charging : hasExternalPower ? .pluggedIn : .battery
    }

    /// The level as a percentage in steps of 10 (level 8 of 9 shows as 90 %).
    var percent: Int { Int((Double(level) / 9 * 10).rounded()) * 10 }
}

/// The battery fields of one input report.
struct PowerReading: Equatable {
    /// Battery voltage in millivolts (u16 little-endian at 0x1F).
    var millivolts: Int
    /// Charge-state byte at 0x21.
    var chargeState: UInt8
    /// The "Battery Current?" field at 0x22 (16-bit little-endian, read as signed; units and
    /// sign are not documented).
    var currentRaw: Int16

    var power: PowerSource { PowerSource(chargeState: chargeState) }

    init?(report: Data) {
        let p = [UInt8](report)
        guard p.count >= Switch2.minimumReportLength else { return nil }
        millivolts = Int(p[0x1F]) | (Int(p[0x20]) << 8)
        chargeState = p[0x21]
        currentRaw = Int16(bitPattern: UInt16(p[0x22]) | (UInt16(p[0x23]) << 8))
    }
}

/// The battery readings of a Joy-Con: its Power Info byte, and report 0x05's voltage (smoothed
/// over a few seconds, since it jitters) and charge-state code. Used for Bluetooth and USB.
struct PowerFilter {
    private(set) var powerInfo: PowerInfo?
    private(set) var latestReading: PowerReading?
    private(set) var smoothedMillivolts: Double?
    private var lastVoltageTime: TimeInterval = 0

    /// Adds the Power Info byte of a default input report (0x07/0x08).
    mutating func add(powerInfo raw: UInt8) {
        powerInfo = PowerInfo(raw: raw)
    }

    /// Adds one input report 0x05 in the Bluetooth layout (over USB, without its report id byte).
    mutating func add(report: Data, at now: TimeInterval) {
        guard let reading = PowerReading(report: report) else { return }
        latestReading = reading
        add(millivolts: reading.millivolts, at: now)
    }

    /// Adds a voltage read some other way (the Mac asks for it with command 0x0B).
    mutating func add(millivolts: Int, at now: TimeInterval) {
        guard (2_800...4_600).contains(millivolts) else { return }
        let mv = Double(millivolts)
        if let smoothed = smoothedMillivolts, lastVoltageTime > 0 {
            // Exponential smoothing with a 3 s time constant.
            let dt = max(0, min(now - lastVoltageTime, 1))
            let alpha = 1 - exp(-dt / 3)
            smoothedMillivolts = smoothed + (mv - smoothed) * alpha
        } else {
            smoothedMillivolts = mv
        }
        lastVoltageTime = now
    }

    /// The Joy-Con's own state if a Power Info byte has arrived, else report 0x05's.
    var power: PowerSource? {
        powerInfo?.power ?? latestReading?.power
    }
}

/// What the monitor reads from a Joy-Con link, over Bluetooth (JoyConLink) or USB
/// (USBJoyConLink, Mac only).
@MainActor
protocol JoyConReadings: AnyObject {
    /// Reports are arriving.
    var isStreaming: Bool { get }
    var power: PowerFilter { get }
}
