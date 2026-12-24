#if canImport(SwiftUI)
import SwiftUI

/// Ready-made test screen: connection state, battery, both joysticks lighting up live, raw values.
/// Drop it into any app to check a remote: `AeroRemoteTestView(remote: remote)`.
public struct AeroRemoteTestView: View {
    private let remote: AeroRemote

    public init(remote: AeroRemote) { self.remote = remote }

    public var body: some View {
        List {
            Section("Connection") {
                LabeledContent("State", value: remote.state.rawValue)
                LabeledContent("Name", value: remote.name ?? "–")
                LabeledContent("Battery", value: remote.battery.map { "\($0) %" } ?? "–")
                LabeledContent("Transport", value: remote.transport?.rawValue ?? "–")
                if remote.usesConfigAccess { Text("Configuration access only: switches off after about 5 minutes").foregroundStyle(.orange) }
                if remote.pairingRequested { Text("iOS asks for pairing").foregroundStyle(.orange) }
            }
            Section("Buttons") {
                HStack(spacing: 32) {
                    ForEach(Joystick.allCases, id: \.self) { joystick(for: $0) }
                }
                .frame(maxWidth: .infinity)
                LabeledContent("Raw", value: remote.rawHex.isEmpty ? "–" : remote.rawHex).monospaced()
            }
            Section("Recent raw values") {
                ForEach(Array(remote.log.enumerated()), id: \.offset) { Text($0.element).monospaced().font(.caption) }
            }
        }
    }

    private func isDown(_ button: RemoteButton) -> Bool {
        remote.pressed.contains { AeroRemoteLayout.aeroRemoteButton(forIndex: $0) == button }
    }

    private func joystick(for j: Joystick) -> some View {
        let spot: [(Direction, CGFloat, CGFloat)] = [(.up, 0, -34), (.down, 0, 34), (.left, -34, 0), (.right, 34, 0), (.press, 0, 0)]
        return VStack {
            ZStack {
                Circle().stroke(.secondary, lineWidth: 2).frame(width: 104, height: 104)
                ForEach(spot, id: \.0) { d, x, y in
                    Circle().fill(isDown(RemoteButton(j, d)) ? Color.green : Color.secondary.opacity(0.2))
                        .frame(width: 26, height: 26).offset(x: x, y: y)
                }
            }
            Text(j == .upper ? "Upper" : "Lower").font(.caption)
        }
    }
}
#endif
