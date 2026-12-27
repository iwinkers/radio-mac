import AVFoundation
import Foundation

// MARK: - 噪音类型

enum NoiseType: String, CaseIterable, Identifiable {
    case white, pink, brown

    var id: String { rawValue }

    var title: String {
        switch self {
        case .white: "白噪音"
        case .pink: "粉红噪音"
        case .brown: "棕噪音"
        }
    }

    var desc: String {
        switch self {
        case .white: "平稳均匀的沙沙声，适合遮蔽环境杂音"
        case .pink: "更柔和温润，接近细雨落落，听觉更舒适"
        case .brown: "低沉浑厚，类似海浪与河流，助眠放松"
        }
    }

    var systemImage: String {
        switch self {
        case .white: "waveform"
        case .pink: "cloud.rain"
        case .brown: "water.waves"
        }
    }
}

/// 纯音频线程安全的噪音合成器：render 只访问自身私有状态，不碰任何 MainActor 对象。
private final class NoiseSynth {
    private var mode: NoiseType = .white
    private var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0, b5 = 0.0, b6 = 0.0
    private var lastBrown = 0.0

    func reset(for type: NoiseType) {
        mode = type
        b0 = 0; b1 = 0; b2 = 0; b3 = 0; b4 = 0; b5 = 0; b6 = 0
        lastBrown = 0
    }

    func render(frameCount: AVAudioFrameCount,
                audioBufferList: UnsafeMutablePointer<AudioBufferList>) {
        let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
        for frame in 0..<Int(frameCount) {
            let white = Double.random(in: -1...1)
            let sample: Double
            switch mode {
            case .white:
                sample = white
            case .pink:
                b0 = 0.99886 * b0 + white * 0.0555179
                b1 = 0.99332 * b1 + white * 0.0750759
                b2 = 0.96900 * b2 + white * 0.1538520
                b3 = 0.86650 * b3 + white * 0.3104856
                b4 = 0.55000 * b4 + white * 0.5329522
                b5 = -0.7616 * b5 - white * 0.0168980
                sample = (b0 + b1 + b2 + b3 + b4 + b5 + b6 + white * 0.5362) * 0.11
                b6 = white * 0.115926
            case .brown:
                lastBrown = (lastBrown + 0.02 * white) / 1.02
                sample = lastBrown * 3.5
            }
            let clamped = max(-1.0, min(1.0, sample))
            let v = Float(clamped)
            for buffer in abl {
                if let data = buffer.mData {
                    let ptr = data.assumingMemoryBound(to: Float.self)
                    ptr[frame] = v
                }
            }
        }
    }
}

// MARK: - 白噪音引擎

@MainActor
final class NoiseEngine: ObservableObject {
    static let shared = NoiseEngine()

    @Published var active: NoiseType?
    @Published var volume: Float = {
        let v = UserDefaults.standard.double(forKey: "noiseVolume")
        return v > 0 ? Float(v) : 0.9
    }() {
        didSet {
            sourceNode?.volume = volume
            UserDefaults.standard.set(Double(volume), forKey: "noiseVolume")
        }
    }

    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private let synth = NoiseSynth()

    private init() {}

    /// 切换播放；再次点当前类型即停止。
    func play(_ type: NoiseType) {
        if active == type {
            stop()
            return
        }
        PlayerManager.shared.stop()
        startEngine()
        synth.reset(for: type)
        active = type
        PlaybackStore.save(currentId: PlaybackStore.load().currentId, isPlaying: false,
                           noiseActive: true, noiseTitle: type.title)
    }

    func stop() {
        let wasActive = active != nil
        engine?.stop()
        engine = nil
        sourceNode = nil
        if active != nil { active = nil }
        if wasActive {
            PlaybackStore.save(currentId: PlaybackStore.load().currentId, isPlaying: false,
                               noiseActive: false, noiseTitle: nil)
        }
    }

    private func startEngine() {
        if engine != nil { return }
        let engine = AVAudioEngine()
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let source = AVAudioSourceNode(format: format) { [synth] _, _, frameCount, bufferList in
            synth.render(frameCount: frameCount, audioBufferList: bufferList)
            return 0
        }
        source.volume = volume
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
            self.engine = engine
            self.sourceNode = source
        } catch {
            self.engine = nil
            self.sourceNode = nil
        }
    }
}
