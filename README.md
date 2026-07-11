# Aamu Livechat for iOS

Headless Aamu Livechat protocol client for iOS. The Swift package manages the
WebSocket connection, sessions, reconnects, heartbeat, Email fallback and
typed events. It contains no UI.

Protocol compatibility: **Aamu Livechat client protocol 1.0.0**.

## Requirements

- iOS 13 or newer
- Swift 5.9 or newer

## Installation

Add this repository as a Swift Package dependency in Xcode. Until a GitHub
repository exists, add the local directory or use a relative package dependency.

## Usage

```swift
let configuration = try LivechatConfiguration(
    host: "your-tenant",
    pid: "your-widget"
)
let client = LivechatClient(
    configuration: configuration,
    sessionStore: UserDefaultsSessionStore()
)

client.onEvent = { event in
    switch event {
    case let .stateChanged(state):
        // Bind protocol state to your own UI/state management.
        print(state)
    case let .message(message, acknowledgement):
        print(message, acknowledgement)
    default:
        break
    }
}

client.username = "Ada"
client.userEmail = "ada@example.com"
client.connect()
try client.startChat(message: "Hei")
try client.sendMessage("Tarvitsen apua")
```

Call `disconnect()` as the application leaves the foreground and `connect()`
when it returns. Protocol 1.0 does not provide background push notifications.

`requestUploadUrls` permits one pending request because protocol 1.0 has no
correlation ID. File selection, uploads and all UI remain the host application's
concern.

## Build and test

```sh
swift test
swift build -c release
```

## License

Copyright 2026 Aamu.app

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE).
