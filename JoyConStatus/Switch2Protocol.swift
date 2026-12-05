// Nintendo Switch 2 controller protocol over Bluetooth LE.
//
// Ported from SHARiT's GHOST_Switch2ControllerIOS.mm (intern/ghost in ~/Developer/blender-ios-5.3),
// which was written from the community's protocol notes: ndeadly/switch2_controller_research,
// trevlars/switch2-controllers-linux and Peterksharma/switch2mac. The GATT UUIDs, the "0x91"
// command framing, the advertisement check and the handshake are SHARiT's.
//
// SHARiT's driver never reads the battery. The battery fields below come from the same
// research notes (hid_reports.md, input report 0x05, which is the report this characteristic
// streams): battery voltage in mV at 0x1F, a charge-state byte at 0x21 ("changes when USB power
// source connected ... settle[s] on 0x34. 0x20 when fully charged"), and an unlabelled
// "Battery Current?" field at 0x22. There is no percentage field: the level is estimated from
// the voltage.
//
// Over USB (the Mac build) the same report arrives through HID with its report id 0x05 in front,
// so after dropping that byte the layout is identical. See USBJoyConLink.swift.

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
    static let inputReportUUID = CBUUID(string: "AB7DE9BE-89FE-49AD-828F-118F09DF7FD2")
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
///
/// The research notes call 0x20 "fully charged", but on 2026-12-04 two Joy-Cons on a USB adapter
/// went from 0x34 to 0x20 at 3.70 V (about 14 %), with the voltage falling: 0x20 means external
/// power without charging, whether because the battery is full or because the supply stopped.
/// (Read as bits: 0x20 external power, 0x14 charging.) Fullness comes from the voltage instead.
enum PowerSource: Equatable {
    /// Charge-state byte 0x00: running on its battery.
    case battery
    /// 0x34 seen, and any other non-zero value except 0x20: on external power and charging.
    case charging
    /// 0x20: on external power but not charging.
    case pluggedIn

    init(chargeState: UInt8) {
        switch chargeState {
        case 0x00: self = .battery
        case 0x20: self = .pluggedIn
        default: self = .charging
        }
    }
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

    /// A plausible single-cell lithium-ion voltage; anything else means the field is not there.
    var hasPlausibleVoltage: Bool { (2_800...4_600).contains(millivolts) }

    init?(report: Data) {
        let p = [UInt8](report)
        guard p.count >= Switch2.minimumReportLength else { return nil }
        millivolts = Int(p[0x1F]) | (Int(p[0x20]) << 8)
        chargeState = p[0x21]
        currentRaw = Int16(bitPattern: UInt16(p[0x22]) | (UInt16(p[0x23]) << 8))
    }
}

/// Battery level from voltage. The Joy-Con does not report a percentage over Bluetooth, so this
/// is an estimate from a typical lithium-ion resting-voltage curve (4.20 V full, 3.27 V empty).
enum BatteryEstimate {
    private static let curve: [(millivolts: Double, percent: Double)] = [
        (4200, 100), (4150, 95), (4110, 90), (4080, 85), (4020, 80), (3980, 75), (3950, 70),
        (3910, 65), (3870, 60), (3850, 55), (3840, 50), (3820, 45), (3800, 40), (3790, 35),
        (3770, 30), (3750, 25), (3730, 20), (3710, 15), (3690, 10), (3610, 5), (3270, 0),
    ]

    static func percent(millivolts mv: Double) -> Double {
        guard let first = curve.first, let last = curve.last else { return 0 }
        if mv >= first.millivolts { return 100 }
        if mv <= last.millivolts { return 0 }
        for (hi, lo) in zip(curve, curve.dropFirst()) where mv >= lo.millivolts {
            let t = (mv - lo.millivolts) / (hi.millivolts - lo.millivolts)
            return lo.percent + t * (hi.percent - lo.percent)
        }
        return 0
    }
}

/// The battery readings of a stream of input reports, with the voltage smoothed over a few
/// seconds (reports arrive at 30-250 Hz and the voltage jitters). Used for Bluetooth and USB.
struct PowerFilter {
    private(set) var latestReading: PowerReading?
    private(set) var smoothedMillivolts: Double?
    private var lastSampleTime: TimeInterval = 0

    /// Adds one input report in the Bluetooth layout (over USB, without its report id byte).
    mutating func add(report: Data, at now: TimeInterval) {
        let previous = lastSampleTime
        lastSampleTime = now
        guard let reading = PowerReading(report: report) else { return }

        if reading.hasPlausibleVoltage {
            let mv = Double(reading.millivolts)
            if let smoothed = smoothedMillivolts, previous > 0 {
                // Exponential smoothing with a 3 s time constant.
                let dt = max(0, min(now - previous, 1))
                let alpha = 1 - exp(-dt / 3)
                smoothedMillivolts = smoothed + (mv - smoothed) * alpha
            } else {
                smoothedMillivolts = mv
            }
        }
        latestReading = reading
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
