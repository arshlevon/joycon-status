// Nintendo Switch 2 controller protocol over Bluetooth LE.
//
// Ported from GHOST_Switch2ControllerIOS.mm in -=S=- (Blender for iPad, intern/ghost/intern),
// which was written from the community's protocol notes: ndeadly/switch2_controller_research,
// trevlars/switch2-controllers-linux and Peterksharma/switch2mac. The GATT UUIDs, the "0x91"
// command framing, the advertisement check and the handshake are -=S=-'s.
//
// -=S=-'s driver never reads the battery. The battery fields below come from the same
// research notes (ndeadly hid_reports.md) and were checked on hardware on 2026-12-04:
//
// - Nintendo's default input report (0x07 on the left Joy-Con, 0x08 on the right) has a
//   "Power Info" byte at offset 1: bit 0 external power, bit 1 charging, bits 2-5 the battery
//   level 0-9. This is the Joy-Con's own reading, and the one the app shows. Over Bluetooth it
//   comes on its own characteristic (handle 0x000E), next to report 0x05.
// - Input report 0x05 (-=S=-'s report) has the battery voltage in mV at 0x1F, a charge-state
//   code at 0x21 and an unlabelled "Battery Current?" field at 0x22. These are shown in Help only:
//   a voltage curve read 15-25 % on Joy-Cons that reported level 8 of 9 and were nearly full.
//
// The same default report has the buttons (2 bytes at offset 2) and the stick (3 bytes at
// offset 5, two packed 12-bit values), so the live button view needs no other report. The stick
// is calibrated with the Joy-Con's own calibration block, read from its memory at connect as
// -=S=-'s driver does (command 0x02/0x04).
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
    static let cmdMemory: UInt8 = 0x02
    static let subMemoryRead: UInt8 = 0x04

    /// Where a Joy-Con keeps its stick calibration (in the stick-1 slots, whichever hand it is
    /// for). The user slot reads 0xFFFFFF until the stick has been recalibrated on a console.
    static let userStickCalibration: UInt32 = 0x001F_C042
    static let factoryStickCalibration: UInt32 = 0x0001_30A8
    static let stickCalibrationLength: UInt8 = 0x0B

    /// The payload of a memory read (command 0x02/0x04): length, 0x7E, two zero bytes, then the
    /// address (u32 little-endian). The reply echoes the length at 0 and the address at 4-7; the
    /// data follows from 8.
    static func memoryReadPayload(_ address: UInt32, length: UInt8) -> [UInt8] {
        [length, 0x7E, 0x00, 0x00,
         UInt8(truncatingIfNeeded: address), UInt8(truncatingIfNeeded: address >> 8),
         UInt8(truncatingIfNeeded: address >> 16), UInt8(truncatingIfNeeded: address >> 24)]
    }

    /// The data of a memory read reply (after the 8-byte command header), or nil.
    static func memoryReadData(_ reply: [UInt8], length: UInt8) -> [UInt8]? {
        guard reply.count >= 8 + Int(length), reply[0] == length else { return nil }
        return Array(reply[8 ..< 8 + Int(length)])
    }

    /// -=S=-'s feature mask, known to stream on every model: buttons + sticks (0x03), motion
    /// (0x04), battery current (0x20), magnetometer (0x80).
    static let featureFlags: UInt8 = 0xA7

    /// Input reports shorter than this are ignored (as in -=S=-).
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

/// The buttons of a Joy-Con 2, both sides in one set: each side reports only its own.
struct JoyConButtons: OptionSet, Hashable {
    let rawValue: UInt32

    // Left Joy-Con.
    static let up = JoyConButtons(rawValue: 1 << 0)
    static let down = JoyConButtons(rawValue: 1 << 1)
    static let left = JoyConButtons(rawValue: 1 << 2)
    static let right = JoyConButtons(rawValue: 1 << 3)
    static let minus = JoyConButtons(rawValue: 1 << 4)
    static let capture = JoyConButtons(rawValue: 1 << 5)
    static let l = JoyConButtons(rawValue: 1 << 6)
    static let zl = JoyConButtons(rawValue: 1 << 7)
    // Right Joy-Con.
    static let a = JoyConButtons(rawValue: 1 << 8)
    static let b = JoyConButtons(rawValue: 1 << 9)
    static let x = JoyConButtons(rawValue: 1 << 10)
    static let y = JoyConButtons(rawValue: 1 << 11)
    static let plus = JoyConButtons(rawValue: 1 << 12)
    static let home = JoyConButtons(rawValue: 1 << 13)
    /// The C (GameChat) button under Home.
    static let c = JoyConButtons(rawValue: 1 << 14)
    static let r = JoyConButtons(rawValue: 1 << 15)
    static let zr = JoyConButtons(rawValue: 1 << 16)
    // Both: pressing the stick in, and the two buttons on the rail.
    static let stick = JoyConButtons(rawValue: 1 << 17)
    static let sl = JoyConButtons(rawValue: 1 << 18)
    static let sr = JoyConButtons(rawValue: 1 << 19)

    /// Sets each button whose bit is set in `byte`.
    fileprivate mutating func add(_ byte: UInt8, _ bits: [(UInt8, JoyConButtons)]) {
        for (mask, button) in bits where byte & mask != 0 {
            insert(button)
        }
    }
}

/// A Joy-Con's stick calibration: the raw center, and how far the stick reaches above and below
/// it on each axis. Read from the Joy-Con at connect; the defaults are -=S=-'s.
struct StickCalibration: Equatable {
    var center: (x: Double, y: Double) = (2048, 2048)
    var reachMax: (x: Double, y: Double) = (1400, 1400)
    var reachMin: (x: Double, y: Double) = (1400, 1400)

