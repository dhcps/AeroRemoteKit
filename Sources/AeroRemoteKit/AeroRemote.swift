@preconcurrency import CoreBluetooth
import Foundation
import Observation

/// Bluetooth LE remote with buttons on the standard "Automation IO" service, such as the Aufwind AeroRemote
/// (or the FlyBeeper RC4).
///
/// The class only reads: buttons and battery level. Nothing is ever written to the remote except
/// enabling notifications, which is the standard way to subscribe to a characteristic.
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

    /// Service UUID the AeroRemote advertises. Used only to find it while scanning.
    public static let advertisedService = CBUUID(string: "7594FE64-D18B-49EF-90FD-9EDCFAAC5304")
    /// Bluetooth SIG "Automation IO" service and its "Digital" characteristic (the buttons).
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

    // MARK: Private

    @ObservationIgnored private let storageKey: String
    @ObservationIgnored private var connectedSince = Date()
    @ObservationIgnored private var lastRaw = ""
    @ObservationIgnored private var pendingRelease: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var holdTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var buttons: CBCharacteristic?
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private var openReads = 0
    @ObservationIgnored private var running = false

    /// - Parameter storageKey: UserDefaults key under which the last connected remote is remembered,
    ///   so the next start reconnects to it directly. Pass nil to remember nothing.
    public init(storageKey: String? = "AeroRemoteKit.peripheral") {
        self.storageKey = storageKey ?? ""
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
        peripheral = nil; buttons = nil; transport = nil
        releaseAll()
        state = .off
    }

    /// Forget the remembered remote, so the next search takes the first remote it finds.
    public func forgetRemote() {
        if !storageKey.isEmpty { UserDefaults.standard.removeObject(forKey: storageKey) }
    }

    // MARK: Connecting

    private func search() {
        guard running, let c = central, c.state == .poweredOn else { return }
        if !storageKey.isEmpty,
           let id = UserDefaults.standard.string(forKey: storageKey).flatMap(UUID.init(uuidString:)),
           let p = c.retrievePeripherals(withIdentifiers: [id]).first {
            connect(p)
        } else if let p = c.retrieveConnectedPeripherals(withServices: [Self.automationIOService]).first {
            connect(p)
        }
        if peripheral == nil { state = .searching }
        c.scanForPeripherals(withServices: [Self.advertisedService, Self.automationIOService])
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
            guard peripheral == nil else { return }
            c.stopScan()
            connect(p)
        }
    }

    nonisolated public func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        MainActor.assumeIsolated {
            state = .connected
            name = p.name
            connectedSince = Date(); log = []; lastRaw = ""
            onConnectionChange?(true)
            if !storageKey.isEmpty { UserDefaults.standard.set(p.identifier.uuidString, forKey: storageKey) }
            c.stopScan()
            p.discoverServices([Self.automationIOService, Self.batteryService])
        }
    }

    nonisolated public func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            pollTimer?.invalidate(); pollTimer = nil
            buttons = nil; transport = nil; openReads = 0
            releaseAll()
            onConnectionChange?(false)
            guard running else { return }
            state = .connecting
            c.connect(p)   // right away: the AeroRemote switches itself off after about 60 s without a connection
        }
    }

    nonisolated public func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { if running { c.connect(p) } }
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
