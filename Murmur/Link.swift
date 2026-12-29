import AVFoundation
import SwiftUI

struct Note: Identifiable {
    let id = UUID()
    let text: String
    let mine: Bool
}

struct Fact: Decodable, Identifiable {
    let id: Int
    let text: String
}

/// Holds the connection to the PC and everything the screens show.
@MainActor
final class Link: ObservableObject {
    @Published var on = false
    @Published var ready = false
    @Published var talking = false
    @Published var connected = false
    @Published var problem = ""
    @Published var said = "Put your AirPods in, then tap Start listening."
    @Published var why = ""
    @Published var route = ""
    @Published var notes: [Note] = []
    @Published var facts: [Fact] = []
    @Published var kept = 0
    @Published var voices: [String] = []

    @AppStorage("level") var level = "max" { didSet { sendSettings() } }
    @AppStorage("voice") var voice = "af_heart" { didSet { sendSettings() } }
    @AppStorage("speed") var speed = 1.15 { didSet { sendSettings() } }
    @AppStorage("phoneMic") var phoneMic = true { didSet { if on { restartSound() } } }
    @AppStorage("host") var host = Bundle.main.object(forInfoDictionaryKey: "MurmurHost") as? String ?? ""

    private let sound = Sound()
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
        return talking ? "Hearing speech" : "Listening"
    }

    init() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.route = Sound.route }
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
            return
        }
        guard address("wss", "/listen") != nil else {
            problem = "Enter your PC's Tailscale name in Settings first."
            return
        }
        let pipe = self.pipe
        sound.onSound = { pipe.send($0) }
        do { try sound.start(phoneMic: phoneMic) } catch {
            problem = error.localizedDescription
            return
        }
        on = true
        said = "Listening for a moment to help."
        why = ""
        route = Sound.route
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
        sound.close()
        said = "Stopped."; why = ""; problem = ""
    }

    private func restartSound() {
        do {
            try sound.start(phoneMic: phoneMic)
            if problem.hasPrefix("The microphone") { problem = "" }
        } catch { problem = "The microphone is busy. It starts again by itself when it is free." }
        pipe.touch()
        route = Sound.route
    }

    // MARK: connection

    private var socket: URLSessionWebSocketTask?

    private func address(_ scheme: String, _ path: String) -> URL? {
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
                    connected = true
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
            try? await Task.sleep(for: .seconds(min(8, 0.5 * pow(2, Double(tries)))))
        }
    }

    private func handle(_ text: String) {
        guard let m = try? JSONDecoder().decode(Incoming.self, from: Data(text.utf8)) else { return }
        switch m.type {
        case "ready": ready = true; problem = ""
        case "talking": talking = m.on ?? false
        case "heard": note(m.text ?? "", mine: false)
        case "whisper":
            said = m.text ?? ""
            let kinds = ["answer": "Answer", "finish": "Missing word", "correct": "Correction", "remind": "Reminder", "add": "Worth adding"]
            why = "\(kinds[m.kind ?? ""] ?? "Help"), \(String(format: "%.1f", m.delay ?? 0)) s after the talking stopped"
            problem = ""
            note(said, mine: true)
        case "remembered": note("Remembered: " + (m.facts ?? []).joined(separator: " "), mine: true)
        case "problem": problem = m.text ?? ""
        default: break
        }
    }

    private func note(_ text: String, mine: Bool) {
        notes.insert(Note(text: text, mine: mine), at: 0)
        if notes.count > 80 { notes.removeLast() }
    }

    private func tell(_ message: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    private func sendSettings() { tell(["type": "settings", "level": level, "voice": voice, "speed": speed]) }
    func test() { tell(["type": "test"]) }

    // MARK: memory

    @discardableResult
    private func call(_ method: String, _ path: String, _ body: [String: String]? = nil) async -> Data? {
        guard var r = request("https", path) else { return nil }
        r.httpMethod = method
        if let body { r.httpBody = try? JSONEncoder().encode(body) }
        guard let (data, answer) = try? await URLSession.shared.data(for: r), (answer as? HTTPURLResponse)?.statusCode == 200 else {
            problem = "Can't reach your PC. Check that Murmur is running and Tailscale is on."
            return nil
        }
        return data
    }

    func loadMemory() async {
        struct Answer: Decodable { let facts: [Fact]; let lines: Int }
        if let d = await call("GET", "/api/memory"), let a = try? JSONDecoder().decode(Answer.self, from: d) {
            facts = a.facts; kept = a.lines
        }
    }
    func remember(_ text: String) async { await call("POST", "/api/memory", ["text": text]); await loadMemory() }
    func forget(_ fact: Fact) async { await call("DELETE", "/api/memory/\(fact.id)"); await loadMemory() }
    func forgetConversations() async {
        if await call("DELETE", "/api/history") != nil { notes = [] }
        await loadMemory()
    }
    func loadVoices() async {
        struct Answer: Decodable { let voices: [String] }
        if let d = await call("GET", "/api/info"), let a = try? JSONDecoder().decode(Answer.self, from: d) { voices = a.voices }
    }
}
