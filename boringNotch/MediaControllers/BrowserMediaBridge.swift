//
//  BrowserMediaBridge.swift
//  boringNotch
//
//  SPDX-License-Identifier: GPL-3.0-only
//
//  接收 Chrome 扩展（chrome-extension/）从网页读到的播放信息，并把控制命令发回去。
//  Chrome 交给系统的信息会过期、会送错网页，有些网站干脆没有，所以绕开系统直接和网页通信。
//

import Combine
import Foundation
import Network

struct BrowserMediaMessage: Decodable {
    struct State: Decodable {
        let title: String
        let artist: String
        let album: String
        let duration: Double
        let time: Double
        let rate: Double
        let playing: Bool
        let canNext: Bool
        let canPrevious: Bool
    }

    let state: State?
    let browser: String?
    let artworkKey: String?
    let artwork: String?
    let ping: Bool?
}

struct BrowserMediaCommand: Encodable, Equatable {
    let name: String
    var time: Double?
}

struct BrowserMedia {
    var playback: PlaybackState
    var canNext: Bool
    var canPrevious: Bool
}

@MainActor
final class BrowserMediaBridge {
    static let port: UInt16 = 47653
    /// 只认我们自己的扩展。普通网页连过来时，浏览器会带上网页自己的地址，伪造不了。
    static let allowedOrigin = "chrome-extension://pcbdibniealiemdgpkhjagmahihgippm"

    /// 扩展有没有连上。连上后就不再采信系统转述的浏览器播放信息。
    @Published private(set) var connectedBrowser: String?
    @Published private(set) var media: BrowserMedia?

    private let port: UInt16
    private var listener: NWListener?
    private var connection: NWConnection?
    private var artwork: (key: String, data: Data)?

    init(port: UInt16 = BrowserMediaBridge.port) {
        self.port = port
    }

    func start() {
        guard listener == nil, let endpointPort = NWEndpoint.Port(rawValue: port) else { return }

        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.maximumMessageSize = 4_000_000
        webSocket.setClientRequestHandler(.main) { _, headers in
            let origin = headers.first { $0.name.caseInsensitiveCompare("Origin") == .orderedSame }?.value
            let isAllowed = origin == Self.allowedOrigin
            return .init(status: isAllowed ? .accept : .reject, subprotocol: nil)
        }
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        // 只监听本机，局域网里的其他设备连不上。
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)

        do {
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    guard case .failed(let error) = state else { return }
                    Log.music.error("Browser bridge stopped: \(error.localizedDescription)")
                    self?.restartLater()
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            Log.music.error("Browser bridge could not start: \(error.localizedDescription)")
            restartLater()
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        connection?.cancel()
        disconnected()
    }

    func send(_ command: BrowserMediaCommand) {
        guard let connection, let data = try? JSONEncoder().encode(command) else { return }
        let context = NWConnection.ContentContext(
            identifier: "command", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: data, contentContext: context, completion: .contentProcessed { _ in })
    }

    /// 重启应用时，旧的那份可能还没放开端口，过几秒再试。
    private func restartLater() {
        listener?.cancel()
        listener = nil
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.start()
        }
    }

    private func accept(_ new: NWConnection) {
        new.stateUpdateHandler = { [weak self, weak new] state in
            MainActor.assumeIsolated {
                guard let self, let new else { return }
                switch state {
                case .ready:
                    // 握手通过才替换旧连接，被拒绝的连接影响不到正在用的。
                    guard self.connection !== new else { return }
                    let old = self.connection
                    self.connection = new
                    old?.cancel()
                    self.receive(from: new)
                case .failed, .cancelled:
                    if self.connection === new { self.disconnected() }
                default:
                    break
                }
            }
        }
        new.start(queue: .main)
    }

    private func receive(from source: NWConnection) {
        source.receiveMessage { [weak self, weak source] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self, let source, self.connection === source else { return }
                if let data, !data.isEmpty {
                    self.handle(data)
                } else if error != nil || data == nil {
                    source.cancel()
                    self.disconnected()
                    return
                }
                self.receive(from: source)
            }
        }
    }

    private func disconnected() {
        connection = nil
        artwork = nil
        media = nil
        connectedBrowser = nil
    }

    func handle(_ data: Data) {
        guard let message = try? JSONDecoder().decode(BrowserMediaMessage.self, from: data), message.ping != true else { return }
        let bundleIdentifier = Self.bundleIdentifier(for: message.browser)
        if connectedBrowser != bundleIdentifier { connectedBrowser = bundleIdentifier }

        if let key = message.artworkKey {
            if let encoded = message.artwork, let decoded = Data(base64Encoded: encoded) { artwork = (key, decoded) }
        }
        guard let state = message.state, !state.title.isEmpty else {
            media = nil
            return
        }
        func finite(_ value: Double) -> Double { value.isFinite ? max(value, 0) : 0 }
        media = BrowserMedia(
            playback: PlaybackState(
                bundleIdentifier: bundleIdentifier,
                isPlaying: state.playing,
                title: String(state.title.prefix(500)),
                artist: String(state.artist.prefix(200)),
                album: String(state.album.prefix(200)),
                currentTime: finite(state.time),
                duration: finite(state.duration),
                playbackRate: state.playing ? finite(state.rate) : 0,
                lastUpdated: Date(),
                artwork: artwork?.key == message.artworkKey ? artwork?.data : nil),
            canNext: state.canNext,
            canPrevious: state.canPrevious)
    }

    static func bundleIdentifier(for browser: String?) -> String {
        switch browser {
        case "Microsoft Edge": "com.microsoft.edgemac"
        case "Brave": "com.brave.Browser"
        case "Opera": "com.operasoftware.Opera"
        case "Vivaldi": "com.vivaldi.Vivaldi"
        default: "com.google.Chrome"
        }
    }
}

/// 在系统报告的播放和网页直接报告的播放之间选一个显示。
struct PlaybackArbiter {
    enum Source { case system, browser }

    private(set) var source: Source = .system
    private var system: PlaybackState?
    private var browser: PlaybackState?
    private var connectedBrowser: String?
    private var latest: Source = .system

    mutating func update(system state: PlaybackState?) {
        if state?.isPlaying == true, system?.isPlaying != true { latest = .system }
        system = state
    }

    mutating func update(browser state: PlaybackState?, connectedBrowser: String?) {
        if state?.isPlaying == true, browser?.isPlaying != true { latest = .browser }
        browser = state
        self.connectedBrowser = connectedBrowser
    }

    /// 正在播的优先；都在播或都停了，就取最后开始播的那个。
    mutating func resolve() -> PlaybackState {
        // 扩展连上后，系统转述的同一个浏览器（包括它的独立应用）一律不信。
        let trusted = system.flatMap { state -> PlaybackState? in
            guard !state.title.isEmpty else { return nil }
            if let connectedBrowser, state.bundleIdentifier.hasPrefix(connectedBrowser) { return nil }
            return state
        }
        switch (trusted, browser) {
        case (let system?, let browser?):
            source = system.isPlaying == browser.isPlaying ? latest : (browser.isPlaying ? .browser : .system)
            return source == .browser ? browser : system
        case (nil, let browser?):
            source = .browser
            return browser
        case (let system?, nil):
            source = .system
            return system
        case (nil, nil):
            source = .system
            return PlaybackState(bundleIdentifier: "", lastUpdated: Date())
        }
    }
}
