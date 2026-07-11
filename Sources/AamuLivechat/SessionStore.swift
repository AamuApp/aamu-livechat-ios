import Foundation

public protocol LivechatSessionStoring: AnyObject {
    var userId: String? { get set }
    var chatId: String? { get set }
}

public final class UserDefaultsSessionStore: LivechatSessionStoring {
    private let defaults: UserDefaults
    private let prefix: String

    public init(defaults: UserDefaults = .standard, prefix: String = "aamu.livechat") {
        self.defaults = defaults
        self.prefix = prefix
    }

    public var userId: String? {
        get { defaults.string(forKey: "\(prefix).userid") }
        set { defaults.set(newValue, forKey: "\(prefix).userid") }
    }

    public var chatId: String? {
        get { defaults.string(forKey: "\(prefix).chatid") }
        set { defaults.set(newValue, forKey: "\(prefix).chatid") }
    }
}

final class Session {
    private let store: LivechatSessionStoring
    let userId: String
    private(set) var chatId: String

    init(store: LivechatSessionStoring) {
        self.store = store
        let userId = store.userId.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
        let chatId = store.chatId.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
        self.userId = userId
        self.chatId = chatId
        store.userId = userId
        store.chatId = chatId
    }

    @discardableResult
    func rotateChatId() -> String {
        let value = UUID().uuidString
        chatId = value
        store.chatId = value
        return value
    }
}
