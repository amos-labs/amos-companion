import XCTest
@testable import AMOSMeetingCompanion

final class ContinuityStoreTests: XCTestCase {
    private func directory() -> URL { URL.temporaryDirectory.appending(path:"ContinuityTest-"+UUID().uuidString) }
    func testPagesAndCursorCommitTogetherAndDoNotRequireContiguousCrossStreamSequences() throws {
        let f = ContinuityFixture(), directory = directory(); defer { try? FileManager.default.removeItem(at:directory) }
        let store = try ContinuityStore(directory:directory)
        let first = f.event()
        try store.apply(.init(more:false,events:[.init(seq:3,event:first),.init(seq:9,event:f.event(text:"A later turn"))]),scope:f.scope)
        XCTAssertEqual(try store.cursor(f.scope),9)
        XCTAssertEqual(try store.rows(f.scope).count,2)
        let wrong = f.event(conversation:UUID())
        XCTAssertThrowsError(try store.apply(.init(more:false,events:[.init(seq:10,event:f.event(text:"Must roll back")),.init(seq:11,event:wrong)]),scope:f.scope))
        XCTAssertEqual(try store.cursor(f.scope),9)
        XCTAssertTrue(try store.search("Must roll back",scope:f.scope).isEmpty)
        XCTAssertThrowsError(try store.apply(.init(more:true,events:[]),scope:f.scope))
    }
    func testForgetPurgesTextAndSearchAndCannotBeResurrectedByAStaleReplay() throws {
        let f = ContinuityFixture(), directory = directory(); defer { try? FileManager.default.removeItem(at:directory) }
        let store = try ContinuityStore(directory:directory)
        let secret = "unique confidential badger Friday draft"
        let original = f.event(text:secret)
        try store.apply(.init(more:false,events:[.init(seq:1,event:original)]),scope:f.scope)
        XCTAssertEqual(try store.search("confidential",scope:f.scope).count,1)
        try store.forget(original,scope:f.scope,device:f.device)
        XCTAssertTrue(try store.rows(f.scope).isEmpty)
        XCTAssertTrue(try store.search("confidential",scope:f.scope).isEmpty)
        let pending = try store.pending(f.scope)
        XCTAssertEqual(pending.count,1)
        let firstBytes = pending[0].1
        XCTAssertEqual(try store.pending(f.scope)[0].1,firstBytes)
        let ownEcho = try JSONDecoder().decode(ContinuityEvent.self,from:firstBytes)
        XCTAssertFalse(try store.apply(.init(more:false,events:[.init(seq:2,event:ownEcho)]),scope:f.scope),"Echo of a local deletion must not interrupt a later unrelated reply")
        // A late original row with a newer transport sequence cannot undo the local tombstone.
        try store.apply(.init(more:false,events:[.init(seq:3,event:original)]),scope:f.scope)
        XCTAssertTrue(try store.rows(f.scope).isEmpty)
        let raw = try Data(contentsOf:directory.appending(path:"history.sqlite"))
        XCTAssertNil(raw.range(of:Data(secret.utf8)),"Forgotten plaintext must not remain in the database or FTS content")
    }
    func testRemoteTombstoneBeforeItsTargetAndForgottenHistoricalRowsAreTextless() throws {
        let f = ContinuityFixture(), directory = directory(); defer { try? FileManager.default.removeItem(at:directory) }
        let store = try ContinuityStore(directory:directory)
        let target = f.event(text:"Never resurrect this")
        let forget = f.event(text:"",kind:"forget",target:target.id)
        try store.apply(.init(more:false,events:[.init(seq:1,event:forget),.init(seq:2,event:target)]),scope:f.scope)
        XCTAssertTrue(try store.rows(f.scope).isEmpty)
        XCTAssertTrue(try store.search("resurrect",scope:f.scope).isEmpty)
        let payload = f.page([.init(seq:3,event:f.event(text:nil,kind:"forgotten"))])
        let page = try JSONDecoder().decode(ContinuityPage.self,from:payload)
        try store.apply(page,scope:f.scope)
        XCTAssertEqual(try store.cursor(f.scope),3)
    }
    func testAmendmentsStayChronologicalAndSearchFindsNewWordingUntilAmendmentIsForgotten() throws {
        let f = ContinuityFixture(), directory = directory(); defer { try? FileManager.default.removeItem(at:directory) }
        let store = try ContinuityStore(directory:directory)
        let friday = f.event(text:"Friday deadline")
        var assistant = f.event(text:"Partial answer",kind:"assistant"); assistant.turn_id = "same-turn"
        let tuesday = f.event(text:"Tuesday deadline",supersedes:friday.id)
        var revised = f.event(text:"Complete revised answer",kind:"assistant",supersedes:assistant.id); revised.turn_id = "same-turn"
        try store.apply(.init(more:false,events:[.init(seq:1,event:friday),.init(seq:2,event:assistant),.init(seq:3,event:tuesday),.init(seq:4,event:revised)]),scope:f.scope)
        XCTAssertEqual(try store.rows(f.scope).map(\.id),[friday.id,tuesday.id,revised.id])
        XCTAssertEqual(try store.search("Friday",scope:f.scope).map(\.id),[tuesday.id])
        try store.forget(tuesday,scope:f.scope,device:f.device)
        XCTAssertEqual(try store.search("Friday",scope:f.scope).map(\.id),[friday.id])
        try store.clearContext(f.scope)
        XCTAssertEqual(try store.clearCursor(f.scope),4)
        XCTAssertEqual(try store.rows(f.scope).map(\.id),[friday.id,revised.id],"Clear Context keeps history")
    }
    func testAllLocalDataAndDraftsAreScopedByOriginCompanyUserAndConversation() throws {
        let f = ContinuityFixture(), directory = directory(); defer { try? FileManager.default.removeItem(at:directory) }
        let store = try ContinuityStore(directory:directory)
        let row = f.event(text:"Company-only words")
        try store.apply(.init(more:false,events:[.init(seq:8,event:row)]),scope:f.scope)
        try store.saveDraft("Company-only draft",scope:f.scope)
        let scopes: [ContinuityScope] = [
            .init(origin:"https://another.test.invalid",tenant:f.tenant,user:f.user,conversation:f.company),
            .init(origin:f.url.absoluteString,tenant:UUID(),user:f.user,conversation:f.company),
            .init(origin:f.url.absoluteString,tenant:f.tenant,user:UUID(),conversation:f.company),
            .init(origin:f.url.absoluteString,tenant:f.tenant,user:f.user,conversation:f.personal)]
        for other in scopes {
            XCTAssertTrue(try store.rows(other).isEmpty); XCTAssertTrue(try store.search("Company",scope:other).isEmpty)
            XCTAssertEqual(try store.cursor(other),0); XCTAssertEqual(try store.draft(other),""); XCTAssertTrue(try store.pending(other).isEmpty)
        }
        XCTAssertEqual(try store.draft(f.scope),"Company-only draft")
        XCTAssertThrowsError(try store.forget(row,scope:scopes.last!,device:f.device))
    }
    func testMultiWordAndPrefixSearchMatchesSharedAndLocalMessages() throws {
        let f = ContinuityFixture(), directory = directory(); defer { try? FileManager.default.removeItem(at:directory) }
        let store = try ContinuityStore(directory:directory)
        let handoff = f.event(text:"Keep the handoff draft for Tuesday deadline.")
        let budget = f.event(text:"Quarterly revenue forecast and margin review.",kind:"assistant")
        try store.apply(.init(more:false,events:[.init(seq:1,event:handoff),.init(seq:2,event:budget)]),scope:f.scope)
        XCTAssertEqual(try store.search("Tuesday handoff",scope:f.scope).map(\.id),[handoff.id])
        XCTAssertEqual(try store.search("Tues deadl",scope:f.scope).map(\.id),[handoff.id])
        XCTAssertEqual(try store.search("\"forecast\" — margin!",scope:f.scope).map(\.id),[budget.id])
        XCTAssertTrue(try store.search("Tuesday margin",scope:f.scope).isEmpty)

        var state = ConversationState()
        state.messages = [
            .init(id:"m1",role:"user",text:"Prepare the Tuesday handoff summary.",status:"sent"),
            .init(id:"m2",role:"assistant",text:"Quarterly revenue forecast is ready.",status:"completed")
        ]
        XCTAssertEqual(state.search("handoff tues").map(\.id),["m1"])
        XCTAssertEqual(state.search("REVENUE fore").map(\.id),["m2"])
        XCTAssertTrue(state.search("Tuesday revenue").isEmpty)
        XCTAssertTrue(state.search("   ").isEmpty)
    }
}
