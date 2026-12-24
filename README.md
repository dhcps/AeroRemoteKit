# AeroRemoteKit

A Swift package that lets an iPhone app use the **Aufwind AeroRemote** Bluetooth remote: find it, connect, read buttons and battery, and get button presses as events. The code comes from the paragliding app VarioPad, where it has been running with a real AeroRemote since December 2026.

The package **only reads**. Nothing is ever written to the remote, except enabling notifications, which is the standard Bluetooth way to subscribe to a value.

- iOS 17 or later (macOS 14 for the tests), Swift 6
- No dependencies besides CoreBluetooth, Foundation, Observation and (for the test view) SwiftUI

[Deutsche Beschreibung](README.de.md)

## Installation

1. In Xcode: *File › Add Package Dependencies…* and enter this repository's URL.
2. In your app's `Info.plist`, add the Bluetooth permission text:
   `NSBluetoothAlwaysUsageDescription` = "Used for the remote control."
3. To stay connected while the screen is locked, enable *Signing & Capabilities › Background Modes › Uses Bluetooth LE accessories*.

```swift
import AeroRemoteKit

let remote = AeroRemote()   // create it on the main actor, for example in your app or a view model

remote.shouldRepeat = { index in                      // which buttons repeat while held
    AeroRemoteLayout.aeroRemoteButton(forIndex: index)?.direction != .press
}
remote.onButton = { index, kind in
    guard let button = AeroRemoteLayout.aeroRemoteButton(forIndex: index) else { return }
    switch (button.joystick, button.direction, kind) {
    case (.upper, .left, .press): print("previous page")
    case (.upper, .right, .press): print("next page")
    case (.upper, .up, .press), (.upper, .up, .repeat): print("zoom in")
    case (_, .press, .long): print("long press")
    default: break
    }
}
remote.onConnectionChange = { connected in print(connected ? "connected" : "disconnected") }
remote.start()   // asks for Bluetooth permission the first time
```

`AeroRemote` is `@Observable`, so SwiftUI views can show `state`, `battery`, `pressed` and so on directly. For a quick check there is a ready-made view:

```swift
AeroRemoteTestView(remote: remote)   // state, battery, both joysticks live, raw values
```

## What the class provides

| Property | Meaning |
|---|---|
| `state` | `off`, `bluetoothUnavailable`, `searching`, `connecting`, `connected` |
| `name`, `battery` | device name, battery in percent |
| `transport` | `notification` or `polling` (see below) |
| `usesConfigAccess` | only the configuration access was found, the remote will switch off after about 5 minutes (see below) |
| `pairingRequested` | iOS asked for pairing |
| `pressed`, `longPressed` | buttons down right now (field numbers 0…9), debounced |
| `rawHex`, `log` | last raw value and the last 12 distinct raw values, for troubleshooting |
| `onButton(index, kind)` | `press` when pressed, `repeat` every 0.15 s after holding 0.4 s (only if `shouldRepeat` says yes), `long` once after 0.6 s |

The timings can be changed with `releaseDebounce`, `repeatDelay`, `repeatInterval`, `longPressTime` and `configFallbackDelay`.

`start()` and `stop()` switch it on and off. The last connected remote is remembered in UserDefaults (`storageKey` in the initialiser, `nil` to remember nothing) and reconnected directly on the next start. `forgetRemote()` forgets it.

## Example: VarioPad

In VarioPad each of the ten controls can be given an action. This is the button assignment in the settings (labels in German). "Taste n" is field n − 1 in the table below, so Taste 1 is the upper joystick up and Taste 10 is pressing the lower joystick.

<img src="docs/variopad-settings.jpg" alt="VarioPad settings with the AeroRemote button layout" width="600">

## Which name to connect to

The AeroRemote shows up under several Bluetooth names, one per purpose. **Flight apps must use `AeroRemote_AIOS_…`.**

| Name | Meant for |
|---|---|
| `AeroRemote_AIOS_…` | apps using the open standard "Automation IO", such as this package. Advertises service `0x1815` |
| `AeroRemote_Config_…` | the manufacturer's configuration website. Advertises service `7594FE64-…` |
| `AeroRemote_XCTrack_…`, `AeroRemote_SkyTrackPro_…`, `AeroRemote_HID_…` | other apps and keyboard/volume functions, ignored by this package |

