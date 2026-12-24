@preconcurrency import CoreBluetooth
import Foundation
import Observation

/// Bluetooth LE remote with buttons on the standard "Automation IO" service, such as the Aufwind AeroRemote
/// (or the FlyBeeper RC4).
///
/// The class only reads: buttons and battery level. Nothing is ever written to the remote except
/// enabling notifications, which is the standard way to subscribe to a characteristic.
///
/// The AeroRemote shows up under several names, one per purpose. Flight apps belong on "AeroRemote_AIOS_…".
/// "AeroRemote_Config_…" is meant for the manufacturer's configuration website: the buttons work there too, but
/// the remote switches itself off after a good 5 minutes. This class therefore only uses it as a last resort,
/// see `usesConfigAccess`.
///
/// ```swift
/// let remote = AeroRemote()
/// remote.onButton = { index, kind in
///     guard kind == .press, let button = AeroRemoteLayout.aeroRemoteButton(forIndex: index) else { return }
///     print("pressed", button)
/// }
/// remote.start()
/// ```
@MainActor
@Observable
public final class AeroRemote: NSObject {
    public enum State: String, Sendable {
        case off, bluetoothUnavailable, searching, connecting, connected
    }

    /// How button values arrive. Some units only send notifications after a while (or never),
    /// so the class reads the value every 40 ms until the first notification arrives.
    public enum Transport: String, Sendable {
        case notification, polling
    }

    // MARK: Bluetooth identifiers

    /// Configuration service, advertised by "AeroRemote_Config_…". Only used to find that access as a fallback;
    /// nothing is ever read from or written to it.
    public static let advertisedService = CBUUID(string: "7594FE64-D18B-49EF-90FD-9EDCFAAC5304")
    /// Bluetooth SIG "Automation IO" service, advertised by "AeroRemote_AIOS_…", and its "Digital" characteristic (the buttons).
    public static let automationIOService = CBUUID(string: "1815")
    public static let digitalCharacteristic = CBUUID(string: "2A56")
    /// Bluetooth SIG "Battery" service and "Battery Level" characteristic (0…100 %).
    public static let batteryService = CBUUID(string: "180F")
    public static let batteryLevelCharacteristic = CBUUID(string: "2A19")

    // MARK: Observable state

    public private(set) var state = State.off
    public private(set) var name: String?
    /// Battery level in percent, once read.
    public private(set) var battery: Int?
    public private(set) var transport: Transport?
    /// Only the configuration access "AeroRemote_Config_…" could be found. The buttons work, but the remote switches
    /// itself off after a good 5 minutes. Usually no button is set to AIOS on the manufacturer's configuration website.
    public private(set) var usesConfigAccess = false
    /// iOS refused a read for missing authentication or encryption. The user must pair the remote
    /// (iOS shows the pairing dialog by itself; if it was dismissed, forget the device in Settings › Bluetooth).
    public private(set) var pairingRequested = false
    /// Field indices that are down right now (0…9 on the AeroRemote), after debouncing.
    public private(set) var pressed: Set<Int> = []
    /// Field indices held for at least 0.6 s.
    public private(set) var longPressed: Set<Int> = []
    /// Last raw value of 0x2A56 as hex bytes, for diagnostics.
    public private(set) var rawHex = ""
    /// Recent distinct raw values, newest first: milliseconds since connecting, N = notification / R = read, hex.
    public private(set) var log: [String] = []

    // MARK: Callbacks

    /// Called on press, on repeat and on long press, on the main actor. Argument: field index and kind.
    @ObservationIgnored public var onButton: ((Int, PressKind) -> Void)?
    /// Should holding this field repeat? Default: no repeats.
    @ObservationIgnored public var shouldRepeat: ((Int) -> Bool)?
    /// Called with true on connect and false on disconnect.
    @ObservationIgnored public var onConnectionChange: ((Bool) -> Void)?

    // MARK: Timing

    /// A release only counts after the field stays up this long (the AeroRemote flickers when a joystick is
    /// held at the edge of a direction).
    @ObservationIgnored public var releaseDebounce: Duration = .milliseconds(80)
    /// Seconds until a held button starts repeating, between repeats, and until it counts as a long press.
    @ObservationIgnored public var repeatDelay = 0.4
    @ObservationIgnored public var repeatInterval = 0.15
    @ObservationIgnored public var longPressTime = 0.6
    /// How long to wait for "AeroRemote_AIOS_…" once only the configuration access has been seen.
    @ObservationIgnored public var configFallbackDelay: Duration = .seconds(10)

    // MARK: Private

