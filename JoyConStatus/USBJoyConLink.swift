// Switch 2 Joy-Cons plugged into the Mac over USB (Mac build only; iPadOS has no API for this).
//
// On USB a Joy-Con is two interfaces: HID (interface 0), which streams input report 0x05, and a
// vendor bulk interface (interface 1) that takes the same 0x91 commands as the Bluetooth command
// characteristic, with byte 2 = 0x00 (USB). Nothing streams until the start sequence goes to the
// bulk interface. The sequence is SDL3's (SDL_hidapi_switch2.c, HIDAPI_DriverSwitch2_InitUSB),
// the code SHARiT builds as a dependency. Report 0x05 is the Bluetooth report with the report id
// in front, so the battery fields sit one byte later: voltage at 0x20, charge state at 0x22.
//
// The bulk interface is opened only to send the start sequence and closed straight after, and
// HID is read without seizing the device, so other apps can still use the Joy-Con.

#if os(macOS)
import Foundation
import IOKit
import IOKit.hid
import IOUSBHost

/// Finds Joy-Cons on USB and keeps one link per side.
@MainActor
final class USBJoyConWatcher {
    /// A side's link was added or removed, or its readings changed.
    var onChange: ((JoyConSide, _ urgent: Bool) -> Void)?

    private(set) var links: [JoyConSide: USBJoyConLink] = [:]
    private var manager: IOHIDManager?

    func start() {
        guard manager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matches: [[String: Any]] = [Switch2.Model.joyConL, .joyConR].map {
            [kIOHIDVendorIDKey: Int(Switch2.nintendoVendorID), kIOHIDProductIDKey: Int($0.rawValue)]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            MainActor.assumeIsolated {
                Unmanaged<USBJoyConWatcher>.fromOpaque(context!).takeUnretainedValue().added(device)
            }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            MainActor.assumeIsolated {
                Unmanaged<USBJoyConWatcher>.fromOpaque(context!).takeUnretainedValue().removed(device)
            }
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if result != kIOReturnSuccess {
            NSLog("Joy-Con Status: can't open HID manager (0x%08x)", result)
        }
        self.manager = manager
    }

    func stop() {
        guard let manager else { return }
        for side in Array(links.keys) {
            links.removeValue(forKey: side)?.close()
            onChange?(side, true)
        }
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = nil
    }

    /// Called twice a second: restarts a Joy-Con whose reports stopped.
    func checkLinks(now: TimeInterval) {
        for link in links.values {
            link.restartIfSilent(now: now)
        }
    }

    private func added(_ device: IOHIDDevice) {
        let productID = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
        guard let model = Switch2.Model(rawValue: UInt16(truncatingIfNeeded: productID)),
              let side = JoyConSide(model: model), links[side] == nil
        else { return }
        NSLog("Joy-Con Status: %@ on USB", model.name)
        let link = USBJoyConLink(device: device, model: model)
        link.onUpdate = { [weak self] urgent in self?.onChange?(side, urgent) }
        links[side] = link
        link.start()
        onChange?(side, true)
    }

    private func removed(_ device: IOHIDDevice) {
        guard let side = links.first(where: { $0.value.device === device })?.key else { return }
        NSLog("Joy-Con Status: %@ unplugged", links[side]!.model.name)
        links.removeValue(forKey: side)?.close()
        onChange?(side, true)
    }
}

/// One Joy-Con on USB.
@MainActor
final class USBJoyConLink: JoyConReadings {
    let device: IOHIDDevice
    let model: Switch2.Model

    /// Called for every report; `urgent` when streaming started.
    var onUpdate: ((_ urgent: Bool) -> Void)?

    private(set) var power = PowerFilter()
    private(set) var lastReportTime: TimeInterval = 0
    var isStreaming: Bool {
        lastReportTime > 0 && CFAbsoluteTimeGetCurrent() - lastReportTime < 2
    }

    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    private static let bufferSize = 128
    private var lastStartTime: TimeInterval = 0
    private var closed = false

    init(device: IOHIDDevice, model: Switch2.Model) {
        self.device = device
        self.model = model
    }

    deinit {
        buffer.deallocate()
    }

