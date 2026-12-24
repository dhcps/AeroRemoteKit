# AeroRemoteKit

Swift-Paket, mit dem eine iPhone-App die Bluetooth-Fernbedienung **Aufwind AeroRemote** nutzen kann: finden, verbinden, Tasten und Akku auslesen, Tastendrücke als Ereignisse weitergeben. Der Code stammt aus der Gleitschirm-App VarioPad und läuft dort seit Dezember 2026 mit einer echten AeroRemote.

Das Paket **liest nur**. Auf die Fernbedienung wird nie etwas geschrieben. Die einzige Ausnahme ist das Einschalten der Benachrichtigung, das der Bluetooth-Standard dafür vorsieht.

- iOS 17 oder neuer (macOS 14 für die Tests), Swift 6
- Keine Abhängigkeiten außer CoreBluetooth, Foundation, Observation und (für die Testansicht) SwiftUI

[English description](README.md)

## Einbinden

1. In Xcode: *File › Add Package Dependencies…* und die Adresse dieses Repositorys eingeben.
2. In der `Info.plist` der App den Text für die Bluetooth-Abfrage setzen:
   `NSBluetoothAlwaysUsageDescription` = „Für die Fernbedienung.“
3. Soll die Fernbedienung auch bei gesperrtem Bildschirm verbunden bleiben, unter *Signing & Capabilities › Background Modes* „Uses Bluetooth LE accessories“ einschalten.

```swift
import AeroRemoteKit

let remote = AeroRemote()   // auf dem Main Actor anlegen, zum Beispiel in der App oder einem View-Modell

remote.shouldRepeat = { index in                      // welche Tasten beim Halten wiederholen
    AeroRemoteLayout.aeroRemoteButton(forIndex: index)?.direction != .press
}
remote.onButton = { index, kind in
    guard let button = AeroRemoteLayout.aeroRemoteButton(forIndex: index) else { return }
    switch (button.joystick, button.direction, kind) {
    case (.upper, .left, .press): print("Seite zurück")
    case (.upper, .right, .press): print("Seite vor")
    case (.upper, .up, .press), (.upper, .up, .repeat): print("Zoom +")
    case (_, .press, .long): print("lang gedrückt")
    default: break
    }
}
remote.onConnectionChange = { verbunden in print(verbunden ? "verbunden" : "getrennt") }
remote.start()   // fragt beim ersten Mal nach der Bluetooth-Erlaubnis
```

`AeroRemote` ist `@Observable`. SwiftUI-Ansichten können `state`, `battery`, `pressed` usw. direkt anzeigen. Für einen schnellen Test gibt es eine fertige Ansicht:

```swift
AeroRemoteTestView(remote: remote)   // Zustand, Akku, beide Joysticks live, Rohwerte
```

## Was die Klasse liefert

| Eigenschaft | Bedeutung |
|---|---|
| `state` | `off`, `bluetoothUnavailable`, `searching`, `connecting`, `connected` |
| `name`, `battery` | Gerätename, Akku in Prozent |
| `transport` | `notification` oder `polling` (siehe unten) |
| `usesConfigAccess` | nur der Einstell-Zugang war zu finden, die Fernbedienung geht nach etwa 5 Minuten aus (siehe unten) |
| `pairingRequested` | iOS hat eine Kopplung verlangt |
| `pressed`, `longPressed` | gerade gedrückte Tasten (Feldnummern 0…9), entprellt |
| `rawHex`, `log` | letzter Rohwert und die letzten 12 verschiedenen Rohwerte, zur Fehlersuche |
| `onButton(index, kind)` | `press` beim Drücken, `repeat` alle 0,15 s nach 0,4 s Halten (nur wenn `shouldRepeat` ja sagt), `long` einmal nach 0,6 s |

Die Zeiten lassen sich über `releaseDebounce`, `repeatDelay`, `repeatInterval`, `longPressTime` und `configFallbackDelay` ändern.

`start()` und `stop()` schalten ein und aus. Die zuletzt verbundene Fernbedienung wird in den UserDefaults gemerkt (`storageKey` im Initialisierer, `nil` für nichts merken) und beim nächsten Start direkt wieder verbunden. `forgetRemote()` vergisst sie.

## Beispiel: VarioPad

In VarioPad lässt sich jeder der zehn Richtungen eine Aktion zuordnen. So sieht die Belegung in den Einstellungen aus. „Taste n“ ist Feld n − 1 in der Tabelle unten: Taste 1 ist der obere Joystick nach oben, Taste 10 das Drücken des unteren.

<img src="docs/variopad-settings.jpg" alt="VarioPad-Einstellung mit der Tastenbelegung der AeroRemote" width="600">

## Mit welchem Namen verbinden

Die AeroRemote meldet sich unter mehreren Bluetooth-Namen, je nach Zweck. **Flug-Apps müssen `AeroRemote_AIOS_…` nehmen.**

| Name | Gedacht für |
|---|---|
| `AeroRemote_AIOS_…` | Apps mit dem offenen Standard „Automation IO“, so wie dieses Paket. Sendet den Dienst `0x1815` aus |
| `AeroRemote_Config_…` | die Einstell-Webseite des Herstellers. Sendet den Dienst `7594FE64-…` aus |
| `AeroRemote_XCTrack_…`, `AeroRemote_SkyTrackPro_…`, `AeroRemote_HID_…` | andere Apps sowie Tastatur- und Lautstärkefunktionen, von diesem Paket nicht beachtet |

Die Tasten lassen sich auch über `AeroRemote_Config_…` lesen, deshalb fällt der Fehler zuerst nicht auf: In VarioPad schaltete sich die Fernbedienung dann etwa 5 Minuten und 10 Sekunden nach dem Verbinden ab, egal ob Tasten gedrückt wurden. (Eine Sitzung mit einer Bluetooth-Test-App hielt länger, den Grund kennen wir nicht.) Die Dienste nach dem Verbinden sehen gleich aus, unterscheiden lassen sich die Zugänge nur am ausgesendeten Namen.

