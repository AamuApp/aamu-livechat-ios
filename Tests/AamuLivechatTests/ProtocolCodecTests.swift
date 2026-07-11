import XCTest
@testable import AamuLivechat

final class ProtocolCodecTests: XCTestCase {
    private final class MemoryStore: LivechatSessionStoring {
        var userId: String?
        var chatId: String?
    }

    func testEnvelopeContainsRequiredProtocolFields() throws {
        let session = Session(store: MemoryStore())
        let configuration = try LivechatConfiguration(host: "tenant", pid: "widget")
        let text = try ProtocolCodec.envelope(
            command: "msg",
            session: session,
            configuration: configuration,
            username: "Ada",
            userEmail: "ada@example.com",
            fields: ["id": "m-1", "msg": "Hei"]
        )
        let value = try ProtocolCodec.parse(text)
        XCTAssertEqual(value["c"] as? String, "msg")
        XCTAssertEqual(value["userid"] as? String, session.userId)
        XCTAssertEqual(value["chatid"] as? String, session.chatId)
        XCTAssertEqual(value["host"] as? String, "tenant")
        XCTAssertEqual(value["pid"] as? String, "widget")
    }

    func testParserPreservesUnknownFields() throws {
        let value = try ProtocolCodec.parse(#"{"c":"get_agent","admin_available":true,"future":42}"#)
        XCTAssertEqual(value["admin_available"] as? Bool, true)
        XCTAssertNotNil(value["future"])
    }

    func testMessageAcceptsNumericIdAndPreservesAdditionalData() throws {
        let value = try ProtocolCodec.parse(
            #"{"c":"msg","id":123,"chatid":"chat","msg":"Hei","admin":true,"future":"value"}"#
        )
        let message = ProtocolCodec.message(value)
        XCTAssertEqual(message.id, "123")
        XCTAssertEqual(message.text, "Hei")
        XCTAssertEqual(message.additionalData["future"] as? String, "value")
    }

    func testSessionRotationPersistsNewChatId() {
        let store = MemoryStore()
        let session = Session(store: store)
        let old = session.chatId
        let new = session.rotateChatId()
        XCTAssertNotEqual(old, new)
        XCTAssertEqual(store.chatId, new)
    }

    func testUnsafeHostIsRejected() {
        XCTAssertThrowsError(try LivechatConfiguration(host: "tenant/path", pid: "widget"))
    }
}
