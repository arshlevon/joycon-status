// Off unless the app is launched with `-JoyConDiagnostics` (works in Release builds too):
//
//   xcrun devicectl device process launch --device <udid> --terminate-existing --console \
//     -e '{"OS_ACTIVITY_DT_MODE":"YES"}' -- com.y5n465vuqg.joyconstatus -JoyConDiagnostics
//
// Then the log shows, on the iPad:
// - every Bluetooth advertisement with Nintendo's company id, once per Joy-Con and payload, even
//   one the app's filter turns down;
// - which USB devices iPadOS lets an app see in the IORegistry, and which of them are Nintendo's;
// - what the GameController framework makes of any controller.
// It answers "does the iPad see this Joy-Con at all, and over which link?".

import CoreBluetooth
import Foundation
import GameController

enum Diagnostics {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-JoyConDiagnostics")
    /// With `-JoyConReportSwitchTest` as well: once a Joy-Con streams its default report, switch
    /// it to report 0x05 and back, twice (8 s apart), logging how long each switch takes. A check
    /// for SHARiT, which reads 0x05 and would switch to the default report only now and then.
    static let switchTest = enabled
        && ProcessInfo.processInfo.arguments.contains("-JoyConReportSwitchTest")

    @MainActor private static var seenAdverts = Set<String>()

    /// Logs a Nintendo advertisement the first time its payload is seen from that peripheral.
    @MainActor
    static func advert(_ peripheral: CBPeripheral, manufacturer: Data, rssi: NSNumber, accepted: Bool) {
        guard enabled, manufacturer.count >= 2,
              manufacturer[manufacturer.startIndex] == 0x53,
              manufacturer[manufacturer.startIndex + 1] == 0x05
        else { return }
        let hex = manufacturer.map { String(format: "%02x", $0) }.joined(separator: " ")
        let key = "\(peripheral.identifier) \(hex)"
        guard seenAdverts.insert(key).inserted else { return }
        NSLog("Joy-Con Status diag: BLE advert %@ name=%@ rssi=%@ %@ data=%@",
              peripheral.identifier.uuidString, peripheral.name ?? "-", rssi,
              accepted ? "accepted" : "IGNORED", hex)
    }

    /// Logs the GameController framework's controllers, now and as they come and go.
    @MainActor
    static func startGameControllerLog() {
        guard enabled else { return }
        func log(_ controller: GCController, _ event: String) {
            let battery = controller.battery.map {
                String(format: "%.0f%% state %ld", $0.batteryLevel * 100, $0.batteryState.rawValue)
            } ?? "no battery info"
            NSLog("Joy-Con Status diag: GameController %@: %@ (%@), %@", event,
                  controller.vendorName ?? "-", controller.productCategory, battery)
        }
        NSLog("Joy-Con Status diag: GameController has %ld controllers", GCController.controllers().count)
        for controller in GCController.controllers() { log(controller, "present") }
        NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) {
            if let controller = $0.object as? GCController { log(controller, "connected") }
        }
        NotificationCenter.default.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) {
            if let controller = $0.object as? GCController { log(controller, "disconnected") }
        }
    }

    /// Logs the USB devices an app can see in the IORegistry. IOKit has no Swift module in the
    /// iPadOS SDK, so its functions are looked up at run time.
    static func logUSBDevices() {
        guard enabled, let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else {
            return
        }
        typealias Matching = @convention(c) (UnsafePointer<CChar>) -> Unmanaged<CFMutableDictionary>?
        typealias GetServices = @convention(c) (mach_port_t, CFDictionary, UnsafeMutablePointer<UInt32>) -> Int32
        typealias Next = @convention(c) (UInt32) -> UInt32
        typealias Release = @convention(c) (UInt32) -> Int32
        typealias Property = @convention(c) (UInt32, CFString, CFAllocator?, UInt32) -> Unmanaged<CFTypeRef>?
        typealias GetName = @convention(c) (UInt32, UnsafeMutablePointer<CChar>) -> Int32
        typealias GetParent = @convention(c) (UInt32, UnsafePointer<CChar>, UnsafeMutablePointer<UInt32>) -> Int32
        guard let matchingSym = dlsym(iokit, "IOServiceMatching"),
              let getSym = dlsym(iokit, "IOServiceGetMatchingServices"),
              let nextSym = dlsym(iokit, "IOIteratorNext"),
              let releaseSym = dlsym(iokit, "IOObjectRelease"),
              let propertySym = dlsym(iokit, "IORegistryEntryCreateCFProperty"),
              let nameSym = dlsym(iokit, "IORegistryEntryGetName"),
              let classSym = dlsym(iokit, "IOObjectGetClass"),
              let parentSym = dlsym(iokit, "IORegistryEntryGetParentEntry")
        else { return }
        let matching = unsafeBitCast(matchingSym, to: Matching.self)
        let getServices = unsafeBitCast(getSym, to: GetServices.self)
        let next = unsafeBitCast(nextSym, to: Next.self)
        let release = unsafeBitCast(releaseSym, to: Release.self)
        let property = unsafeBitCast(propertySym, to: Property.self)
        let getName = unsafeBitCast(nameSym, to: GetName.self)
        let getClass = unsafeBitCast(classSym, to: GetName.self)
        let getParent = unsafeBitCast(parentSym, to: GetParent.self)
        // Names and classes aren't properties, so they may show where properties are hidden.
        func describe(_ entry: UInt32) -> String {
            var name = [CChar](repeating: 0, count: 128)
            var cls = [CChar](repeating: 0, count: 128)
            let nameResult = getName(entry, &name)
            let classResult = getClass(entry, &cls)
            return "\"\(nameResult == 0 ? String(cString: name) : "?")\" <\(classResult == 0 ? String(cString: cls) : "?")>"
        }
        func parent(_ entry: UInt32) -> String {
            var up: UInt32 = 0
            guard getParent(entry, "IOService", &up) == 0 else { return "?" }
            defer { _ = release(up) }
            return describe(up)
        }

        // A class that always exists, to tell "none attached" from "not allowed to look".
        for className in ["IOPlatformExpertDevice", "IOUSBHostDevice", "IOUSBHostInterface", "IOHIDDevice"] {
            // IOServiceGetMatchingServices consumes the dictionary's +1 reference.
            guard let dictionary = matching(className)?.takeUnretainedValue() else { continue }
            var iterator: UInt32 = 0
            let result = getServices(0, dictionary, &iterator)
            var lines: [String] = []
            while case let entry = next(iterator), entry != 0 {
                func value(_ key: String) -> String {
                    guard let v = property(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
                        return "-"
                    }
                    if let n = v as? Int { return String(format: "0x%04x", n) }
                    return "\(v)"
                }
                let identity = describe(entry)
                switch className {
                case "IOUSBHostDevice":
                    lines.append("\(identity) \(value("idVendor")):\(value("idProduct")) \(value("USB Product Name"))")
                case "IOUSBHostInterface":
                    lines.append("\(identity) in \(parent(entry)) interface \(value("bInterfaceNumber")) class \(value("bInterfaceClass"))")
                case "IOHIDDevice":
                    lines.append("\(identity) in \(parent(entry)) \(value("VendorID")):\(value("ProductID")) \(value("Product"))")
                default:
                    lines.append(value("model"))
                }
                _ = release(entry)
            }
            if iterator != 0 { _ = release(iterator) }
            NSLog("Joy-Con Status diag: IORegistry %@: result 0x%08x, %ld found%@", className, result,
                  lines.count, lines.isEmpty ? "" : "\n  " + lines.joined(separator: "\n  "))
        }
    }
}
