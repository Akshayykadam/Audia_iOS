//
//  Equalizer.swift
//  Audia
//

import AVFAudio
import Foundation

/// A fixed set of 10 band center frequencies used by the equalizer.
let equalizerFrequencies: [Double] = [60, 120, 250, 500, 1000, 2000, 4000, 8000, 12000, 16000]
let equalizerFrequencyLabels: [String] = ["60", "120", "250", "500", "1k", "2k", "4k", "8k", "12k", "16k"]

/// Musical Q-factors tuned per band spacing for smooth, minimum-phase peaking response
/// without excessive overlap buildup between adjacent octave/half-octave bands.
let equalizerQFactors: [Double] = [1.45, 1.65, 1.65, 1.65, 1.65, 1.65, 1.75, 2.20, 2.80, 3.00]

/// Gain bounds in dB, matching Spotify's ±12 dB range.
let equalizerMinGain: Double = -12
let equalizerMaxGain: Double = 12

/// Computes exact magnitude response metrics for the cascaded RBJ peaking EQ bands.
enum EqualizerDSP {
    /// Returns the peak positive boost (in dB, >= 0) across 25 Hz–20 kHz for the given band gains.
    /// Used to apply automatic headroom attenuation before EQ so boosted bands never clip.
    static func peakPositiveGainDb(gains: [Double], sampleRate: Double = 48_000) -> Double {
        let activeBands: [(freq: Double, q: Double, gain: Double)] = gains.enumerated().compactMap { index, gain in
            guard equalizerFrequencies.indices.contains(index),
                  equalizerQFactors.indices.contains(index),
                  abs(gain) >= 0.05 else { return nil }
            return (equalizerFrequencies[index], equalizerQFactors[index], gain)
        }
        guard !activeBands.isEmpty else { return 0 }

        var maxDb = 0.0
        let minLog = log10(25.0)
        let maxLog = log10(20_000.0)
        let steps = 64
        for step in 0...steps {
            let freq = pow(10.0, minLog + (maxLog - minLog) * Double(step) / Double(steps))
            var totalDb = 0.0
            for band in activeBands {
                totalDb += peakingBandGainDb(
                    at: freq,
                    centerFreq: band.freq,
                    q: band.q,
                    gainDb: band.gain,
                    sampleRate: sampleRate
                )
            }
            if totalDb > maxDb {
                maxDb = totalDb
            }
        }
        return maxDb
    }

    /// Balanced pre-EQ headroom attenuation that protects against digital clipping
    /// without overly squashing perceived loudness and midrange punch.
    static func recommendedHeadroomDb(gains: [Double], sampleRate: Double = 48_000) -> Double {
        let peak = peakPositiveGainDb(gains: gains, sampleRate: sampleRate)
        guard peak > 0.05 else { return 0 }
        if peak <= 3.0 {
            return peak * 0.5
        }
        return min(6.0, 1.5 + (peak - 3.0) * 0.65)
    }

    private static func peakingBandGainDb(
        at freq: Double,
        centerFreq: Double,
        q: Double,
        gainDb: Double,
        sampleRate: Double
    ) -> Double {
        let a = pow(10.0, gainDb / 40.0)
        let w0 = 2.0 * Double.pi * centerFreq / sampleRate
        let alpha = sin(w0) / (2.0 * q)
        let cosW0 = cos(w0)

        let b0 = 1.0 + alpha * a
        let b1 = -2.0 * cosW0
        let b2 = 1.0 - alpha * a
        let a0 = 1.0 + alpha / a
        let a1 = -2.0 * cosW0
        let a2 = 1.0 - alpha / a

        let w = 2.0 * Double.pi * freq / sampleRate
        let cos1 = cos(w)
        let sin1 = -sin(w)
        let cos2 = cos(2.0 * w)
        let sin2 = -sin(2.0 * w)

        let numRe = b0 + b1 * cos1 + b2 * cos2
        let numIm = b1 * sin1 + b2 * sin2
        let denRe = a0 + a1 * cos1 + a2 * cos2
        let denIm = a1 * sin1 + a2 * sin2

        let magSq = (numRe * numRe + numIm * numIm) / max(1e-24, denRe * denRe + denIm * denIm)
        return 10.0 * log10(max(1e-12, magSq))
    }
}

struct EqualizerPreset: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let gains: [Double]
}

enum AudioOutputRoute: String, CaseIterable, Codable, Sendable {
    case speaker
    case headphones
    case bluetooth
    case other

    var displayName: String {
        switch self {
        case .speaker: return "Speaker"
        case .headphones: return "Headphones"
        case .bluetooth: return "Bluetooth"
        case .other: return "Other"
        }
    }

    var systemImage: String {
        switch self {
        case .speaker: return "iphone"
        case .headphones: return "headphones"
        case .bluetooth: return "airpodspro"
        case .other: return "hifispeaker"
        }
    }

    static func current() -> AudioOutputRoute {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        for output in outputs {
            switch output.portType {
            case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP:
                return .bluetooth
            case .headphones, .headsetMic, .usbAudio:
                return .headphones
            case .builtInSpeaker, .builtInReceiver:
                return .speaker
            default:
                continue
            }
        }
        return outputs.isEmpty ? .speaker : .other
    }
}

