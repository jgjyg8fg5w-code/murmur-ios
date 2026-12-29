import AVFoundation

/// The iPhone's microphone in, the AirPods out. Keeps running when the screen is locked.
final class Sound {
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let voiceFormat = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private let wireFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private var tapped = false
    var onSound: ((Data) -> Void)?

    enum Trouble: LocalizedError {
        case noMicrophone
        var errorDescription: String? { "The microphone is busy. Another app or a call may be using it." }
    }

    /// Call again at any time to start over, for example after a call or when AirPods connect.
    /// `solo` owns the sound, which the AirPods button needs, so music in other apps stops.
    func start(phoneMic: Bool, solo: Bool) throws {
        stop()
        let session = AVAudioSession.sharedInstance()
        // A2DP is playback only. Leaving out the headset profile is what keeps the microphone on the iPhone.
        var options: AVAudioSession.CategoryOptions = [.allowBluetoothA2DP]
        if !solo { options.insert(.mixWithOthers) }
        if !phoneMic { options.insert(.allowBluetooth) }
        try session.setCategory(.playAndRecord, mode: .default, options: options)
        try session.setActive(true)
        let builtIn = session.availableInputs?.first { $0.portType == .builtInMic }
        try? session.setPreferredInput(phoneMic ? builtIn : nil)

        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: voiceFormat)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: wireFormat) else { throw Trouble.noMicrophone }
        let wire = wireFormat, send = onSound
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 10), format: format) { buffer, _ in
            let room = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / format.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: wire, frameCapacity: room) else { return }
            var given = false
            converter.convert(to: out, error: nil) { _, state in
                if given { state.pointee = .noDataNow; return nil }
                given = true
                state.pointee = .haveData
                return buffer
            }
            if out.frameLength > 0, let samples = out.int16ChannelData {
                send?(Data(bytes: samples[0], count: Int(out.frameLength) * 2))
            }
        }
        tapped = true
        engine.prepare()
        try engine.start()
    }

    func stop() {
        guard tapped else { return }
        tapped = false
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
    }

    func close() {
        stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// 4 bytes with the rate, then 16-bit samples. The newest help replaces what is still playing.
    func play(_ data: Data) {
        let count = (data.count - 4) / 2
        guard engine.isRunning, count > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: voiceFormat, frameCapacity: AVAudioFrameCount(count)),
              let out = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        data.dropFirst(4).withUnsafeBytes { raw in
            for i in 0..<count {
                out[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
            }
        }
        player.scheduleBuffer(buffer, at: nil, options: .interrupts)
        player.play()
    }

    static var route: String {
        let r = AVAudioSession.sharedInstance().currentRoute
        let from = r.inputs.first?.portName ?? "no microphone", to = r.outputs.first?.portName ?? "no output"
        return "\(from) to \(to)"
    }
}
