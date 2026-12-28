import Foundation
import AVFoundation

final class SoundFXManager {
    static let shared = SoundFXManager()

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let synthesizer = AVSpeechSynthesizer()

    var isEnabled: Bool = true

    private init() {
        format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        configureAudioSession()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try? engine.start()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(
            .playback,
            mode: .voicePrompt,
            options: [.duckOthers, .mixWithOthers]
        )
        try? session.setActive(true)
    }

    // MARK: - Futuristic UI & Radar Sound Effects

    /// Subtle high-tech click when switching modes or buttons
    func playUIClick() {
        guard isEnabled else { return }
        playTones([(freq: 1180, duration: 0.035, volume: 0.12)])
    }

    /// GTA / Sci-Fi rising dual-tone when a pink waypoint locks on
    func playWaypointLock() {
        guard isEnabled else { return }
        playTones([
            (freq: 520, duration: 0.07, volume: 0.22),
            (freq: 880, duration: 0.11, volume: 0.25)
        ])
    }

    /// Crisp futuristic radar ping played right before a turn instruction
    func playRadarPing() {
        guard isEnabled else { return }
        playTones([
            (freq: 1046, duration: 0.06, volume: 0.18),
            (freq: 1318, duration: 0.09, volume: 0.20)
        ])
    }

    /// Mission-complete futuristic chord on arrival
    func playMissionComplete() {
        guard isEnabled else { return }
        playTones([
            (freq: 523.25, duration: 0.09, volume: 0.22),
            (freq: 659.25, duration: 0.09, volume: 0.22),
            (freq: 783.99, duration: 0.12, volume: 0.24),
            (freq: 1046.5, duration: 0.22, volume: 0.26)
        ])
    }

    // MARK: - Robotic Futuristic AI Voice

    func speakFuturistic(_ text: String, isArrival: Bool = false) {
        guard isEnabled else { return }

        if isArrival {
            playMissionComplete()
        } else {
            playRadarPing()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self else { return }
            let utterance = AVSpeechUtterance(string: text)

            // Prefer Apple's built-in futuristic/robotic voice if present, otherwise use a pitch-tuned UK AI voice
            if let robotic = AVSpeechSynthesisVoice(identifier: "com.apple.speech.synthesis.voice.Zarvox") {
                utterance.voice = robotic
                utterance.pitchMultiplier = 0.95
                utterance.rate = 0.50
            } else {
                utterance.voice = AVSpeechSynthesisVoice(language: "en-GB")
                utterance.pitchMultiplier = 0.78   // Deeper, synthetic AI tone
                utterance.rate = 0.53              // Crisp, slightly clipped HUD cadence
            }

            utterance.preUtteranceDelay = 0.04
            utterance.volume = 0.95

            self.synthesizer.stopSpeaking(at: .immediate)
            self.synthesizer.speak(utterance)
        }
    }

    func stopSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    // MARK: - Real-Time Synth Tone Generator

    private func playTones(_ tones: [(freq: Double, duration: Double, volume: Float)]) {
        if !engine.isRunning {
            try? engine.start()
        }

        let sampleRate = format.sampleRate
        let totalSamples = tones.reduce(0) { $0 + Int($1.duration * sampleRate) }
        guard totalSamples > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalSamples)),
              let channelData = buffer.floatChannelData?[0] else { return }

        buffer.frameLength = AVAudioFrameCount(totalSamples)
        var offset = 0

        for tone in tones {
            let count = Int(tone.duration * sampleRate)
            for i in 0..<count {
                let t = Double(i) / sampleRate
                // Blend sine + subtle harmonic for a clean sci-fi synth texture
                let wave = sin(2.0 * .pi * tone.freq * t) * 0.8 + sin(4.0 * .pi * tone.freq * t) * 0.2
                // Smooth fade-in and fade-out to avoid audio clicks
                let envIn = min(1.0, Double(i) / (sampleRate * 0.008))
                let envOut = min(1.0, Double(count - i) / (sampleRate * 0.015))
                channelData[offset + i] = Float(wave * envIn * envOut) * tone.volume
            }
            offset += count
        }

        player.stop()
        player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        player.play()
    }
}
