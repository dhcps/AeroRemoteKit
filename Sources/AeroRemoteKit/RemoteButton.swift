import Foundation

/// One of the two joysticks on the AeroRemote.
public enum Joystick: Int, Sendable, CaseIterable {
    case upper = 0, lower = 1
}

/// A joystick direction, or pressing the joystick down.
public enum Direction: Int, Sendable, CaseIterable {
    case up, down, left, right, press
}

/// A physical control on the remote: joystick plus direction.
public struct RemoteButton: Hashable, Sendable, CustomStringConvertible {
    public var joystick: Joystick
    public var direction: Direction

    public init(_ joystick: Joystick, _ direction: Direction) {
        self.joystick = joystick
        self.direction = direction
    }

    public var description: String { "\(joystick) \(direction)" }
}

/// How a button event was triggered.
public enum PressKind: Sendable {
    /// The button went down.
    case press
    /// Held: fires every 0.15 s after the first 0.4 s, only if `shouldRepeat` allows it.
    case `repeat`
    /// Held for 0.6 s. Fires once per hold.
    case long
}

/// Decoding of the Automation IO "Digital" characteristic (0x2A56).
public enum AeroRemoteLayout {
    /// Buttons that are down in a 0x2A56 value.
    /// Each button is a 2-bit field, starting at the lowest bit of the first byte.
    /// The returned numbers are the field index (0 = bits 0–1 of byte 0, 4 = bits 0–1 of byte 1, …).
    /// Any non-zero field counts as pressed (the AeroRemote sends 01).
    public static func pressedIndices(in value: Data) -> Set<Int> {
        var result: Set<Int> = []
        for (byteIndex, byte) in value.enumerated() {
            for k in 0..<4 where (byte >> (k * 2)) & 0b11 != 0 {
                result.insert(byteIndex * 4 + k)
            }
        }
        return result
    }

    /// Which control each 2-bit field is on the Aufwind AeroRemote, measured on a real unit (December 2026).
    /// Per joystick the fields are in the order up, right, down, left, press.
    public static let aeroRemote: [RemoteButton] = [
        RemoteButton(.upper, .up), RemoteButton(.upper, .right), RemoteButton(.upper, .down),
        RemoteButton(.upper, .left), RemoteButton(.upper, .press),
        RemoteButton(.lower, .up), RemoteButton(.lower, .right), RemoteButton(.lower, .down),
        RemoteButton(.lower, .left), RemoteButton(.lower, .press),
    ]

    /// The control for a field index on the AeroRemote, or nil for an unknown field.
    /// Other remotes that use the same standard (for example FlyBeeper RC4) may order the fields differently.
    public static func aeroRemoteButton(forIndex index: Int) -> RemoteButton? {
        aeroRemote.indices.contains(index) ? aeroRemote[index] : nil
    }
}
