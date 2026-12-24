import Testing
@testable import AeroRemoteKit

@Suite struct AccessTests {
    @Test func flightAppsUseAIOS() {
        #expect(AeroRemote.access(forName: "AeroRemote_AIOS_1234") == .flight)
        #expect(AeroRemote.access(forName: "AeroRemote_Config_1234") == .config)
    }

    @Test func otherAccessesAreIgnored() {
        #expect(AeroRemote.access(forName: "AeroRemote_XCTrack_1234") == .other)
        #expect(AeroRemote.access(forName: "AeroRemote_SkyTrackPro_1234") == .other)
        #expect(AeroRemote.access(forName: "AeroRemote_HID_1234") == .other)
        #expect(AeroRemote.access(forName: nil) == .other)
    }

    @Test func otherMakersAreAccepted() {
        #expect(AeroRemote.access(forName: "RC4") == .flight)
    }
}
