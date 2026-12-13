import Foundation
import Testing
@testable import HermesHQNative

@Suite("OpenClaw desktop observer")
@MainActor
struct OpenClawDesktopDisplayTests {
    @Test("Observer tokens stay under the configured gateway path, port and transport")
    func gatewayOrigin() throws {
        let base = try #require(URL(string: "https://gateway.example:8443/hq/"))
        let path = "/desktop/observe?token=example%2Bvalue"
        let observer = OpenClawDesktopDisplay.observerURL(base: base, path: path)
        #expect(observer?.absoluteString == "wss://gateway.example:8443/hq/desktop/observe?token=example%2Bvalue")

        for invalid in [
            "/desktop/observe", "/desktop/observe?token=", "/desktop/observe?token=a&token=b",
            "/desktop/observe?token=a&extra=b", "/desktop/observe?token=a#fragment",
            "/desktop/observe?other=a", "/desktop/audio?token=a", "/desktop/../desktop/observe?token=a",
            "//other.example/desktop/observe?token=a", "ws://gateway.example:8443/desktop/observe?token=a",
            "wss://other.example/desktop/observe?token=a",
        ] {
            #expect(OpenClawDesktopDisplay.observerURL(base: base, path: invalid) == nil)
        }
    }

    @Test("The first picture enables only granted controls and disconnect clears the picture", arguments: [false, true])
    func displayAndRelease(control: Bool) async throws {
        let socket = FakeScreenSocket()
        let display = OpenClawDesktopDisplay(socket: socket, control: control) { _ in
            Issue.record("Intentional disconnect should not show an error")
        }
        defer { display.stop() }
        let keys = ScreenKeys.text("A")
        display.send(keys)
        socket.push(RFBBuild.preamble(width: 64, height: 48))
        socket.push(RFBBuild.update([RFBBuild.tightFill(0, 0, 64, 48, r: 10, g: 20, b: 30)]))
        try #require(await screenWait { display.ready })
        #expect(display.stage.hasPicture)
        #expect(display.stage.control == control)
        #expect(socket.inputs.isEmpty)
        display.send(keys)
        display.stage.onPointer?(1, 12, 24)
        display.cover()
        display.send(keys)
        display.stop()
        try #require(await screenWait { socket.closes == [true] })
        #expect(!display.ready)
        #expect(!display.stage.hasPicture)
        #expect(display.stage.covered)
        #expect(!display.stage.control)
        let pointer = [RFBMessage.pointer(mask: 1, x: 12, y: 24), RFBMessage.pointer(mask: 0, x: 12, y: 24)]
        #expect(socket.inputs == (control ? keys + pointer : []))
    }

    @Test("A stream requiring a separate VNC login never enables input")
    func unsupportedLogin() async throws {
        let socket = FakeScreenSocket()
        var message: String?
        let display = OpenClawDesktopDisplay(socket: socket, control: true) { message = $0 }
        socket.push(Data("RFB 003.008\n".utf8) + Data([1, 2]))
        try #require(await screenWait { message != nil })
        #expect(message?.contains("VNC") == true)
        #expect(!display.ready)
        #expect(!display.stage.control)
        #expect(socket.inputs.isEmpty)
    }
}
