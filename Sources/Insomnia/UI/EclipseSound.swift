import AVFoundation

/// What the light and dark switch sounds like. Made in memory, like the
/// session tones, with no sound file.
///
/// Night: a rumble as the moon rolls, a rush of air as it covers the sun, then
/// a deep open chord that rings out. Day: a bright chord as the sun shows, the
/// same rumble, a shimmer while the sparks fly home and a soft thud.
enum EclipseSoundCue: CaseIterable, Sendable {
    case night, day

    static let sampleRate = 44100

    private var duration: Double { self == .night ? 4.2 : 2.6 }

    /// Mono, within -1...1, silent at both ends.
    var samples: [Float] {
        let rate = Double(Self.sampleRate)
        let count = Int(rate * duration)
        var mix = [Double](repeating: 0, count: count)
        switch self {
        case .night:
            addAir(to: &mix, seed: 3, level: 1.5, pitch: { 130 + 160 * Self.rise(0, 0.4, $0) },
                   loudness: { Self.rise(0, 0.25, $0) * (1 - Self.rise(0.45, 0.9, $0)) })
            addAir(to: &mix, seed: 5, level: 0.30, pitch: { 500 + 2600 * Self.rise(0.25, 0.65, $0) - 2200 * Self.rise(0.7, 1.5, $0) },
                   loudness: { Self.rise(0.22, 0.55, $0) * (1 - Self.rise(0.6, 1.5, $0)) })
            addChord(to: &mix, start: 0.40, attack: 0.28, fade: 0.95,
                     notes: [(55, 0.16), (110, 0.30), (164.81, 0.20), (220, 0.15), (329.63, 0.07)])
        case .day:
            addChord(to: &mix, start: 0, attack: 0.10, fade: 0.55,
                     notes: [(110, 0.07), (220, 0.22), (329.63, 0.16), (440, 0.11), (554.37, 0.08), (880, 0.02)])
            addAir(to: &mix, seed: 11, level: 1.0, pitch: { 150 + 120 * Self.rise(0.1, 0.5, $0) },
                   loudness: { Self.rise(0.05, 0.25, $0) * (1 - Self.rise(0.45, 0.8, $0)) })
            addAir(to: &mix, seed: 13, level: 0.17, pitch: { 2600 + 1900 * Self.rise(0.3, 1.2, $0) },
                   loudness: { Self.rise(0.3, 1.05, $0) * (1 - Self.rise(1.12, 1.45, $0)) })
            addChord(to: &mix, start: 1.22, attack: 0.012, fade: 0.16, notes: [(76, 0.20), (152, 0.13)])
        }
        // Soft limit, then ease the tail to silence so the end cannot click.
        return mix.enumerated().map { index, value in
            let left = Double(count - 1 - index) / rate
            return Float(tanh(value * 1.1) * min(left / 0.25, 1) * 0.8)
        }
    }

    var waveData: Data { WaveFile.data(samples: samples.map { Int16($0 * Float(Int16.max)) }, sampleRate: Self.sampleRate) }

    /// Notes that swell and ring out, each doubled slightly out of tune so
    /// the chord moves.
    private func addChord(to mix: inout [Double], start: Double, attack: Double, fade: Double,
                          notes: [(pitch: Double, level: Double)]) {
        let rate = Double(Self.sampleRate)
        for index in Int(start * rate)..<mix.count {
            let t = Double(index) / rate - start
            let swell = Self.rise(0, attack, t) * exp(-max(t - attack, 0) / fade)
            guard t < attack || swell > 0.0005 else { break }
            var value = 0.0
            for (order, note) in notes.enumerated() {
                let turn = 2 * Double.pi * note.pitch * t
                value += note.level * (0.6 * sin(turn) + 0.4 * sin(turn * 1.0028 + Double(order)))
            }
            mix[index] += value * swell
        }
    }

    /// Noise through a band that follows `pitch`: a rumble low down, air or
    /// a shimmer high up.
    private func addAir(to mix: inout [Double], seed: UInt64, level: Double,
                        pitch: (Double) -> Double, loudness: (Double) -> Double) {
        let rate = Double(Self.sampleRate)
        var random = EclipseRandom(seed: seed)
        var low = 0.0, band = 0.0
        for index in mix.indices {
            let t = Double(index) / rate
            let tune = 2 * sin(.pi * pitch(t) / rate)
            low += tune * band
            band += tune * (random.next(in: -1...1) - low - 0.9 * band)
            mix[index] += band * loudness(t) * level
        }
    }

    private static func rise(_ from: Double, _ to: Double, _ t: Double) -> Double {
        EclipseGeometry.smoothstep(from, to, t)
    }
}

/// Plays the switch's sounds off the main thread: starting the audio device
/// can take long enough to drop frames.
final class EclipseSounds: @unchecked Sendable {
    static let shared = EclipseSounds()
    /// Touched only on `queue`.
    private var players: [EclipseSoundCue: AVAudioPlayer] = [:]
    private var volume: Float = 0.5
    private let queue = DispatchQueue(label: "insomnia.eclipse.sound", qos: .userInitiated)

    /// Make both sounds before they are needed, when the pointer arrives.
    func prepare() {
        queue.async { for cue in EclipseSoundCue.allCases { _ = self.player(cue) } }
    }

    /// A quick second click fades the first sound out under the new one.
    func play(_ cue: EclipseSoundCue) {
        queue.async {
            for (other, player) in self.players where other != cue && player.isPlaying {
                player.setVolume(0, fadeDuration: 0.18)
            }
            guard let player = self.player(cue) else { return }
            player.currentTime = 0
            player.volume = self.volume
            player.play()
            // Let go of the audio device as soon as the sound is over.
            self.queue.asyncAfter(deadline: .now() + player.duration + 0.2) {
                if !player.isPlaying, self.players[cue] === player { self.players[cue] = nil }
            }
        }
    }

    func setVolume(_ volume: Float) {
        queue.async { self.volume = volume }
    }

    private func player(_ cue: EclipseSoundCue) -> AVAudioPlayer? {
        if let player = players[cue] { return player }
        let player = try? AVAudioPlayer(data: cue.waveData)
        players[cue] = player
        return player
    }
}