Die Klasse sucht `AeroRemote_AIOS_…`. Zeigt sich 10 Sekunden lang nur `AeroRemote_Config_…`, verbindet sie sich damit und setzt `usesConfigAccess`. Dann auf der [Einstell-Webseite](https://aeroremote.aufwind.ch) nachsehen: Der AIOS-Name erscheint nur, wenn mindestens eine Taste darauf eingestellt ist („burnair Go & FlySkyHy“).

**Umstieg von der Fassung vom 12. Dezember 2026:** Sie nahm `AeroRemote_Config_…`. Nach dem Aktualisieren wird die damals gemerkte Fernbedienung verworfen und neu gesucht. Am eigenen Code ist nichts zu ändern.

## Die Schnittstelle im Detail

Die AeroRemote nutzt die Bluetooth-Standarddienste, keine eigene Datenübertragung.

| Was | UUID |
|---|---|
| Dienst „Automation IO“, auch in der Werbung von `AeroRemote_AIOS_…` | `0x1815` |
| Merkmal „Digital“ (Tasten), lesen und benachrichtigen | `0x2A56` |
| Dienst „Battery“ | `0x180F` |
| Merkmal „Battery Level“ (0…100), lesen und benachrichtigen | `0x2A19` |
| Einstell-Dienst in der Werbung von `AeroRemote_Config_…` (nur für den Ausweg, wird nie beschrieben) | `7594FE64-D18B-49EF-90FD-9EDCFAAC5304` |

**Tastenwert (0x2A56):** Jede Taste ist ein 2-Bit-Feld, beginnend beim niedrigsten Bit des ersten Bytes. Feld 0 = Bits 0–1 von Byte 0, Feld 1 = Bits 2–3, …, Feld 4 = Bits 0–1 von Byte 1 usw. `01` heißt gedrückt, `00` los. Mehrere Tasten können gleichzeitig gedrückt sein. Beispiel: `11 40 00` = Felder 0, 2 und 7.

**Belegung der AeroRemote** (an einem Gerät gemessen, Dezember 2026): Je Joystick in der Reihenfolge hoch, rechts, runter, links, drücken.

| Feld | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 |
|---|---|---|---|---|---|---|---|---|---|---|
| Joystick | oben | oben | oben | oben | oben | unten | unten | unten | unten | unten |
| Richtung | hoch | rechts | runter | links | drücken | hoch | rechts | runter | links | drücken |

Andere Fernbedienungen mit demselben Standard (zum Beispiel FlyBeeper RC4) können die Felder anders ordnen. Dann die eigene Zuordnung verwenden statt `AeroRemoteLayout.aeroRemote`. VarioPad lässt dafür jede Richtung einmal drücken und merkt sich die Feldnummer.

## Was wir beim Ausprobieren gelernt haben

- **Benachrichtigung kommt nicht immer sofort.** Nach dem Verbinden schaltet die Klasse die Benachrichtigung ein und liest zusätzlich alle 40 ms den Wert. Sobald die erste Benachrichtigung kommt, hört das Lesen auf. Kommt nach 2 s keine, bleibt es beim Lesen (`transport = .polling`). Über `AeroRemote_Config_…` kam bei uns nie eine Benachrichtigung; ob sie über `AeroRemote_AIOS_…` kommt, ist noch nicht geprüft. Höchstens zwei Leseanfragen sind gleichzeitig offen.
- **Alte Leseantworten verwerfen.** Läuft schon die Benachrichtigung, kann noch eine Antwort auf eine frühere Leseanfrage eintreffen. Die ist älter und wird ignoriert, sonst „klemmt“ eine Taste.
- **Flackern beim Loslassen.** Hält man einen Joystick am Rand einer Richtung, springt der Wert kurz auf `00` und zurück. Loslassen zählt deshalb erst, wenn die Taste 80 ms los bleibt.
- **Mit dem falschen Namen schaltet sie sich nach 5 Minuten ab.** Siehe [Mit welchem Namen verbinden](#mit-welchem-namen-verbinden). Über `AeroRemote_AIOS_…` blieb sie in VarioPad mehr als 11 Minuten verbunden (ein Gerät, 24. Dezember 2026).
- **Ohne Verbindung schaltet sie sich auch ab.** Ohne Verbindung geht die AeroRemote nach etwa 60 s aus. Nach einer Trennung verbindet die Klasse deshalb sofort wieder, ohne Zeitlimit. iOS verbindet, sobald sie wieder in Reichweite ist.
- **Kopplung.** Verlangt das Gerät eine Kopplung, zeigt iOS den Dialog selbst. Wurde er weggeklickt, steht `pairingRequested` auf `true`. Dann in *Einstellungen › Bluetooth* das Gerät ignorieren und neu verbinden.
- **Nur eine Verbindung.** Hängt die Fernbedienung schon an einer anderen App oder einem anderen Gerät, findet die Suche sie nicht. `retrieveConnectedPeripherals` holt sie, wenn sie schon mit diesem iPhone verbunden ist.

## Prüfen

```bash
swift test
```

Die Tests prüfen das Zerlegen des Tastenwerts, die Belegung und die Wahl des richtigen Namens. Die Bluetooth-Verbindung selbst lässt sich nur mit einem Gerät prüfen, am einfachsten mit `AeroRemoteTestView` in einer kleinen App.

## Lizenz

MIT, siehe [LICENSE](LICENSE). AeroRemote ist ein Produkt von Aufwind. Dieses Paket stammt nicht von Aufwind und ist nicht mit ihnen abgestimmt.