    /// Key given to `init`. Earlier versions stored the configuration access under it, so it is only cleared.
    @ObservationIgnored private let oldStorageKey: String
    @ObservationIgnored private let storageKey: String
    @ObservationIgnored private var connectedSince = Date()
    @ObservationIgnored private var lastRaw = ""
    @ObservationIgnored private var pendingRelease: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var holdTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var connectedID: UUID?
    /// Configuration access seen while scanning, only for the fallback.
    @ObservationIgnored private var configPeripheral: CBPeripheral?
    @ObservationIgnored private var fallback: Task<Void, Never>?
    @ObservationIgnored private var buttons: CBCharacteristic?
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private var openReads = 0
    @ObservationIgnored private var running = false

    /// - Parameter storageKey: UserDefaults key under which the last connected remote is remembered,
    ///   so the next start reconnects to it directly. Pass nil to remember nothing.
    public init(storageKey: String? = "AeroRemoteKit.peripheral") {
        oldStorageKey = storageKey ?? ""
        self.storageKey = storageKey.map { $0.isEmpty ? "" : $0 + ".flight" } ?? ""
        super.init()
    }

    /// Start looking for the remote and stay connected. Reconnects by itself after a drop-out.
    /// The first call creates the CBCentralManager, which makes iOS ask for Bluetooth permission.
    public func start() {
        guard !running else { return }
        running = true
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) } else { search() }
    }

    /// Disconnect and stop looking.
    public func stop() {
        guard running else { return }
        running = false
        pollTimer?.invalidate(); pollTimer = nil
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        central?.stopScan()
        fallback?.cancel(); fallback = nil
        configPeripheral = nil; usesConfigAccess = false
        peripheral = nil; buttons = nil; transport = nil
        releaseAll()
        state = .off
    }

    /// Forget the remembered remote, so the next search takes the first remote it finds.
    public func forgetRemote() {
        if !storageKey.isEmpty { UserDefaults.standard.removeObject(forKey: storageKey) }
    }

    // MARK: Connecting

    enum Access { case flight, config, other }

    /// Which access a device name stands for.
    nonisolated static func access(forName name: String?) -> Access {
        guard let name else { return .other }   // the name often arrives with a later packet
        if name.hasPrefix("AeroRemote_AIOS") { return .flight }
        if name.hasPrefix("AeroRemote_Config") { return .config }
        // "AeroRemote_XCTrack_…", "AeroRemote_HID_…" etc. speak other protocols. Other makers' remotes are fine.
        return name.hasPrefix("AeroRemote_") ? .other : .flight
    }

    private func search() {
        guard running, let c = central, c.state == .poweredOn else { return }
        if !oldStorageKey.isEmpty { UserDefaults.standard.removeObject(forKey: oldStorageKey) }
        if !storageKey.isEmpty,
           let id = UserDefaults.standard.string(forKey: storageKey).flatMap(UUID.init(uuidString:)),
           let p = c.retrievePeripherals(withIdentifiers: [id]).first {
            connect(p)
        } else if let p = c.retrieveConnectedPeripherals(withServices: [Self.automationIOService])
            .first(where: { Self.access(forName: $0.name) == .flight }) {
            connect(p)
        }
        if peripheral == nil { state = .searching }
        scan(c)
    }

    private func scan(_ c: CBCentralManager) {
        // With duplicates: the name often arrives with a later packet
        c.scanForPeripherals(withServices: [Self.automationIOService, Self.advertisedService],
                             options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    /// If only the configuration access shows up for a while, take that one: the buttons work there too.
    private func startFallback() {
        guard fallback == nil else { return }
        let wait = configFallbackDelay
        fallback = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            self.fallback = nil
            guard self.running, self.peripheral?.state != .connected, let p = self.configPeripheral else { return }
            if let old = self.peripheral { self.central?.cancelPeripheralConnection(old) }
            self.usesConfigAccess = true
            self.connect(p)
        }
    }

    private func connect(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        name = p.name
        state = .connecting
        central?.connect(p)   // no timeout: iOS connects as soon as the remote is back in range
    }

    // MARK: Button values

    private func received(_ value: Data, notified: Bool) {
        if notified, transport != .notification {
            transport = .notification
            pollTimer?.invalidate(); pollTimer = nil
        }
        rawHex = value.map { String(format: "%02X", $0) }.joined(separator: " ")
        if rawHex != lastRaw {
            lastRaw = rawHex
            log.insert(String(format: "%6.0f ms  %@  %@", Date().timeIntervalSince(connectedSince) * 1000, notified ? "N" : "R", rawHex), at: 0)
            if log.count > 12 { log.removeLast() }
        }
        let now = AeroRemoteLayout.pressedIndices(in: value)
        for i in now {
            if let p = pendingRelease.removeValue(forKey: i) { p.cancel(); continue }   // only a flicker
            if !pressed.contains(i) { pressed.insert(i); press(i) }
        }
        for i in pressed.subtracting(now) where pendingRelease[i] == nil {
            let wait = releaseDebounce
            pendingRelease[i] = Task { [weak self] in
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self else { return }
                self.pendingRelease[i] = nil
                self.pressed.remove(i)
                self.release(i)
            }
        }
    }

    private func press(_ i: Int) {
        onButton?(i, .press)
        let repeats = shouldRepeat?(i) ?? false
        let (delay, interval, long) = (repeatDelay, repeatInterval, longPressTime)
        holdTasks[i] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            var held = delay
            while !Task.isCancelled {
                if repeats { self?.onButton?(i, .repeat) }
                try? await Task.sleep(for: .seconds(interval))
                held += interval
                if held >= long, self?.longPressed.contains(i) == false {
                    self?.longPressed.insert(i)
                    self?.onButton?(i, .long)
                }
            }
        }
    }

    private func release(_ i: Int) {
        holdTasks[i]?.cancel(); holdTasks[i] = nil
        longPressed.remove(i)
    }

    private func releaseAll() {
        for p in pendingRelease.values { p.cancel() }
        pendingRelease = [:]
        for i in pressed { release(i) }
        pressed = []
    }

    /// Read every 40 ms until the first notification arrives. After 2 s without one, polling is the transport.
    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let p = self.peripheral, let c = self.buttons, p.state == .connected, self.openReads < 2 else { return }
                self.openReads += 1
                p.readValue(for: c)
            }
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.transport == nil, self.pollTimer != nil else { return }
            self.transport = .polling
        }
    }
}