    func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, buffer, Self.bufferSize, { context, _, _, _, _, report, length in
            let data = Data(bytes: report, count: length)
            MainActor.assumeIsolated {
                Unmanaged<USBJoyConLink>.fromOpaque(context!).takeUnretainedValue().handle(data)
            }
        }, context)
        sendStartSequence()
    }

    func close() {
        closed = true
        IOHIDDeviceRegisterInputReportCallback(device, buffer, Self.bufferSize, nil, nil)
    }

    /// A Joy-Con that was reset or replugged has to be started again.
    func restartIfSilent(now: TimeInterval) {
        guard !closed, now - lastReportTime > 3, now - lastStartTime > 5 else { return }
        sendStartSequence()
    }

    private func handle(_ report: Data) {
        guard !closed, report.first == 0x05 else { return }
        let wasStreaming = isStreaming
        let now = CFAbsoluteTimeGetCurrent()
        lastReportTime = now
        power.add(report: report.dropFirst(), at: now)
        onUpdate?(!wasStreaming)
    }

    // MARK: Start sequence (bulk interface)

    private func sendStartSequence() {
        lastStartTime = CFAbsoluteTimeGetCurrent()
        guard let interface = Self.bulkInterface(of: IOHIDDeviceGetService(device)) else {
            NSLog("Joy-Con Status: %@ has no bulk interface", model.name)
            return
        }
        let name = model.name
        DispatchQueue.global(qos: .userInitiated).async {
            if let error = Self.send(Self.startSequence, to: interface) {
                NSLog("Joy-Con Status: starting %@ failed: %@", name, error)
            }
            IOObjectRelease(interface)
        }
    }

    /// Interface 1 of the USB device that owns this HID service (retained; the caller releases it).
    private static func bulkInterface(of hidService: io_service_t) -> io_service_t? {
        var entry = hidService
        IOObjectRetain(entry)
        // Walk up to the USB device.
        while IOObjectConformsTo(entry, "IOUSBHostDevice") == 0 {
            var parent: io_registry_entry_t = 0
            let result = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            IOObjectRelease(entry)
            guard result == KERN_SUCCESS else { return nil }
            entry = parent
        }
        defer { IOObjectRelease(entry) }

        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(entry, kIOServicePlane, &children) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(children) }
        while case let child = IOIteratorNext(children), child != 0 {
            let number = IORegistryEntryCreateCFProperty(child, "bInterfaceNumber" as CFString,
                                                         kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
            if number == 1, IOObjectConformsTo(child, "IOUSBHostInterface") != 0 {
                return child
            }
            IOObjectRelease(child)
        }
        return nil
    }

    /// Opens the bulk interface, sends each command and reads its reply, then closes it.
    /// Blocks for up to about a second: call it off the main thread.
    private nonisolated static func send(_ commands: [[UInt8]], to service: io_service_t) -> String? {
        let interface: IOUSBHostInterface
        do {
            interface = try IOUSBHostInterface(__ioService: service, options: [], queue: nil,
                                               interestHandler: nil)
        } catch {
            return "open: \(error.localizedDescription)"
        }
        defer { interface.destroy() }

        var outAddress: UInt8?
        var inAddress: UInt8?
        var endpoint: UnsafePointer<IOUSBEndpointDescriptor>?
        repeat {
            let current = endpoint.map {
                UnsafeRawPointer($0).assumingMemoryBound(to: IOUSBDescriptorHeader.self)
            }
            endpoint = IOUSBGetNextEndpointDescriptor(interface.configurationDescriptor,
                                                     interface.interfaceDescriptor, current)
            if let endpoint, IOUSBGetEndpointType(endpoint) == UInt8(kIOUSBEndpointTypeBulk.rawValue) {
                if IOUSBGetEndpointDirection(endpoint) == UInt8(kIOUSBEndpointDirectionOut.rawValue) {
                    outAddress = endpoint.pointee.bEndpointAddress
                } else {
                    inAddress = endpoint.pointee.bEndpointAddress
                }
            }
        } while endpoint != nil
        guard let outAddress, let inAddress else { return "no bulk endpoints" }

        do {
            let out = try interface.copyPipe(withAddress: Int(outAddress))
            let reply = try interface.copyPipe(withAddress: Int(inAddress))
            for command in commands {
                var count = 0
                try out.__sendIORequest(with: NSMutableData(bytes: command, length: command.count),
                                        bytesTransferred: &count, completionTimeout: 1)
                // Each command answers on the bulk IN pipe; the content isn't needed.
                try? reply.__sendIORequest(with: NSMutableData(length: 64), bytesTransferred: &count,
                                           completionTimeout: 0.1)
            }
        } catch {
            return error.localizedDescription
        }
        return nil
    }

    /// SDL3's USB start sequence, unchanged. Byte 0 command, 0x91 request, 0x00 USB, byte 3
    /// sub-command, byte 5 payload length.
    private nonisolated static let startSequence: [[UInt8]] = [
        [0x07, 0x91, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00],
        // Feature bits 0x27: buttons, sticks, motion, battery current.
        [0x0C, 0x91, 0x00, 0x02, 0x00, 0x04, 0x00, 0x00, 0x27, 0x00, 0x00, 0x00],
        [0x11, 0x91, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00],
        [0x0A, 0x91, 0x00, 0x08, 0x00, 0x14, 0x00, 0x00, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
         0xFF, 0xFF, 0xFF, 0x35, 0x00, 0x46, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
        [0x0C, 0x91, 0x00, 0x04, 0x00, 0x04, 0x00, 0x00, 0x27, 0x00, 0x00, 0x00],
        [0x01, 0x91, 0x00, 0x0C, 0x00, 0x00, 0x00, 0x00],
        [0x01, 0x91, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00],
        [0x08, 0x91, 0x00, 0x02, 0x00, 0x04, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00],
        // Report format 0x05.
        [0x03, 0x91, 0x00, 0x0A, 0x00, 0x04, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00],
        // Start output.
        [0x03, 0x91, 0x00, 0x0D, 0x00, 0x08, 0x00, 0x00, 0x01, 0x00, 0xFF, 0xFF, 0xFF, 0xFF,
         0xFF, 0xFF],
    ]
}
#endif
