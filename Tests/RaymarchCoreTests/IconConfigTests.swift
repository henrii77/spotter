import Testing
@testable import RaymarchCore

@Suite struct IconConfigTests {
    @Test func defaultStyle() throws {
        #expect(Config.standard.icon.style == .launcher)
    }

    @Test func parsesStyle() throws {
        #expect(try Config.parse("[icon]\nstyle = \"Eye_Light\"").icon.style == .eyeLight)
        #expect(try Config.parse("[icon]\nstyle = \"eye_dark\"").icon.style == .eyeDark)
    }

    @Test func ignoresRemovedKeys() throws {
        #expect(try Config.parse("[icon]\nshape = \"circle\"\nbackground = \"#102030\"").icon.style == .launcher)
    }

    @Test func rejectsRemovedStyle() {
        #expect(throws: ConfigError.self) { try Config.parse("[icon]\nstyle = \"trace\"") }
    }

    @Test func eyeRecordingColor() throws {
        #expect(Config.standard.appearance.eyeRecording == (try RGBA(hex: "#66aaff")))
        #expect(Config.standard.appearance.eyeSending == (try RGBA(hex: "#ff3b30")))
        let c = try Config.parse("[appearance]\neye = false\neye_recording = \"\"\neye_sending = \"\"")
        #expect(!c.appearance.eye && c.appearance.eyeRecording == nil && c.appearance.eyeSending == nil)
    }

    @Test func rejectsUnknownStyle() {
        #expect(throws: ConfigError.self) { try Config.parse("[icon]\nstyle = \"blob\"") }
    }
}
