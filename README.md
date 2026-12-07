<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/arshlevon-logo-white.svg">
    <img src="docs/arshlevon-logo.svg" alt="arshlevon" height="56">
  </picture>
</p>

# Joy-Con Status

Battery level, charging and a live view of the buttons for Nintendo Switch 2 Joy-Cons, on iPad
and Mac. An arshlevon app.

For each Joy-Con, left and right, the app shows whether it is connected, its battery level and
whether it is charging, and updates live as Joy-Cons connect, disconnect, or start or stop
charging. Once a Joy-Con is connected, its card grows to show a simple drawing of it: each
button lights up while you press it, and the stick's cap follows the stick. One screen, written
in SwiftUI for iPadOS 26 and macOS 26 (Liquid Glass).

- **iPad:** reads the Joy-Cons over Bluetooth LE.
- **Mac:** reads Joy-Cons plugged into the Mac over USB, and only USB, so it never takes a
  Joy-Con's Bluetooth link from an iPad or a console.

Not affiliated with or endorsed by Nintendo. Nintendo Switch and Joy-Con are trademarks of
Nintendo.

## Get it

There is no prebuilt download yet: build it from source with Xcode 26 or later. A free Apple
account is enough to run it on your own iPad, but apps signed that way stop opening after 7 days
until you build and install again.

1. Clone this repository and open `JoyConStatus.xcodeproj` in Xcode.
2. In the JoyConStatus target's **Signing & Capabilities**, choose your own team and change the
   bundle identifier (for example `com.yourname.joyconstatus`).
3. Choose your iPad (or **My Mac**) as the run destination and press Run.

From Terminal instead (find your iPad's identifier with `xcrun devicectl list devices`):

```bash
xcodebuild -project JoyConStatus.xcodeproj -scheme JoyConStatus -configuration Release -destination 'id=<device-udid>' -derivedDataPath build/device -allowProvisioningUpdates build
```

```bash
xcrun devicectl device install app --device <device-udid> build/device/Build/Products/Release-iphoneos/JoyConStatus.app
```

The Mac app builds with "Sign to Run Locally" and is not sandboxed, so it can reach USB:

```bash
xcodebuild -project JoyConStatus.xcodeproj -scheme JoyConStatus -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath build/mac build
```

## Use it

1. Open **Joy-Con Status** on the iPad. The first time, allow Bluetooth.
2. Press any button on a Joy-Con that's paired with a console. To pair a new one, hold the small
   sync button on its rail until the player lights sweep.
3. A Joy-Con talks to one device at a time. If a console or another app has it, close that first.
   The app lets go of the Joy-Cons when it goes to the background.
4. Once connected, the Joy-Con's card shows its battery and, below it, the Joy-Con itself. Press a
   button and it lights up in the drawing; move the stick and the cap moves with it, a line from
   the center showing how far; press the stick in and the cap lights up. The drawing is the
   Joy-Con held upright: its shoulder buttons (L and ZL, or R and ZR) above it, and SL and SR on
   the rail beside it.

On the Mac: plug each Joy-Con in with a USB cable or adapter that carries data (a charge-only
cable charges it, but the Mac can't see it), then open **Joy-Con Status.app** from
`build/mac/Build/Products/Debug/`, or copy it to Applications.

iPadOS has no way for an app to read a USB Joy-Con without a DriverKit driver, which needs
Apple's approval, so the iPad app stays on Bluetooth.

## How it reads the battery

The Switch 2 protocol isn't documented by Nintendo. The fields below come from the community's
research notes (see Credits) and were checked on hardware in December 2026.

- **Battery level:** Nintendo's default input report (0x07 on the left Joy-Con, 0x08 on the
  right; over Bluetooth the characteristic at handle 0x000E) has a *Power Info* byte at offset 1:
  bit 0 external power, bit 1 charging, bits 2-5 the battery level 0-9. The app shows that level
  to the nearest 10 % (level 8 of 9 shows as 90 %), and takes *Charging*, *Plugged In, Not
  Charging* and *Charged* (level 9 on external power) from the two bits.
- **One report at a time:** a Joy-Con streams one input report. Over Bluetooth, enabling the
  default report's characteristic stops report 0x05 (the report with the battery voltage and the
  full motion data); over USB the selection command picks one. The app reads only the default
  report, which also has the buttons and the stick (see below). Switching back
  and forth over Bluetooth works: turning one characteristic's notifications off and the other's
  on gives the new report's first packet 105-151 ms later (8 switches on two Joy-Cons).
- **Voltage:** report 0x05 has the battery voltage in mV at 0x1F; the app asks for it instead
  with command 0x0B/0x03 every 30 s and shows it in Help only. A lithium-ion voltage curve is a
  poor guide here: Joy-Cons that reported level 8 of 9 read 3.72-3.75 V, which such a curve calls
  15-25 %.
