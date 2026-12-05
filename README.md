# Joy-Con Status

A one-screen app that shows, for each Nintendo Switch 2 Joy-Con (left and right): whether it is
connected, its battery level, and whether it is charging. It updates live as Joy-Cons connect,
disconnect, or start or stop charging. Standalone; not part of SHARiT.

One SwiftUI target, two platforms:

- **iPad:** reads the Joy-Cons over Bluetooth LE.
- **Mac:** reads Joy-Cons plugged into the Mac over USB, and only USB, so it never takes a
  Joy-Con's Bluetooth link from the iPad or a console. iPadOS has no API for this without a
  DriverKit driver (which needs a paid developer account and Apple's approval).

## Use it

1. Open **Joy-Con Status** on the iPad home screen. The first time, allow Bluetooth.
2. Press any button on a Joy-Con that's paired with a console. To pair a new one, hold the small
   sync button on its rail until the player lights sweep.
3. A Joy-Con talks to one device at a time. If SHARiT or a console has it, close that first. The
   app lets go of the Joy-Cons when it goes to the background.

On the Mac: plug each Joy-Con into the Mac with a USB adapter or cable that carries data (a
charge-only cable charges it, but the Mac can't see it), then open **Joy-Con Status.app** from
`build/mac/Build/Products/Debug/` (or copy it to Applications).

## Build

Open `JoyConStatus.xcodeproj` in Xcode and Run on the iPad, or from Terminal:

```bash
xcodebuild -project JoyConStatus.xcodeproj -scheme JoyConStatus -configuration Release -destination 'id=<device-udid>' -derivedDataPath build/device -allowProvisioningUpdates build
```

```bash
xcrun devicectl device install app --device <device-udid> build/device/Build/Products/Release-iphoneos/JoyConStatus.app
```

Signing: team Y5N465VUQG, bundle id `com.y5n465vuqg.joyconstatus`, automatic signing. The team's
free profile lasts 7 days; after that, rebuild and reinstall. If SHARiT might be installing to the
same iPad at the same time, take `~/Developer/.sharit_lock` first.

The Mac app ("Sign to Run Locally", no profile, not sandboxed so it can reach USB):

```bash
xcodebuild -project JoyConStatus.xcodeproj -scheme JoyConStatus -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build/mac build
```

## Where the code comes from

- `Switch2Protocol.swift`, `JoyConLink.swift`: a Swift port of SHARiT's
  `intern/ghost/intern/GHOST_Switch2ControllerIOS.mm` (GATT UUIDs, the 0x91 command framing, the
  advertisement check, the handshake, the 1 Hz player-LED keep-alive). SHARiT connects one
  controller; this app keeps a left and a right Joy-Con connected at once, and leaves out the stick
  calibration reads.
- SHARiT's driver (and SDL3's Switch 2 driver) never read battery or charging. Those fields come
  from ndeadly/switch2_controller_research (`hid_reports.md`, `commands.md`), checked on hardware
  on 2026-12-04:
  - **Battery level:** Nintendo's default input report (0x07 on the left Joy-Con, 0x08 on the
    right; over Bluetooth the characteristic at handle 0x000E) has a *Power Info* byte at offset
    1: bit 0 external power, bit 1 charging, bits 2-5 the battery level 0-9. The app shows that
    level to the nearest 10 % (level 8 of 9 shows as 90 %), and takes *Charging*, *Plugged In,
    Not Charging* and *Charged* (level 9 on external power) from the two bits.
  - **One report at a time:** a Joy-Con streams one input report. Over Bluetooth, enabling the
    default report's characteristic stopped report 0x05 (SHARiT's report, with buttons, sticks
    and motion); over USB the selection command picks one. The app reads only the default report.
    Switching back and forth over Bluetooth works: turning one characteristic's notifications off
    and the other's on gives the new report's first packet 105-151 ms later, with no retry
    (8 switches on two Joy-Cons, 2026-12-05).
  - **Voltage:** report 0x05 has the battery voltage in mV at 0x1F; the app asks for it instead
    with command 0x0B/0x03 every 30 s and shows it in Help only. An earlier version turned it
    into a percentage with a lithium-ion curve: Joy-Cons that reported level 8 of 9 read
    3.72-3.75 V, which that curve called 15-25 %.
  - Report 0x05 also has a charge-state code at 0x21 (0x00 on battery, 0x34 charging, 0x20
    otherwise), which is not the Power Info byte.
  - Never send commands 0x0B/0x06 or 0x0B/0x07: on USB they stopped the input reports.

## Layout check in the simulator

The simulator has no Bluetooth. Debug builds launched with `-JoyConLayoutSample` (add
`-JoyConLayoutSampleOneMissing` for the not-connected card) show made-up readings for checking the
layout. Release builds don't have this.

## Diagnostics on the iPad

Launched with `-JoyConDiagnostics` (Release builds too), the app logs every Bluetooth advertisement
with Nintendo's company id (including ones its filter ignores), the USB devices iPadOS lets an app
see in the IORegistry, and what the GameController framework reports. Read the log from the Mac:

```bash
xcrun devicectl device process launch --device <device-udid> --terminate-existing --console -e '{"OS_ACTIVITY_DT_MODE":"YES"}' -- com.y5n465vuqg.joyconstatus -JoyConDiagnostics
```

Add `-JoyConReportSwitchTest` after `-JoyConDiagnostics` to also switch each Joy-Con from the
default report to report 0x05 and back, twice, 8 s apart, and log how long each switch takes.

`tools/make_icon.swift` draws the app icon.

## Reading the battery over USB on the Mac

The Mac app does this in `USBJoyConLink.swift` (IOHIDManager + IOUSBHost). `tools/usb_battery_mac.m`
is the same thing as a small Mac command-line probe for Joy-Cons plugged into the Mac
through a USB adapter that carries data (a charge-only cable shows no Joy-Con devices). It opens
each Joy-Con's vendor bulk interface (interface 1), sends SDL's USB start sequence, then reads HID
input report 0x05 and prints the voltage and the charge byte once a second. Over USB the report id
is byte 0, so every field is one byte later than over Bluetooth: voltage at 0x20, charge byte at
0x22. (The app itself selects report 0x07/0x08 instead, for the Power Info byte at USB byte 2.)
No download or install is needed:

```
clang -fobjc-arc tools/usb_battery_mac.m -framework Foundation -framework IOKit -framework IOUSBHost -o build/usb_battery && build/usb_battery 5
```

iPadOS apps can't open a USB device's bulk interface without a DriverKit driver, so the iPad app
stays on Bluetooth. Tested 2026-12-04 on the Mac through a USB adapter: L 3750 mV, R 3719 mV,
charge byte 0x34 on both; about 40 minutes later 0x20 at 3706 and 3677 mV.