extension AeroRemote: CBCentralManagerDelegate {
    nonisolated public func centralManagerDidUpdateState(_ c: CBCentralManager) {
        MainActor.assumeIsolated {
            if c.state == .poweredOn { search() } else if running { state = .bluetoothUnavailable }
        }
    }

    nonisolated public func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        MainActor.assumeIsolated {
            guard running, peripheral?.state != .connected else { return }
            let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? p.name
            switch Self.access(forName: advertisedName) {
            case .flight:
                guard peripheral?.identifier != p.identifier else { return }   // already connecting
                if let old = peripheral { c.cancelPeripheralConnection(old) }
                fallback?.cancel(); fallback = nil
                usesConfigAccess = false
                connect(p)
                name = advertisedName
            case .config:
                configPeripheral = p
                if !usesConfigAccess { startFallback() }
            case .other:
                break
            }
        }
    }

    nonisolated public func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        MainActor.assumeIsolated {
            guard p.identifier == peripheral?.identifier else { c.cancelPeripheralConnection(p); return }
            fallback?.cancel(); fallback = nil
            state = .connected
            connectedID = p.identifier
            name = p.name ?? name
            connectedSince = Date(); log = []; lastRaw = ""
            onConnectionChange?(true)
            if !storageKey.isEmpty, !usesConfigAccess { UserDefaults.standard.set(p.identifier.uuidString, forKey: storageKey) }
            c.stopScan()
            p.discoverServices([Self.automationIOService, Self.batteryService])
        }
    }

    nonisolated public func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            if connectedID == p.identifier {
                connectedID = nil
                pollTimer?.invalidate(); pollTimer = nil
                buttons = nil; transport = nil; openReads = 0
                releaseAll()
                onConnectionChange?(false)
            }
            guard running, p.identifier == peripheral?.identifier else { return }   // else: an access we dropped
            if usesConfigAccess {   // look for the flight access first again
                usesConfigAccess = false
                peripheral = nil; configPeripheral = nil
                search()
                return
            }
            state = .connecting
            scan(c)
            c.connect(p)   // right away: the AeroRemote switches itself off after about 60 s without a connection
        }
    }

    nonisolated public func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if running, p.identifier == peripheral?.identifier { c.connect(p) } }
    }
}

extension AeroRemote: CBPeripheralDelegate {
    nonisolated public func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            for s in p.services ?? [] {
                p.discoverCharacteristics(s.uuid == Self.automationIOService ? [Self.digitalCharacteristic] : [Self.batteryLevelCharacteristic], for: s)
            }
        }
    }

    nonisolated public func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for c in s.characteristics ?? [] {
                if c.uuid == Self.digitalCharacteristic {
                    buttons = c
                    p.setNotifyValue(true, for: c)
                    openReads += 1
                    p.readValue(for: c)
                    startPolling()
                } else if c.uuid == Self.batteryLevelCharacteristic {
                    p.readValue(for: c)
                    p.setNotifyValue(true, for: c)
                }
            }
        }
    }

    nonisolated public func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            let wasRead = c.uuid == Self.digitalCharacteristic && openReads > 0
            if wasRead { openReads -= 1 }
            if let e = error as? CBATTError, e.code == .insufficientAuthentication || e.code == .insufficientEncryption {
                pairingRequested = true
            }
            guard error == nil, let d = c.value else { return }
            if wasRead, transport == .notification { return }   // stale read reply; notifications are newer
            if c.uuid == Self.digitalCharacteristic {
                received(d, notified: !wasRead)
            } else if c.uuid == Self.batteryLevelCharacteristic, let b = d.first {
                battery = Int(b)
            }
        }
    }
}
