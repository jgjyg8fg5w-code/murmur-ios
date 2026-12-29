import ActivityKit
import AVFoundation
import Foundation

/// Holds the connection to the PC. The screens are the web page on the PC; `show` passes them what happens.
@MainActor
final class Link: ObservableObject {
    private(set) var on = false
    private var ready = false, talking = false, connected = false
    private var problem = "", route = ""
    private var level = "max", voice = "af_heart", speed = 1.15, phoneMic = true
    private var button = true, presses = ["help", "repeat", "pause"], paused = false

    @Published var host = UserDefaults.standard.string(forKey: "host") ?? Bundle.main.object(forInfoDictionaryKey: "MurmurHost") as? String ?? "" {
        didSet { UserDefaults.standard.set(host, forKey: "host") }
    }

    /// Set by the page. Gets one JSON object as text.
    var show: ((String) -> Void)?
    private var past: [String] = []         // the last messages, for a page that has just loaded

    private let sound = Sound()
    private let buttons = Buttons()
    private var pipe = Pipe()
    private var running: Task<Void, Never>?
    private var watching: Task<Void, Never>?

    private struct Incoming: Decodable {
        let type: String
        var text: String?, kind: String?, delay: Double?, on: Bool?, facts: [String]?
    }

    /// The part the microphone's own thread touches.
    private final class Pipe: @unchecked Sendable {
        private let lock = NSLock()
        private var socket: URLSessionWebSocketTask?, waiting = 0, last = Date()
        func use(_ s: URLSessionWebSocketTask?) { lock.withLock { socket = s; waiting = 0 } }
        static func loudness(_ data: Data) -> Double {
            data.withUnsafeBytes { raw in
                let x = raw.bindMemory(to: Int16.self)
                guard !x.isEmpty else { return 0 }
                let sum = x.reduce(0.0) { $0 + Double($1) * Double($1) }
                return min(1, (sum / Double(x.count)).squareRoot() / 5000)
            }
        }
        func touch() { lock.withLock { last = Date() } }
        var silentFor: TimeInterval { lock.withLock { Date().timeIntervalSince(last) } }
        func send(_ data: Data) {
            let s: URLSessionWebSocketTask? = lock.withLock {
                last = Date()
                guard let socket, waiting < 30 else { return nil }   // about 3 s behind: drop instead of piling up
                waiting += 1
                return socket
            }
            guard let s else { return }
            s.send(.data(data)) { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { if self.socket === s { self.waiting -= 1 } }
            }
        }
    }

    var status: String {
        if !on { return "Off" }
        if !connected { return "Connecting" }
        if !ready { return "Loading the AI" }
        if paused { return "Paused" }
        return talking ? "Hearing speech" : "Listening"
    }

