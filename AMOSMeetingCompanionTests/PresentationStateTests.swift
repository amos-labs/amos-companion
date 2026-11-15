import XCTest
@testable import AMOSMeetingCompanion

final class PresentationStateTests: XCTestCase {
    private func payload(id: String = UUID().uuidString, block: String = "markdown") -> [String: JSONValue] {
        ["display_id": .string(id), "block": .string(block), "title": .string("Sales update"), "text": .string("The current summary.")]
    }
    func testActualBackendCardAndDecisionContract() {
        var state = PresentationState()
        state.receive(type: "display.present", payload: payload())
        XCTAssertEqual(state.card?.title, "Sales update")
        XCTAssertEqual(state.card?.text, "The current summary.")
        state.receive(type: "display.present", payload: payload(block: "decision"))
        XCTAssertEqual(state.card?.block, .decision)
    }
    func testStaleClearDoesNotRemoveNewCard() {
        let oldID = UUID().uuidString, currentID = UUID().uuidString
        var state = PresentationState()
        state.receive(type: "display.present", payload: payload(id: oldID))
        state.receive(type: "display.present", payload: payload(id: currentID))
        state.receive(type: "display.clear", payload: ["display_id": .string(oldID)])
        XCTAssertEqual(state.card?.id, currentID)
        state.receive(type: "display.clear", payload: ["display_id": .string(currentID)])
        XCTAssertNil(state.card)
    }
    func testNullClearAndLocalHideRemoveCard() {
        var state = PresentationState()
        state.receive(type: "display.present", payload: payload())
        state.receive(type: "display.clear", payload: ["display_id": .null])
        XCTAssertNil(state.card)
        state.receive(type: "display.present", payload: payload())
        state.hide()
        XCTAssertNil(state.card)
    }
    func testUnsupportedOrMalformedContentCannotCreateCard() {
        var state = PresentationState()
        state.receive(type: "display.present", payload: payload(block: "remote_html"))
        XCTAssertNil(state.card)
        state.receive(type: "display.present", payload: payload(id: "invalid"))
        XCTAssertNil(state.card)
        var oversized = payload()
        oversized["text"] = .string(String(repeating: "a", count: 24 * 1024 + 1))
        state.receive(type: "display.present", payload: oversized)
        XCTAssertNil(state.card)
    }
}
