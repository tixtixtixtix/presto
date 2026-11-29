//
//  AudioLevelMeter.swift
//  Presto
//
//

@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

/// Lightweight, lock-protected 6-band real-time audio spectrum analyzer driven
/// by live `AVAudioPCMBuffer` callbacks.
///
/// Sits completely flat (`0.0` across all bars) during silence with no artificial
/// center boost, and responds independently per frequency band when audio plays.
final class AudioLevelMeter: @unchecked Sendable {
    static let barCount = 6
    static let idleLevels: [CGFloat] = Array(repeating: 0.0, count: barCount)

    // Log-spaced musical spectrum left-to-right (bass → vocals → presence).
    private static let bandFrequencies: [Double] = [
        120, 280, 620, 1350, 2800, 5600
    ]

    // Gentle high-frequency spectral tilt compensation (real music naturally rolls
    // off at higher frequencies). Multiplies only real signal energy (0 * gain = 0).
    private static let spectralTiltGains: [Float] = [
        1.0, 1.15, 1.35, 1.65, 2.05, 2.50
    ]

    private let lock = NSLock()
    private var smoothedLevels: [Float] = Array(repeating: 0.0, count: barCount)
    private var lastPublishUptime: TimeInterval = 0
    private let minimumPublishInterval: TimeInterval = 1.0 / 30.0

    /// Processes an incoming PCM buffer and returns updated normalized levels
    /// (`0.0...1.0`, flat `0.0` in silence) when the throttle interval has elapsed.
    func process(buffer: AVAudioPCMBuffer) -> [CGFloat]? {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return nil }
        let sampleRate = buffer.format.sampleRate
        guard sampleRate > 0 else { return nil }

        let windowCount = min(frameCount, 256)
        let stride = max(1, frameCount / windowCount)
        var monoWindow = [Float](repeating: 0, count: windowCount)

        if let floatChannels = buffer.floatChannelData {
            let channels = Int(buffer.format.channelCount)
            if buffer.format.isInterleaved && channels > 1 {
                let interleaved = floatChannels[0]
                for i in 0..<windowCount {
                    let base = i * stride * channels
                    var sum: Float = 0
                    for ch in 0..<channels {
                        sum += interleaved[base + ch]
                    }
                    monoWindow[i] = sum / Float(channels)
                }
            } else {
                let ch0 = floatChannels[0]
                if channels > 1 {
                    let ch1 = floatChannels[1]
                    for i in 0..<windowCount {
                        let idx = i * stride
                        monoWindow[i] = (ch0[idx] + ch1[idx]) * 0.5
                    }
                } else {
                    for i in 0..<windowCount {
                        monoWindow[i] = ch0[i * stride]
                    }
                }
            }
        } else if let int16Channels = buffer.int16ChannelData {
            let ch0 = int16Channels[0]
            let scale: Float = 1.0 / Float(Int16.max)
            for i in 0..<windowCount {
                monoWindow[i] = Float(ch0[i * stride]) * scale
            }
        } else {
            return nil
        }

        // Remove DC offset and compute true RMS energy.
        var mean: Float = 0
        for sample in monoWindow { mean += sample }
        mean /= Float(windowCount)

        var sumSquares: Float = 0
        for i in 0..<windowCount {
            let centered = monoWindow[i] - mean
            monoWindow[i] = centered
            sumSquares += centered * centered
        }
        let rms = sqrt(sumSquares / Float(windowCount))

        // Noise gate: settle completely flat when there is no audible signal.
        var rawTargets = [Float](repeating: 0.0, count: Self.barCount)
        if rms > 0.0022 {
            // Apply Hann window to eliminate spectral leakage between adjacent bars.
            let denom = Double(max(1, windowCount - 1))
            var windowed = [Float](repeating: 0, count: windowCount)
            for i in 0..<windowCount {
                let w = Float(0.5 * (1.0 - cos(2.0 * Double.pi * Double(i) / denom)))
                windowed[i] = monoWindow[i] * w
            }

            let effectiveRate = sampleRate / Double(stride)
            let overallNormalized = normalizeAmplitude(rms)

            for band in 0..<Self.barCount {
                let freq = Self.bandFrequencies[band]
                let bandMagnitude: Float
                if freq < effectiveRate * 0.48 {
                    let omega = 2.0 * Double.pi * freq / effectiveRate
                    let coeff = Float(2.0 * cos(omega))
                    var sPrev: Float = 0
                    var sPrev2: Float = 0
                    for sample in windowed {
                        let s = sample + coeff * sPrev - sPrev2
                        sPrev2 = sPrev
                        sPrev = s
                    }
                    let power = max(0, sPrev2 * sPrev2 + sPrev * sPrev - coeff * sPrev * sPrev2)
                    bandMagnitude = (sqrt(power) / Float(windowCount)) * 2.0
                } else {
                    bandMagnitude = rms * 0.5
                }

                let compensated = bandMagnitude * Self.spectralTiltGains[band]
                let bandNorm = normalizeAmplitude(compensated)
                let combined = bandNorm * 0.82 + overallNormalized * 0.18
                rawTargets[band] = min(1.0, max(0.0, combined))
            }
        }

        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        for i in 0..<Self.barCount {
            let target = rawTargets[i]
            let current = smoothedLevels[i]
            // Fast attack for transients, smooth natural decay to flat silence.
            let alpha: Float = target > current ? 0.68 : 0.22
            let updated = current + (target - current) * alpha
            smoothedLevels[i] = updated < 0.01 ? 0.0 : updated
        }
        let shouldPublish = (now - lastPublishUptime) >= minimumPublishInterval
        if shouldPublish {
            lastPublishUptime = now
        }
        let snapshot = shouldPublish ? smoothedLevels.map { CGFloat($0) } : nil
        lock.unlock()

        return snapshot
    }

    /// Returns the most recent smoothed waveform levels without waiting for a publish tick.
    func snapshotLevels() -> [CGFloat] {
        lock.lock()
        let copy = smoothedLevels.map { CGFloat($0) }
        lock.unlock()
        return copy
    }

    /// Resets levels back to completely flat silence.
    func reset() {
        lock.lock()
        smoothedLevels = Array(repeating: 0.0, count: Self.barCount)
        lastPublishUptime = 0
        lock.unlock()
    }

    /// Maps linear amplitude to a perceptual 0...1 range (-48 dB silence gate to -8 dB peak).
    private func normalizeAmplitude(_ amplitude: Float) -> Float {
        guard amplitude > 1e-6 else { return 0.0 }
        let db = 20.0 * log10(amplitude)
        let minDB: Float = -48.0
        let maxDB: Float = -8.0
        guard db > minDB else { return 0.0 }
        let clamped = min(db, maxDB)
        let linear = (clamped - minDB) / (maxDB - minDB)
        // Mild perceptual curve so quiet room noise stays near flat while music pops crisply.
        return pow(linear, 1.25)
    }
}
