@testable import Clio
import WebKit
import XCTest

@MainActor
final class InlineWidgetControlTests: XCTestCase {
    func testLiveControlsFollowTheSavedReplyAndStayWithTheirOwnFigure() {
        let book = InlineWidgetControlBook()
        let live = book.controls(for: "streaming-4", position: "list.0", source: 23)
        live.receive(#"[{"key":0,"kind":"range","value":80}]"#)

        book.commit(generation: 4, to: "saved")

        XCTAssertTrue(book.controls(for: "saved", position: "list.0", source: 23) === live)
        XCTAssertEqual(live.values.map(\.value), [80])
        XCTAssertTrue(book.controls(for: "saved", position: "list.1", source: 23).values.isEmpty)
        XCTAssertTrue(book.controls(for: "saved", position: "list.0", source: 24).values.isEmpty)
        XCTAssertTrue(book.controls(for: "another", position: "list.0", source: 23).values.isEmpty)
        XCTAssertTrue(book.controls(for: "streaming-4", position: "list.0", source: 23).values.isEmpty)
    }

    func testUnsupportedOrOverlargeSnapshotsKeepTheLastValidControls() {
        let state = InlineWidgetControlState()
        state.receive(#"[{"key":0,"kind":"checkbox","value":1}]"#)
        let valid = state.values
        XCTAssertEqual(valid.count, 1)
        for malformed in [
            #"[{"key":0,"kind":"text","value":123}]"#,
            #"[{"key":0,"kind":"checkbox","value":2}]"#,
            #"[{"key":0,"kind":"select","value":1.5}]"#,
            #"[{"key":0,"kind":"radio","value":1},{"key":0,"kind":"radio","value":0}]"#,
            String(repeating: " ", count: 4096) + "[]",
        ] {
            state.receive(malformed)
            XCTAssertEqual(state.values, valid)
        }
    }

    func testRestoringSliderInSandboxUpdatesTheWidgetThroughItsInputEvent() async {
        let restored = expectation(description: "The widget received its restored slider value")
        let receiver = RestoredSliderReceiver(onValue: { value in
            if value == 80 { restored.fulfill() }
        })
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(receiver, name: "restoredSlider")
        configuration.userContentController.addUserScript(WKUserScript(
            source: InlineWidgetControl.script(restoring: [.init(key: 0, kind: .range, value: 80)]),
            injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .world(name: "WidgetControlTest")
        ))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 200), configuration: configuration)
        let html = """
        <script>
        window.addEventListener('message', (event) => {
            if (event.source === document.querySelector('iframe').contentWindow) {
                window.webkit.messageHandlers.restoredSlider.postMessage(event.data);
            }
        });
        </script>
        <iframe sandbox="allow-scripts" srcdoc="
        <input type='range' value='50'>
        <script>
        document.querySelector('input').addEventListener('input', (event) => {
            window.parent.postMessage(event.target.valueAsNumber, '*');
        });
        </script>"></iframe>
        """
        web.loadHTMLString(html, baseURL: nil)
        await fulfillment(of: [restored], timeout: 6)
        web.stopLoading()
    }
}

@MainActor
private final class RestoredSliderReceiver: NSObject, WKScriptMessageHandler {
    let onValue: (Int) -> Void

    init(onValue: @escaping (Int) -> Void) { self.onValue = onValue }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let number = message.body as? NSNumber { onValue(number.intValue) }
    }
}
