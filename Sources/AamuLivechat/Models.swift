import Foundation

public enum LivechatStatus: String, Sendable {
    case chatPreview = "chat_preview"
    case chatWaiting = "chat_waiting"
    case chatActive = "chat_active"
    case chatEnded = "chat_ended"
    case emailing
    case emailingSending = "emailing_email_sending"
    case emailingSent = "emailing_email_sent"
    case emailingFailed = "emailing_email_failed"
}

public enum LivechatConnectionState: Sendable {
    case disconnected
    case connecting
    case connected
}

public struct LivechatState: Sendable {
    public var connection: LivechatConnectionState = .disconnected
    public var status: LivechatStatus?
    public var chatAvailable = false
    public var humanAvailable = false
    public var waitingInLineCount = 0
    public var aiThinking = false
    public var aiLivechatEnabled = false
    public var aiName: String?
    public var aiAvatar: String?
    public var aiWelcomeMessage: String?
    public var vocabulary: [String: String] = [:]

    public init() {}
}

public struct ChatMessage: @unchecked Sendable {
    public let id: String
    public let chatId: String?
    public let text: String?
    public let html: String?
    public let admin: Bool
    public let adminName: String?
    public let adminAvatar: String?
    public let avatar: String?
    public let ai: Bool
    public let additionalData: [String: Any]
}

public struct UploadUrls: @unchecked Sendable, Equatable {
    public let publicUrl: URL
    public let signedUrl: URL
}

public enum LivechatEvent: @unchecked Sendable {
    case stateChanged(LivechatState)
    case message(ChatMessage, acknowledgement: Bool)
    case messageHistory([ChatMessage])
    case emailRequested(message: String)
    case emailSent
    case emailFailed(Error?)
    case protocolError(description: String, cause: Error?)
    case unknownCommand(command: String, payload: [String: Any])
}

public struct LivechatConfiguration: @unchecked Sendable {
    public let host: String
    public let pid: String
    public let webSocketURL: URL
    public let emailFallbackURL: URL
    public let heartbeatInterval: TimeInterval
    public let heartbeatTimeout: TimeInterval
    public let reconnectDelay: TimeInterval
    public let initialFallbackDelay: TimeInterval

    public init(
        host: String,
        pid: String,
        webSocketURL: URL? = nil,
        emailFallbackURL: URL = URL(string: "https://st.aamu.app/api/livechat/email")!,
        heartbeatInterval: TimeInterval = 10,
        heartbeatTimeout: TimeInterval = 12,
        reconnectDelay: TimeInterval = 5,
        initialFallbackDelay: TimeInterval = 3.5
    ) throws {
        guard !host.isEmpty,
              host.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil else {
            throw LivechatConfigurationError.invalidHost
        }
        guard !pid.isEmpty else { throw LivechatConfigurationError.emptyPid }
        guard let socketURL = webSocketURL ?? URL(string: "wss://\(host).aamu.app/ws2"),
              socketURL.scheme == "wss" else { throw LivechatConfigurationError.insecureWebSocketURL }
        guard emailFallbackURL.scheme == "https" else { throw LivechatConfigurationError.insecureEmailURL }
        self.host = host
        self.pid = pid
        self.webSocketURL = socketURL
        self.emailFallbackURL = emailFallbackURL
        self.heartbeatInterval = heartbeatInterval
        self.heartbeatTimeout = heartbeatTimeout
        self.reconnectDelay = reconnectDelay
        self.initialFallbackDelay = initialFallbackDelay
    }
}

public enum LivechatConfigurationError: Error {
    case invalidHost
    case emptyPid
    case insecureWebSocketURL
    case insecureEmailURL
}

public enum LivechatClientError: Error {
    case disconnected
    case invalidInput(String)
    case invalidServerMessage(String)
    case uploadRequestAlreadyPending
    case httpStatus(Int)
}
