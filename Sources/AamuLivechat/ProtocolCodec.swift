import Foundation

enum ProtocolCodec {
    static func envelope(
        command: String,
        session: Session,
        configuration: LivechatConfiguration,
        username: String?,
        userEmail: String?,
        chatId: String? = nil,
        fields: [String: Any] = [:]
    ) throws -> String {
        var object = fields
        object["c"] = command
        object["userid"] = session.userId
        object["chatid"] = chatId ?? session.chatId
        object["host"] = configuration.host
        object["pid"] = configuration.pid
        if let username { object["username"] = username }
        if let userEmail { object["useremail"] = userEmail }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        guard let value = String(data: data, encoding: .utf8) else {
            throw LivechatClientError.invalidInput("Message is not UTF-8")
        }
        return value
    }

    static func parse(_ text: String) throws -> [String: Any] {
        guard let data = text.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LivechatClientError.invalidServerMessage("Expected a JSON object")
        }
        return object
    }

    static func message(_ object: [String: Any]) -> ChatMessage {
        let known = Set(["c", "id", "chatid", "msg", "html", "admin", "adminName", "adminAvatar", "avatar", "ai"])
        return ChatMessage(
            id: stringId(object["id"]) ?? "",
            chatId: object["chatid"] as? String,
            text: object["msg"] as? String,
            html: object["html"] as? String,
            admin: object["admin"] as? Bool ?? false,
            adminName: object["adminName"] as? String,
            adminAvatar: object["adminAvatar"] as? String,
            avatar: object["avatar"] as? String,
            ai: object["ai"] as? Bool ?? false,
            additionalData: object.filter { !known.contains($0.key) }
        )
    }

    private static func stringId(_ value: Any?) -> String? {
        switch value {
        case let value as String: return value
        case let value as NSNumber: return value.stringValue
        default: return nil
        }
    }
}