    init() {
        buttons.onPress = { [weak self] count in
            Task { @MainActor in self?.tell(["type": "press", "count": count]) }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: .stopListening, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop() }
        }
        Task { for old in Activity<Listening>.activities { await old.end(nil, dismissalPolicy: .immediate) } }     // left by a crash
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.route = Sound.route; self?.report() }
        }
        // AirPods going in or out changes the sound format, which stops the engine.
        center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                if let self, self.on, self.pipe.silentFor > 0.35 { self.restartSound() }
            }
        }
    }

    func start() async {
        problem = ""
        guard await AVAudioApplication.requestRecordPermission() else {
            problem = "The microphone is blocked. Turn it on in Settings, Apps, Murmur."
            report()
            return
        }
        guard address("wss", "/listen") != nil else {
            problem = "This app does not know your PC's Tailscale name."
            report()
            return
        }
        let pipe = self.pipe
        sound.onSound = { [weak self] data in
            pipe.send(data)
            let loud = Pipe.loudness(data)
            Task { @MainActor in self?.show?("{\"type\":\"level\",\"v\":\(String(format: "%.2f", loud))}") }
        }
        paused = false
        do { try startSound() } catch {
            problem = error.localizedDescription
            report()
            return
        }
        on = true
        route = Sound.route
        report()
        pipe.touch()
        running = Task { await stayConnected() }
        watching = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled, pipe.silentFor > 4 { restartSound() }   // after a call, Siri or another app
            }
        }
    }

    func stop() {
        on = false; ready = false; connected = false; talking = false
        running?.cancel(); watching?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        pipe.use(nil)
        buttons.stop()
        sound.close()
        problem = ""
        report()
    }

    private func startSound() throws {
        try sound.start(phoneMic: phoneMic, solo: button)
        if button { buttons.start() } else { buttons.stop() }
    }

    private func restartSound() {
        do {
            try startSound()
            if problem.hasPrefix("The microphone") { problem = "" }
        } catch { problem = "The microphone is busy. It starts again by itself when it is free." }
        pipe.touch()
        route = Sound.route
        report()
    }

    // MARK: connection

    private var socket: URLSessionWebSocketTask?

    func address(_ scheme: String, _ path: String) -> URL? {
        let name = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "https://", with: "").trimmingCharacters(in: ["/"])
        guard name.hasSuffix(".ts.net") else { return nil }     // the room's sound only ever goes to a Tailscale address
        return URL(string: "\(scheme)://\(name)\(path)")
    }

    private func request(_ scheme: String, _ path: String) -> URLRequest? {
        guard let url = address(scheme, path), let name = url.host() else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue("https://\(name)", forHTTPHeaderField: "Origin")
        return r
    }

    private func stayConnected() async {
        var tries = 0
        while on, !Task.isCancelled {
            guard let r = request("wss", "/listen") else { return }
            let s = URLSession.shared.webSocketTask(with: r)
            s.maximumMessageSize = 8 << 20
            socket = s
            s.resume()
            sendSettings()
            pipe.use(s)
            do {
                while true {
                    let message = try await s.receive()
                    if !connected { connected = true; report() }
                    tries = 0
                    switch message {
                    case .data(let d): sound.play(d)
                    case .string(let t): handle(t)
                    @unknown default: break
                    }
                }
            } catch {}
            pipe.use(nil)
            s.cancel()
            connected = false; ready = false; talking = false
            if !on || Task.isCancelled { return }
            tries += 1
            if tries > 2 { problem = "Can't reach your PC. Check that it is awake, Murmur is running on it, and Tailscale is on." }
            report()
            try? await Task.sleep(for: .seconds(min(8, 0.5 * pow(2, Double(tries)))))
        }
    }

    private func handle(_ text: String) {
        guard let m = try? JSONDecoder().decode(Incoming.self, from: Data(text.utf8)) else { return }
        switch m.type {
        case "ready": ready = true; problem = ""; report()
        case "talking": talking = m.on ?? false; report()
        case "paused": paused = m.on ?? false; report()
        case "problem": problem = m.text ?? ""; report()
        case "heard", "whisper", "remembered":
            if m.type == "whisper", !problem.isEmpty { problem = ""; report() }
            if m.type == "whisper" { putOnLockScreen(m) }
            past = Array((past + [text]).suffix(80))
            show?(text)
        default: break
        }
    }

    // MARK: lock screen and Dynamic Island

    private var activity: Activity<Listening>?
    private var shown = Listening.ContentState(status: "")

    private func refreshActivity() {
        guard on else {
            guard let a = activity else { return }
            activity = nil
            shown = .init(status: "")
            Task { await a.end(nil, dismissalPolicy: .immediate) }
            return
        }
        var next = shown
        next.status = connected ? (ready ? "Listening" : "Loading the AI") : "Connecting"   // not every pause: iOS limits updates
        if activity?.activityState != .active {     // iOS ends one after 8 hours. A new one can only start with the app open.
            activity = try? Activity.request(attributes: Listening(since: .now), content: .init(state: next, staleDate: nil))
            shown = next
        } else if next != shown, let a = activity {
            shown = next
            Task { await a.update(.init(state: next, staleDate: nil)) }
        }
    }

    private func putOnLockScreen(_ m: Incoming) {
        let names = ["answer": "Answer", "finish": "The missing piece", "correct": "Correction", "remind": "Reminder", "add": "Worth adding", "timer": "Timer"]
        shown.label = names[m.kind ?? ""] ?? ""
        shown.text = m.text ?? ""
        let state = shown
        if let a = activity { Task { await a.update(.init(state: state, staleDate: nil)) } }
    }

    // MARK: the page

    private func report() {
        objectWillChange.send()
        refreshActivity()
        let state: [String: Any] = ["type": "state", "on": on, "status": status, "talking": talking, "problem": problem, "route": route, "button": button]
        if let d = try? JSONSerialization.data(withJSONObject: state) { show?(String(decoding: d, as: UTF8.self)) }
    }

    /// Everything a page needs that has just loaded, or that slept while the phone was locked.
    func catchUp() {
        show?(#"{"type":"clear"}"#)
        for message in past { show?(message) }
        report()
    }

    func fromPage(_ m: [String: Any]) {
        switch m["do"] as? String {
        case "hello": use(m); catchUp()
        case "start": use(m); if !on { Task { await start() } }
        case "stop": stop()
        case "settings": use(m)
        case "test": tell(["type": "test"])
        case "forget": past = []
        default: break
        }
    }

    private func use(_ m: [String: Any]) {
        level = m["level"] as? String ?? level
        voice = m["voice"] as? String ?? voice
        speed = m["speed"] as? Double ?? speed
        let mic = m["phoneMic"] as? Bool ?? phoneMic
        presses = m["presses"] as? [String] ?? presses
        let press = m["button"] as? Bool ?? button
        if mic != phoneMic || press != button { phoneMic = mic; button = press; if on { restartSound() } }
        sendSettings()
    }

    private func tell(_ message: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    private func sendSettings() { tell(["type": "settings", "level": level, "voice": voice, "speed": speed, "presses": presses, "paused": paused]) }
}
