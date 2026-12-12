import Foundation
import Testing
@testable import AeroRemoteKit

@Suite struct LayoutTests {
    @Test func nothingPressed() {
        #expect(AeroRemoteLayout.pressedIndices(in: Data([0x00, 0x00, 0x00])).isEmpty)
    }

    @Test func twoBitsPerButtonFromLowestBit() {
        // byte 0: field 0 (bits 0–1) and field 2 (bits 4–5); byte 1: field 4+3 = 7 (bits 6–7)
        #expect(AeroRemoteLayout.pressedIndices(in: Data([0b0001_0001, 0b0100_0000])) == [0, 2, 7])
    }

    @Test func anyNonZeroFieldCounts() {
        #expect(AeroRemoteLayout.pressedIndices(in: Data([0b0000_0010])) == [0])
        #expect(AeroRemoteLayout.pressedIndices(in: Data([0b0000_0011])) == [0])
    }

    @Test func lastFieldInThirdByte() {
        // field 9 = byte 2, bits 2–3
        #expect(AeroRemoteLayout.pressedIndices(in: Data([0, 0, 0b0000_0100])) == [9])
    }

    @Test func aeroRemoteOrderIsUpRightDownLeftPress() {
        #expect(AeroRemoteLayout.aeroRemoteButton(forIndex: 0) == RemoteButton(.upper, .up))
        #expect(AeroRemoteLayout.aeroRemoteButton(forIndex: 1) == RemoteButton(.upper, .right))
        #expect(AeroRemoteLayout.aeroRemoteButton(forIndex: 2) == RemoteButton(.upper, .down))
        #expect(AeroRemoteLayout.aeroRemoteButton(forIndex: 3) == RemoteButton(.upper, .left))
        #expect(AeroRemoteLayout.aeroRemoteButton(forIndex: 4) == RemoteButton(.upper, .press))
        #expect(AeroRemoteLayout.aeroRemoteButton(forIndex: 6) == RemoteButton(.lower, .right))
        #expect(AeroRemoteLayout.aeroRemoteButton(forIndex: 9) == RemoteButton(.lower, .press))
        #expect(AeroRemoteLayout.aeroRemoteButton(forIndex: 10) == nil)
    }

    @Test func layoutCoversEveryControlOnce() {
        #expect(Set(AeroRemoteLayout.aeroRemote).count == 10)
    }

    /// Same mapping VarioPad uses (Einstellungen.aeroRemoteZuordnung: field index → VarioPad slot,
    /// slots 0–4 upper up/down/left/right/press, 5–9 lower).
    @Test func matchesVarioPadMapping() {
        let varioPad = [0, 3, 1, 2, 4, 5, 8, 6, 7, 9]
        for (index, slot) in varioPad.enumerated() {
            let b = AeroRemoteLayout.aeroRemote[index]
            #expect(b.joystick.rawValue * 5 + b.direction.rawValue == slot)
        }
    }
}