- Report 0x05 also has a charge-state code at 0x21 (0x00 on battery, 0x34 charging, 0x20
  otherwise), which is not the Power Info byte.
- Never send commands 0x0B/0x06 or 0x0B/0x07: over USB they stop the input reports.
- **Connecting:** the app doesn't scan while a connect is pending, and gives up on a connect after
  3 s and tries again. Scanning during a connect made the first connect after a button press
  hang until the Joy-Con stopped advertising.

Over USB the report id is byte 0, so every field is one byte later than over Bluetooth.

## How it reads the buttons and sticks

The button view reads the same default report as the battery, so it costs no extra Bluetooth
traffic and never switches reports.

- **Buttons:** two bytes at offset 2 of the default report, one bit per button. Left Joy-Con
  (0x07), first byte: 0x80 stick pressed, 0x40 Minus, 0x20 ZL, 0x10 L, 0x08 Up, 0x04 Left,
  0x02 Right, 0x01 Down; second byte: 0x80 SL, 0x40 SR, 0x01 Capture. Right Joy-Con (0x08), first
  byte: 0x80 stick pressed, 0x40 Plus, 0x20 ZR, 0x10 R, 0x08 X, 0x04 Y, 0x02 A, 0x01 B; second
  byte: 0x80 SL, 0x40 SR, 0x10 C, 0x01 Home.
- **Stick:** three bytes at offset 5, two packed 12-bit values (X in the low 12 bits, Y in the
  high 12), uncalibrated. Up and right are the higher values.
- **Calibration:** at connect the app reads the Joy-Con's own stick calibration from its memory
  (command 0x02/0x04, 11 bytes): the user calibration at 0x1FC042 if the stick was ever
  recalibrated on a console, else the factory one at 0x0130A8, else defaults (center 2048, reach
  1400). A block is the center, then how far the stick reaches above and below it, each as two
  packed 12-bit values. Each axis becomes -1 to 1 from there, and the innermost 5 % counts as
  centered so a resting stick stays still.
- The reports arrive many times a second. The app stores the buttons and stick only when they
  change (the stick in steps of 1 %), and only the drawing redraws when they do.
- If the default report can't be read, the app falls back to report 0x05, whose buttons are four
  bytes at offset 4 and whose stick is at 0x0A (left) or 0x0D (right).

## Diagnostics

Launched with `-JoyConDiagnostics` (Release builds too), the iPad app logs every Bluetooth
advertisement with Nintendo's company id (including ones its filter ignores), the USB devices
iPadOS lets an app see, what the GameController framework reports, and a count of reports every
5 s. Read the log from the Mac:

```bash
xcrun devicectl device process launch --device <device-udid> --terminate-existing --console -e '{"OS_ACTIVITY_DT_MODE":"YES"}' -- <bundle-id> -JoyConDiagnostics
```

Add `-JoyConReportSwitchTest` after `-JoyConDiagnostics` to also switch each Joy-Con from the
default report to report 0x05 and back, twice, 8 s apart, and log how long each switch takes.

The simulator has no Bluetooth. Debug builds launched with `-JoyConLayoutSample` (add
`-JoyConLayoutSampleOneMissing` for the not-connected card) show made-up readings, with a few
buttons held and the sticks tilted, for checking the layout.

## A USB probe for the Mac

`tools/usb_battery_mac.m` is a small command-line probe for Joy-Cons plugged into a Mac. It
opens each Joy-Con's vendor bulk interface (interface 1), sends SDL's USB start sequence, then
reads input report 0x05 and prints the voltage and the charge byte once a second:

```bash
clang -fobjc-arc tools/usb_battery_mac.m -framework Foundation -framework IOKit -framework IOUSBHost -o build/usb_battery && build/usb_battery 5
```

`tools/make_icon.swift` draws the app icon.

## Credits

- The Bluetooth driver is a Swift port of the Switch 2 driver in
  [-=S=-](https://github.com/arshlevon/-S-), a port of Blender to the iPad: GATT UUIDs, the 0x91
  command framing, the advertisement check, the handshake, the stick calibration reads and the
  player-LED keep-alive.
- Protocol research: [ndeadly/switch2_controller_research](https://github.com/ndeadly/switch2_controller_research)
  (`hid_reports.md`, `commands.md`),
  [trevlars/switch2-controllers-linux](https://github.com/trevlars/switch2-controllers-linux) and
  [Peterksharma/switch2mac](https://github.com/Peterksharma/switch2mac).
- The USB start sequence follows SDL3's Switch 2 driver (`SDL_hidapi_switch2.c`).

## License

Copyright © 2026 arshlevon.

Joy-Con Status is open-source software: you can redistribute it and/or modify it under the terms of the
GNU General Public License as published by the Free Software Foundation, either version 3 of the
License, or (at your option) any later version. See [LICENSE](LICENSE).

It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the
implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