The buttons can be read through `AeroRemote_Config_…` as well, which makes the mistake easy to miss: in VarioPad the remote then switched itself off about 5 minutes and 10 seconds after connecting, whether or not buttons were pressed. (One session with a Bluetooth test app lasted longer; we don't know why.) The services after connecting look the same, so only the advertised name tells them apart.

The class looks for `AeroRemote_AIOS_…`. If only `AeroRemote_Config_…` shows up for 10 seconds, it connects to that and sets `usesConfigAccess`. In that case, check the [configuration website](https://aeroremote.aufwind.ch): the AIOS name only appears if at least one button is set to it ("burnair Go & FlySkyHy").

**Updating from the version of 12 December 2026:** that version picked `AeroRemote_Config_…`. After updating, the remote remembered back then is discarded and searched for again. Nothing to change in your code.

## The interface in detail

The AeroRemote uses the standard Bluetooth services, no proprietary protocol.

| What | UUID |
|---|---|
| Service "Automation IO", also in the advertisement of `AeroRemote_AIOS_…` | `0x1815` |
| Characteristic "Digital" (buttons), read and notify | `0x2A56` |
| Service "Battery" | `0x180F` |
| Characteristic "Battery Level" (0…100), read and notify | `0x2A19` |
| Configuration service in the advertisement of `AeroRemote_Config_…` (only for the fallback, never written to) | `7594FE64-D18B-49EF-90FD-9EDCFAAC5304` |

**Button value (0x2A56):** each button is a 2-bit field, starting at the lowest bit of the first byte. Field 0 = bits 0–1 of byte 0, field 1 = bits 2–3, …, field 4 = bits 0–1 of byte 1, and so on. `01` means pressed, `00` released. Several buttons can be down at once. Example: `11 40 00` = fields 0, 2 and 7.

**AeroRemote layout** (measured on one unit, December 2026): per joystick in the order up, right, down, left, press.

| Field | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 |
|---|---|---|---|---|---|---|---|---|---|---|
| Joystick | upper | upper | upper | upper | upper | lower | lower | lower | lower | lower |
| Direction | up | right | down | left | press | up | right | down | left | press |

Other remotes using the same standard (for example the FlyBeeper RC4) may order the fields differently. In that case use your own mapping instead of `AeroRemoteLayout.aeroRemote`. VarioPad lets the user press each direction once and records the field number.

## What we learned while testing

- **Notifications don't always start right away.** After connecting, the class enables notifications and also reads the value every 40 ms. As soon as the first notification arrives, reading stops. If none arrives within 2 s, it keeps polling (`transport = .polling`). Through `AeroRemote_Config_…` we never saw a notification; whether they arrive through `AeroRemote_AIOS_…` has not been checked yet. At most two reads are outstanding at a time.
- **Drop stale read replies.** Once notifications are running, a reply to an earlier read can still arrive. It is older and is ignored, otherwise a button appears stuck.
- **Flicker on release.** Holding a joystick at the edge of a direction makes the value jump to `00` and back for a moment. A release therefore only counts once the button stays up for 80 ms.
- **It switches itself off after 5 minutes if you use the wrong name.** See [Which name to connect to](#which-name-to-connect-to). Through `AeroRemote_AIOS_…` it stayed connected for more than 11 minutes in VarioPad (one unit, 24 December 2026).
- **It also switches itself off without a connection.** Without a connection the AeroRemote turns off after about 60 s. After a disconnect the class reconnects immediately, without a timeout. iOS connects as soon as the remote is back in range.
- **Pairing.** If the device requires pairing, iOS shows the dialog itself. If it was dismissed, `pairingRequested` is `true`. Then forget the device in *Settings › Bluetooth* and connect again.
- **One connection only.** If the remote is already connected to another app or device, scanning won't find it. `retrieveConnectedPeripherals` picks it up if it is already connected to this iPhone.

## Testing

```bash
swift test
```

The tests cover decoding the button value, the layout and choosing the right name. The Bluetooth connection itself can only be checked with a device, most easily with `AeroRemoteTestView` in a small app.

## Licence

MIT, see [LICENSE](LICENSE). AeroRemote is a product of Aufwind; this package is not affiliated with or endorsed by them.
