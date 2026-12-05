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
  from ndeadly/switch2_controller_research, `hid_reports.md`, input report 0x05 (the report this
  characteristic streams):
  - `0x1F`, 2 bytes: battery voltage in mV.
  - `0x21`, 1 byte: charge state. The notes say it "changes when USB power source connected",
    settles on 0x34 while charging, and reads 0x20 when fully charged. Tested 2026-12-04: 0x34
    while charging (grip and USB adapter), then 0x20 on the USB adapter at 3.70 V and 3.68 V with
    the voltage falling, so 0x20 means *on external power, not charging*, not *full*. The app
    reads 0x00 as *Not Charging*, 0x20 as *Plugged In, Not Charging* (shown as *Charged* when the
    voltage estimate is 95 % or more) and any other value as *Charging*. The raw byte is in Help.
  - `0x22`, 2 bytes: "Battery Current?" (units and sign undocumented; shown raw in Help only).
- There is no percentage field over Bluetooth, so the level is an **estimate** from the voltage (a
  typical lithium-ion curve, 3.27 V empty to 4.20 V full), smoothed and rounded to 5 %. It reads
  high while charging.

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

`tools/make_icon.swift` draws the app icon.

## Reading the battery over USB on the Mac

The Mac app does this in `USBJoyConLink.swift` (IOHIDManager + IOUSBHost). `tools/usb_battery_mac.m`
is the same thing as a small Mac command-line probe for Joy-Cons plugged into the Mac
through a USB adapter that carries data (a charge-only cable shows no Joy-Con devices). It opens
each Joy-Con's vendor bulk interface (interface 1), sends SDL's USB start sequence, then reads HID
input report 0x05 and prints the voltage, the estimated percentage and the charge byte once a
second. Over USB the report id is byte 0, so every field is one byte later than over Bluetooth:
voltage at 0x20, charge byte at 0x22. No download or install is needed:

```
clang -fobjc-arc tools/usb_battery_mac.m -framework Foundation -framework IOKit -framework IOUSBHost -o build/usb_battery && build/usb_battery 5
```

iPadOS apps can't open a USB device's bulk interface without a DriverKit driver, so the iPad app
stays on Bluetooth. Tested 2026-12-04 on the Mac through a USB adapter: L 3750 mV, R 3719 mV,
charge byte 0x34 on both; about 40 minutes later 0x20 at 3706 and 3677 mV.
