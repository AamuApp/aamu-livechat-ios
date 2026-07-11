import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public final class LivechatClient: NSObject {
    public typealias EventHandler = (LivechatEvent) -> Void

    private let configuration: LivechatConfiguration
    private let sessionState: Session
    private let queue = DispatchQueue(label: "app.aamu.livechat.client")
    private let callbackQueue: DispatchQueue
    private lazy var urlSession = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    private var socket: URLSessionWebSocketTask?
    private var reconnectWork: DispatchWorkItem?
    private var heartbeatWork: DispatchWorkItem?
    private var fallbackWork: DispatchWorkItem?
    private var reconnectEnabled = false
    private var serverContacted = false
    private var lastPong = Date.distantPast
    private var sentMessageIds = Set<String>()
    private var feedbackChatId: String?
    private var uploadCompletion: ((Result<UploadUrls, Error>) -> Void)?

    public private(set) var state = LivechatState()
    public var onEvent: EventHandler?
    public var username: String?
    public var userEmail: String?
    public var userId: String { sessionState.userId }
    public var chatId: String { queue.sync { sessionState.chatId } }

    public init(
        configuration: LivechatConfiguration,
        sessionStore: LivechatSessionStoring,
        callbackQueue: DispatchQueue = .main
    ) {
        self.configuration = configuration
        self.sessionState = Session(store: sessionStore)
        self.callbackQueue = callbackQueue
        super.init()
    }

    deinit {
        reconnectWork?.cancel()
        heartbeatWork?.cancel()
        fallbackWork?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        urlSession.invalidateAndCancel()
    }

    public func connect() {
        queue.async { [weak self] in self?.connectLocked() }
    }

    public func disconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            reconnectEnabled = false
            reconnectWork?.cancel()
            heartbeatWork?.cancel()
            fallbackWork?.cancel()
            socket?.cancel(with: .normalClosure, reason: nil)
            socket = nil
            updateState {
                $0.connection = .disconnected
                $0.chatAvailable = false
                $0.humanAvailable = false
            }
        }
    }

    @discardableResult
    public func startChat(message: String, id: String = UUID().uuidString) throws -> String {
        guard !message.isEmpty else { throw LivechatClientError.invalidInput("message must not be empty") }
        queue.async { [weak self] in
            self?.sentMessageIds.insert(id)
            self?.sendLocked(command: "start_chat", fields: ["id": id, "msg": message])
            self?.updateState { $0.status = .chatWaiting }
        }
        return id
    }

    @discardableResult
    public func sendMessage(_ message: String, id: String = UUID().uuidString) throws -> String {
        guard !message.isEmpty else { throw LivechatClientError.invalidInput("message must not be empty") }
        queue.async { [weak self] in
            self?.sentMessageIds.insert(id)
            self?.sendLocked(command: "msg", fields: ["id": id, "msg": message])
        }
        return id
    }

    @discardableResult
    public func endChat(id: String = UUID().uuidString) -> String {
        queue.async { [weak self] in self?.sendLocked(command: "endchat", fields: ["id": id]) }
        return id
    }

    @discardableResult
    public func sendFeedback(rating: Int?, text: String = "", id: String = UUID().uuidString) throws -> String {
        guard rating == nil || (1...5).contains(rating!) else {
            throw LivechatClientError.invalidInput("rating must be nil or 1...5")
        }
        queue.async { [weak self] in
            guard let self else { return }
            sendLocked(
                command: "feedback",
                fields: ["id": id, "rating": rating ?? NSNull(), "text": text],
                chatId: feedbackChatId ?? sessionState.chatId
            )
        }
        return id
    }

    public func requestUploadUrls(
        name: String,
        size: Int64,
        mimeType: String,
        completion: @escaping (Result<UploadUrls, Error>) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            guard size >= 0, !name.isEmpty else {
                return callbackQueue.async { completion(.failure(LivechatClientError.invalidInput("invalid file"))) }
            }
            guard state.connection == .connected else {
                return callbackQueue.async { completion(.failure(LivechatClientError.disconnected)) }
            }
            guard uploadCompletion == nil else {
                return callbackQueue.async { completion(.failure(LivechatClientError.uploadRequestAlreadyPending)) }
            }
            uploadCompletion = completion
            sendLocked(command: "get-signed-url", fields: [
                "file": ["name": name, "size": size, "type": mimeType]
            ])
        }
    }

    public func sendEmail(
        username: String,
        email: String,
        message: String,
        completion: ((Result<Void, Error>) -> Void)? = nil
    ) {
        guard !username.isEmpty, !email.isEmpty, !message.isEmpty else {
            completion?(.failure(LivechatClientError.invalidInput("Email fields must not be empty")))
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.username = username
            self.userEmail = email
            updateState { $0.status = .emailingSending }
            do {
                let body = try envelope(command: "email", fields: [
                    "username": username, "useremail": email, "message": message
                ])
                if state.connection == .connected {
                    if let socket { sendSocket(.string(body), on: socket, command: "email") }
                    completion?(.success(()))
                } else {
                    sendEmailFallback(body: body, completion: completion)
                }
            } catch {
                onEmailFailed(error)
                completion?(.failure(error))
            }
        }
    }

    private func connectLocked() {
        guard state.connection == .disconnected else { return }
        reconnectEnabled = true
        updateState { $0.connection = .connecting }
        let task = urlSession.webSocketTask(with: configuration.webSocketURL)
        socket = task
        task.resume()
        receiveNext(on: task)
        scheduleInitialFallback()
    }

    private func receiveNext(on task: URLSessionWebSocketTask) {
#if os(Linux)
        Task { [weak self, weak task] in
            guard let self, let task else { return }
            do {
                let message = try await task.receive()
                self.queue.async { self.handleReceived(message, from: task) }
            } catch {
                self.queue.async {
                    self.emit(.protocolError(description: "WebSocket receive failed", cause: error))
                    self.handleSocketClosed()
                }
            }
        }
#else
        task.receive { [weak self, weak task] result in
            guard let self, let task else { return }
            self.queue.async {
                switch result {
                case let .success(.string(text)):
                    do { try self.handle(ProtocolCodec.parse(text)) }
                    catch { self.emit(.protocolError(description: "Invalid server message", cause: error)) }
                    if self.socket === task { self.receiveNext(on: task) }
                case .success(.data):
                    self.emit(.protocolError(description: "Binary WebSocket messages are unsupported", cause: nil))
                    if self.socket === task { self.receiveNext(on: task) }
                case let .failure(error):
                    self.emit(.protocolError(description: "WebSocket receive failed", cause: error))
                    self.handleSocketClosed()
                @unknown default:
                    self.handleSocketClosed()
                }
            }
        }
#endif
    }

    private func handleReceived(_ message: URLSessionWebSocketTask.Message, from task: URLSessionWebSocketTask) {
        switch message {
        case let .string(text):
            do { try handle(ProtocolCodec.parse(text)) }
            catch { emit(.protocolError(description: "Invalid server message", cause: error)) }
        case .data:
            emit(.protocolError(description: "Binary WebSocket messages are unsupported", cause: nil))
        }
        if socket === task { receiveNext(on: task) }
    }

    private func sendLocked(command: String, fields: [String: Any] = [:], chatId: String? = nil) {
        guard state.connection == .connected, let socket else {
            emit(.protocolError(description: "Cannot send \(command) while WebSocket is disconnected", cause: nil))
            return
        }
        do {
            let payload = try envelope(command: command, fields: fields, chatId: chatId)
            sendSocket(.string(payload), on: socket, command: command)
        } catch {
            emit(.protocolError(description: "Failed to encode \(command)", cause: error))
        }
    }

    private func sendSocket(
        _ message: URLSessionWebSocketTask.Message,
        on socket: URLSessionWebSocketTask,
        command: String
    ) {
#if os(Linux)
        Task { [weak self] in
            do { try await socket.send(message) }
            catch { self?.emit(.protocolError(description: "Failed to send \(command)", cause: error)) }
        }
#else
        socket.send(message) { [weak self] error in
            if let error { self?.emit(.protocolError(description: "Failed to send \(command)", cause: error)) }
        }
#endif
    }

    private func envelope(command: String, fields: [String: Any] = [:], chatId: String? = nil) throws -> String {
        try ProtocolCodec.envelope(
            command: command,
            session: sessionState,
            configuration: configuration,
            username: username,
            userEmail: userEmail,
            chatId: chatId,
            fields: fields
        )
    }

    private func handle(_ object: [String: Any]) throws {
        guard let command = object["c"] as? String else {
            throw LivechatClientError.invalidServerMessage("Missing c")
        }
        let incomingStatus = (object["status"] as? String).flatMap(LivechatStatus.init(rawValue:))
        let emailIsOpen = state.status?.rawValue.hasPrefix("emailing") == true
        if let incomingStatus, !(command == "get_agent" && emailIsOpen) {
            updateState { $0.status = incomingStatus }
        }
        switch command {
        case "get_agent":
            serverContacted = true
            fallbackWork?.cancel()
            lastPong = Date()
            applyAvailability(object)
            if let values = object["messages"] as? [[String: Any]], !values.isEmpty {
                emit(.messageHistory(values.map(ProtocolCodec.message)))
            }
            updateState {
                if let vocabulary = object["vocab"] as? [String: String] { $0.vocabulary = vocabulary }
                if let value = object["aiLivechatEnabled"] as? Bool { $0.aiLivechatEnabled = value }
                if let value = object["aiName"] as? String { $0.aiName = value }
                if let value = object["aiAvatar"] as? String { $0.aiAvatar = value }
                if let value = object["aiWelcomeMessage"] as? String { $0.aiWelcomeMessage = value }
            }
            if object["chatid"] as? String != nil, incomingStatus == .chatEnded { finishChat() }
        case "change":
            let values = availability(object)
            updateState {
                $0.chatAvailable = $0.aiLivechatEnabled || values.chat
                $0.humanAvailable = values.human
            }
        case "waiting_in_line_count":
            if let count = object["count"] as? Int { updateState { $0.waitingInLineCount = count } }
        case "ai_thinking":
            if object["chatid"] as? String == sessionState.chatId {
                updateState { $0.aiThinking = object["thinking"] as? Bool ?? false }
            }
        case "msg": handleMessage(object)
        case "endchat":
            let status: LivechatStatus? = state.status == .chatWaiting ? nil : .chatEnded
            updateState { $0.status = status }
            finishChat(keepStatus: true)
        case "email_done": onEmailSent()
        case "email_failed": onEmailFailed(nil)
        case "open_email":
            if object["chatid"] as? String == sessionState.chatId {
                updateState { $0.status = .emailing }
                emit(.emailRequested(message: object["message"] as? String ?? ""))
            }
        case "get-signed-url": completeUpload(object)
        case "reg": break
        default: emit(.unknownCommand(command: command, payload: object))
        }
    }

    private func handleMessage(_ object: [String: Any]) {
        guard object["chatid"] as? String == sessionState.chatId else { return }
        let message = ProtocolCodec.message(object)
        let acknowledgement = sentMessageIds.remove(message.id) != nil
        guard acknowledgement || message.admin else { return }
        updateState {
            $0.aiThinking = false
            if message.admin { $0.waitingInLineCount = 0 }
        }
        emit(.message(message, acknowledgement: acknowledgement))
    }

    private func completeUpload(_ object: [String: Any]) {
        guard let completion = uploadCompletion else { return }
        uploadCompletion = nil
        guard let urls = object["urls"] as? [String: Any],
              let publicString = urls["publicUrl"] as? String,
              let signedString = urls["signedUrl"] as? String,
              let publicURL = URL(string: publicString), let signedURL = URL(string: signedString) else {
            callbackQueue.async { completion(.failure(LivechatClientError.invalidServerMessage("Invalid upload URLs"))) }
            return
        }
        callbackQueue.async { completion(.success(UploadUrls(publicUrl: publicURL, signedUrl: signedURL))) }
    }

    private func applyAvailability(_ object: [String: Any]) {
        let values = availability(object)
        updateState { $0.chatAvailable = values.chat; $0.humanAvailable = values.human }
    }

    private func availability(_ object: [String: Any]) -> (chat: Bool, human: Bool) {
        let legacy = object["adminAvailable"] as? Bool ?? object["admin_available"] as? Bool
        return (object["chatAvailable"] as? Bool ?? legacy ?? false,
                object["humanAvailable"] as? Bool ?? legacy ?? false)
    }

    private func startHeartbeat() {
        heartbeatWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, reconnectEnabled, state.connection == .connected else { return }
            sendLocked(command: "get_agent")
            if Date().timeIntervalSince(lastPong) > configuration.heartbeatTimeout {
                updateState { $0.chatAvailable = false; $0.humanAvailable = false }
            }
            startHeartbeat()
        }
        heartbeatWork = work
        queue.asyncAfter(deadline: .now() + configuration.heartbeatInterval, execute: work)
    }

    private func scheduleInitialFallback() {
        guard !serverContacted else { return }
        fallbackWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !serverContacted else { return }
            updateState { $0.status = .emailing; $0.chatAvailable = false; $0.humanAvailable = false }
        }
        fallbackWork = work
        queue.asyncAfter(deadline: .now() + configuration.initialFallbackDelay, execute: work)
    }

    private func handleSocketClosed() {
        heartbeatWork?.cancel()
        if let completion = uploadCompletion {
            uploadCompletion = nil
            callbackQueue.async { completion(.failure(LivechatClientError.disconnected)) }
        }
        socket = nil
        updateState { $0.connection = .disconnected; $0.chatAvailable = false; $0.humanAvailable = false }
        guard reconnectEnabled else { return }
        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.connectLocked() }
        reconnectWork = work
        queue.asyncAfter(deadline: .now() + configuration.reconnectDelay, execute: work)
    }

    private func finishChat(keepStatus: Bool = false) {
        feedbackChatId = sessionState.chatId
        sessionState.rotateChatId()
        sentMessageIds.removeAll()
        updateState {
            if !keepStatus { $0.status = .chatEnded }
            $0.aiThinking = false
            $0.waitingInLineCount = 0
        }
    }

    private func sendEmailFallback(body: String, completion: ((Result<Void, Error>) -> Void)?) {
        var request = URLRequest(url: configuration.emailFallbackURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body.data(using: .utf8)
        urlSession.dataTask(with: request) { [weak self] _, response, error in
            self?.queue.async {
                guard let self else { return }
                if let error {
                    self.onEmailFailed(error)
                    self.callbackQueue.async { completion?(.failure(error)) }
                } else if let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) {
                    self.onEmailSent()
                    self.callbackQueue.async { completion?(.success(())) }
                } else {
                    let error = LivechatClientError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1)
                    self.onEmailFailed(error)
                    self.callbackQueue.async { completion?(.failure(error)) }
                }
            }
        }.resume()
    }

    private func onEmailSent() {
        feedbackChatId = sessionState.chatId
        sessionState.rotateChatId()
        updateState { $0.status = .emailingSent }
        emit(.emailSent)
    }

    private func onEmailFailed(_ error: Error?) {
        updateState { $0.status = .emailingFailed }
        emit(.emailFailed(error))
    }

    private func updateState(_ change: (inout LivechatState) -> Void) {
        change(&state)
        emit(.stateChanged(state))
    }

    private func emit(_ event: LivechatEvent) {
        callbackQueue.async { [weak self] in self?.onEvent?(event) }
    }
}

extension LivechatClient: URLSessionWebSocketDelegate {
    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        queue.async { [weak self] in
            guard let self, socket === webSocketTask else { return }
            lastPong = Date()
            updateState { $0.connection = .connected }
            sendLocked(command: "get_agent")
            startHeartbeat()
        }
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        queue.async { [weak self] in self?.handleSocketClosed() }
    }
}
