import Testing
@testable import AeroRemoteKit

/// Compiles the README example (without starting Bluetooth).
@MainActor @Suite struct ReadmeExampleTests {
    @Test func exampleCompiles() {
        let remote = AeroRemote(storageKey: nil)
        var seen: [String] = []
        remote.shouldRepeat = { index in
            AeroRemoteLayout.aeroRemoteButton(forIndex: index)?.direction != .press
        }
        remote.onButton = { index, kind in
            guard let button = AeroRemoteLayout.aeroRemoteButton(forIndex: index) else { return }
            switch (button.joystick, button.direction, kind) {
            case (.upper, .left, .press): seen.append("Seite zurück")
            case (.upper, .right, .press): seen.append("Seite vor")
            case (.upper, .up, .press), (.upper, .up, .repeat): seen.append("Zoom +")
            case (_, .press, .long): seen.append("lang gedrückt")
            default: break
            }
        }
        remote.onConnectionChange = { _ in }
        remote.onButton?(3, .press)
        remote.onButton?(0, .repeat)
        remote.onButton?(9, .long)
        #expect(seen == ["Seite zurück", "Zoom +", "lang gedrückt"])
        #expect(remote.shouldRepeat?(4) == false && remote.shouldRepeat?(0) == true)
        #expect(remote.state == .off)
    }
}