    init() {}

    /// From the 11-byte calibration block: center, reach above, reach below, each as two packed
    /// 12-bit values. Nil for an unset (0xFFFFFF) or short block.
    init?(block: [UInt8]) {
        guard block.count >= 9, !(block[0] == 0xFF && block[1] == 0xFF && block[2] == 0xFF) else {
            return nil
        }
        center = Self.raw(block, at: 0)
        reachMax = Self.raw(block, at: 3)
        reachMin = Self.raw(block, at: 6)
    }

    static func == (a: Self, b: Self) -> Bool {
        a.center == b.center && a.reachMax == b.reachMax && a.reachMin == b.reachMin
    }

    /// Three bytes: two packed 12-bit values, X in the low bits.
    static func raw(_ p: [UInt8], at i: Int) -> (x: Double, y: Double) {
        let v = UInt32(p[i]) | (UInt32(p[i + 1]) << 8) | (UInt32(p[i + 2]) << 16)
        return (Double(v & 0xFFF), Double(v >> 12))
    }

    /// The raw stick at `i` as -1...1 per axis, right and up positive.
    func stick(_ p: [UInt8], at i: Int) -> (x: Double, y: Double) {
        let raw = Self.raw(p, at: i)
        func axis(_ value: Double, _ center: Double, _ above: Double, _ below: Double) -> Double {
            let d = value - center
            if d >= 0 { return above > 0 ? min(d / above, 1) : 0 }
            return below > 0 ? -min(-d / below, 1) : 0
        }
        return (axis(raw.x, center.x, reachMax.x, reachMin.x),
                axis(raw.y, center.y, reachMax.y, reachMin.y))
    }
}

/// What a Joy-Con's buttons and stick are doing right now.
struct JoyConInput: Equatable {
    var buttons: JoyConButtons = []
    /// The stick, -1...1 on each axis, right and up positive, in steps of 0.01.
    var stickX: Double = 0
    var stickY: Double = 0

    init() {}

    init(buttons: JoyConButtons, stickX: Double, stickY: Double) {
        self.buttons = buttons
        self.stickX = stickX
        self.stickY = stickY
    }

    /// Nintendo's default input report (0x07 left, 0x08 right) in the Bluetooth layout (over USB,
    /// without its report id byte): buttons at 2-3, the stick at 5-7 (ndeadly hid_reports.md).
    init?(defaultReport p: [UInt8], side: JoyConSide, calibration: StickCalibration) {
        guard p.count >= 8 else { return nil }
        switch side {
        case .left:
            buttons.add(p[2], [(0x80, .stick), (0x40, .minus), (0x20, .zl), (0x10, .l),
                               (0x08, .up), (0x04, .left), (0x02, .right), (0x01, .down)])
            buttons.add(p[3], [(0x80, .sl), (0x40, .sr), (0x01, .capture)])
        case .right:
            buttons.add(p[2], [(0x80, .stick), (0x40, .plus), (0x20, .zr), (0x10, .r),
                               (0x08, .x), (0x04, .y), (0x02, .a), (0x01, .b)])
            buttons.add(p[3], [(0x80, .sl), (0x40, .sr), (0x10, .c), (0x01, .home)])
        }
        setStick(calibration.stick(p, at: 5))
    }

    /// Input report 0x05 in the Bluetooth layout: buttons at 4-7, the left Joy-Con's stick at
    /// 0x0A, the right one's at 0x0D. Used only when the default report isn't available.
    init?(report05 p: [UInt8], side: JoyConSide, calibration: StickCalibration) {
        guard p.count >= Switch2.minimumReportLength else { return nil }
        switch side {
        case .left:
            buttons.add(p[5], [(0x20, .capture), (0x08, .stick), (0x01, .minus)])
            buttons.add(p[6], [(0x80, .zl), (0x40, .l), (0x20, .sl), (0x10, .sr),
                               (0x08, .left), (0x04, .right), (0x02, .up), (0x01, .down)])
            setStick(calibration.stick(p, at: 0x0A))
        case .right:
            buttons.add(p[4], [(0x80, .zr), (0x40, .r), (0x20, .sl), (0x10, .sr),
                               (0x08, .a), (0x04, .b), (0x02, .x), (0x01, .y)])
            buttons.add(p[5], [(0x40, .c), (0x10, .home), (0x04, .stick), (0x02, .plus)])
            setStick(calibration.stick(p, at: 0x0D))
        }
    }

    /// Rounds to 0.01 (so a resting stick's jitter doesn't redraw the screen) and treats the
    /// innermost 5 % as centered.
    private mutating func setStick(_ stick: (x: Double, y: Double)) {
        let inDeadZone = stick.x * stick.x + stick.y * stick.y < 0.05 * 0.05
        stickX = inDeadZone ? 0 : (stick.x * 100).rounded() / 100
        stickY = inDeadZone ? 0 : (stick.y * 100).rounded() / 100
    }
}

/// What the monitor reads from a Joy-Con link, over Bluetooth (JoyConLink) or USB
/// (USBJoyConLink, Mac only).
@MainActor
protocol JoyConReadings: AnyObject {
    /// Reports are arriving.
    var isStreaming: Bool { get }
    var power: PowerFilter { get }
    /// The buttons and stick, as of the latest report.
    var input: JoyConInput { get }
}