struct EqualizerOutputProfile: Codable, Hashable, Sendable {
    var presetID: String
    var gains: [Double]
    var preampDb: Double
    var spatialMode: SpatialAudioMode?
}

enum SpatialAudioMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case off
    case natural
    case wideStereo
    case surround3D
    case concertHall

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "Off"
        case .natural: return "Natural"
        case .wideStereo: return "Wide"
        case .surround3D: return "3D"
        case .concertHall: return "Concert"
        }
    }

    var headroomDb: Double {
        switch self {
        case .off, .natural: return 0
        case .wideStereo: return -0.7
        case .surround3D: return -1.3
        case .concertHall: return -1.6
        }
    }

    var mpvFilters: [String] {
        switch self {
        case .off:
            return []
        case .natural:
            return ["pan=stereo|c0=0.94*c0+0.06*c1|c1=0.06*c0+0.94*c1"]
        case .wideStereo:
            return ["pan=stereo|c0=1.02*c0-0.06*c1|c1=-0.06*c0+1.02*c1"]
        case .surround3D:
            return ["pan=stereo|c0=1.05*c0-0.11*c1|c1=-0.11*c0+1.05*c1"]
        case .concertHall:
            return [
                "pan=stereo|c0=1.05*c0-0.13*c1|c1=-0.13*c0+1.05*c1",
                "equalizer=f=100.0000:t=q:w=0.9000:g=1.2000:transform=tdii"
            ]
        }
    }
}

enum EqualizerPresets {
    /// The built-in presets. Gains are dB values for `equalizerFrequencies`.
    static let all: [EqualizerPreset] = [
        EqualizerPreset(id: "flat", name: "Flat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EqualizerPreset(id: "bassBoost", name: "Bass Boost", gains: [5, 4, 1, -1, 0, 0, 1, 1, 1, 0]),
        EqualizerPreset(id: "bassReducer", name: "Bass Reducer", gains: [-6, -5, -3, -1, 0, 0, 0, 0, 0, 0]),
        EqualizerPreset(id: "trebleBoost", name: "Treble Boost", gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 5]),
        EqualizerPreset(id: "trebleReducer", name: "Treble Reducer", gains: [0, 0, 0, 0, 0, -1, -2, -4, -5, -6]),
        EqualizerPreset(id: "vShape", name: "V-Shape", gains: [4, 3, 0, -2, -2, -1, 1, 3, 4, 4]),
        EqualizerPreset(id: "uShape", name: "U-Shape", gains: [4, 2, 0, -1, -2, -2, -1, 1, 3, 4]),
        EqualizerPreset(id: "mShape", name: "M-Shape", gains: [-2, 1, 3, 2, -1, 2, 3, 2, 0, -2]),
        EqualizerPreset(id: "wShape", name: "W-Shape", gains: [3, 2, -1, -2, 2, 3, 0, -1, 2, 3]),
        EqualizerPreset(id: "harman", name: "Harman", gains: [3, 2, 0, -1, 0, 1, 3, 2, 1, 0]),
        EqualizerPreset(id: "warm", name: "Warm", gains: [3, 2, 1, 0, 0, -1, -1, -2, -2, -3]),
        EqualizerPreset(id: "bright", name: "Bright", gains: [-2, -1, 0, 0, 1, 2, 3, 4, 4, 4]),
        EqualizerPreset(id: "deepBass", name: "Deep Bass", gains: [6, 4, 0, -1, 0, 0, 1, 1, 1, 0]),
        EqualizerPreset(id: "lateNight", name: "Late Night", gains: [-4, -2, 0, 2, 3, 3, 2, 0, -2, -3]),
        EqualizerPreset(id: "rock", name: "Rock", gains: [4, 3, 1, -1, -1, 1, 2, 3, 4, 4]),
        EqualizerPreset(id: "pop", name: "Pop", gains: [-1, 1, 3, 3, 2, 0, -1, -1, 1, 2]),
        EqualizerPreset(id: "hiphop", name: "Hip-Hop", gains: [4, 3, 1, 0, -1, 0, 1, 2, 2, 3]),
        EqualizerPreset(id: "electronic", name: "Electronic", gains: [4, 3, 1, -1, -1, 1, 2, 3, 4, 4]),
        EqualizerPreset(id: "jazz", name: "Jazz", gains: [2, 1, 0, 1, -1, -1, 0, 1, 2, 3]),
        EqualizerPreset(id: "classical", name: "Classical", gains: [2, 1, 0, 0, 0, 0, 1, 2, 3, 3]),
        EqualizerPreset(id: "acoustic", name: "Acoustic", gains: [2, 1, 0, 1, 1, 2, 2, 2, 1, 1]),
        EqualizerPreset(id: "vocal", name: "Vocal", gains: [-2, -1, 0, 1, 3, 4, 3, 1, 0, -1]),
        EqualizerPreset(id: "loudness", name: "Loudness", gains: [3, 2, 0, -1, -1, 0, 1, 2, 3, 4])
    ]
}
