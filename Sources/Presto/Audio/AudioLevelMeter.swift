//
//  AudioLevelMeter.swift
//  Presto
//

@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import os

/// Lightweight, lock-protected 6-band real-time audio spectrum analyzer driven
/// by live `AVAudioPCMBuffer` callbacks.
///
/// Reuses preallocated scratch buffers and caches the Hann window + Goertzel
/// coefficients to avoid per-buffer heap allocations and redundant trig work.
/// Sits completely flat (`0.0` across all bars) during silence and responds
/// independently per frequency band when audio plays.
final class AudioLevelMeter: Sendable {
    static let barCount = 6
    static let idleLevels: [CGFloat] = Array(repeating: 0.0, count: barCount)

    private static let maxWindowCount = 256

    // Log-spaced musical spectrum left-to-right (bass → vocals → presence).
    private static let bandFrequencies: [Double] = [
        120, 280, 620, 1350, 2800, 5600
    ]

    // Gentle high-frequency spectral tilt compensation (real music naturally rolls
    // off at higher frequencies). Multiplies only real signal energy (0 * gain = 0).
    private static let spectralTiltGains: [Float] = [
        1.0, 1.15, 1.35, 1.65, 2.05, 2.50
    ]

    private static let minimumPublishInterval: TimeInterval = 1.0 / 30.0

    private struct State {
        var smoothedLevels: [Float] = Array(repeating: 0.0, count: AudioLevelMeter.barCount)
        var rawTargets: [Float] = Array(repeating: 0.0, count: AudioLevelMeter.barCount)
        var monoWindow: [Float] = Array(repeating: 0.0, count: AudioLevelMeter.maxWindowCount)
        var hannWindow: [Float] = Array(repeating: 0.0, count: AudioLevelMeter.maxWindowCount)
        var goertzelCoeffs: [Float] = Array(repeating: 0.0, count: AudioLevelMeter.barCount)
        var goertzelValid: [Bool] = Array(repeating: false, count: AudioLevelMeter.barCount)
        var cachedWindowCount = 0
        var cachedEffectiveRate: Double = 0
        var lastPublishUptime: TimeInterval = 0

        mutating func ensureHannWindow(count: Int) {
            guard cachedWindowCount != count else { return }
            cachedWindowCount = count
            let denom = Double(max(1, count - 1))
            for i in 0..<count {
                hannWindow[i] = Float(0.5 * (1.0 - cos(2.0 * Double.pi * Double(i) / denom)))
            }
        }

        mutating func ensureGoertzelCoefficients(effectiveRate: Double) {
            guard cachedEffectiveRate != effectiveRate else { return }
            cachedEffectiveRate = effectiveRate
            let nyquistMargin = effectiveRate * 0.48
            for band in 0..<AudioLevelMeter.barCount {
                let freq = AudioLevelMeter.bandFrequencies[band]
                if freq < nyquistMargin {
                    let omega = 2.0 * Double.pi * freq / effectiveRate
                    goertzelCoeffs[band] = Float(2.0 * cos(omega))
                    goertzelValid[band] = true
                } else {
                    goertzelCoeffs[band] = 0
                    goertzelValid[band] = false
                }
            }
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Processes an incoming PCM buffer and returns updated normalized levels
    /// (`0.0...1.0`, flat `0.0` in silence) when the throttle interval has elapsed.
    func process(buffer: AVAudioPCMBuffer) -> [CGFloat]? {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return nil }
        let sampleRate = buffer.format.sampleRate
        guard sampleRate > 0 else { return nil }

        let windowCount = min(frameCount, Self.maxWindowCount)
        let stride = max(1, frameCount / windowCount)
        let now = ProcessInfo.processInfo.systemUptime

        return state.withLock { state -> [CGFloat]? in
            guard Self.extractMonoWindow(
                from: buffer,
                into: &state.monoWindow,
                windowCount: windowCount,
                stride: stride
            ) else {
                return nil
            }

            // Remove DC offset and compute true RMS energy in-place.
            var sum: Float = 0
            for i in 0..<windowCount {
                sum += state.monoWindow[i]
            }
            let mean = sum / Float(windowCount)

            var sumSquares: Float = 0
            for i in 0..<windowCount {
                let centered = state.monoWindow[i] - mean
                state.monoWindow[i] = centered
                sumSquares += centered * centered
            }
            let rms = sqrt(sumSquares / Float(windowCount))

            // Noise gate: settle completely flat when there is no audible signal.
            for band in 0..<Self.barCount {
                state.rawTargets[band] = 0.0
            }

            if rms > 0.0018 {
                state.ensureHannWindow(count: windowCount)
                for i in 0..<windowCount {
                    state.monoWindow[i] *= state.hannWindow[i]
                }

                let effectiveRate = sampleRate / Double(stride)
                state.ensureGoertzelCoefficients(effectiveRate: effectiveRate)
                let overallNormalized = Self.normalizeAmplitude(rms)
                let invWindow = 2.0 / Float(windowCount)

                for band in 0..<Self.barCount {
                    let bandMagnitude: Float
                    if state.goertzelValid[band] {
                        let coeff = state.goertzelCoeffs[band]
                        var sPrev: Float = 0
                        var sPrev2: Float = 0
                        for i in 0..<windowCount {
                            let s = state.monoWindow[i] + coeff * sPrev - sPrev2
                            sPrev2 = sPrev
                            sPrev = s
                        }
                        let power = max(0, sPrev2 * sPrev2 + sPrev * sPrev - coeff * sPrev * sPrev2)
                        bandMagnitude = sqrt(power) * invWindow
                    } else {
                        bandMagnitude = rms * 0.5
                    }

                    let compensated = bandMagnitude * Self.spectralTiltGains[band]
                    let bandNorm = Self.normalizeAmplitude(compensated)
                    let combined = bandNorm * 0.82 + overallNormalized * 0.18
                    state.rawTargets[band] = min(1.0, max(0.0, combined))
                }
            }

            for i in 0..<Self.barCount {
                let target = state.rawTargets[i]
                let current = state.smoothedLevels[i]
                // Fast attack for transients, smooth natural decay to flat silence.
                let alpha: Float = target > current ? 0.76 : 0.24
                let updated = current + (target - current) * alpha
                state.smoothedLevels[i] = updated < 0.01 ? 0.0 : updated
            }

            guard (now - state.lastPublishUptime) >= Self.minimumPublishInterval else {
                return nil
            }
            state.lastPublishUptime = now
            return state.smoothedLevels.map { CGFloat($0) }
        }
    }

    /// Returns the most recent smoothed waveform levels without waiting for a publish tick.
    func snapshotLevels() -> [CGFloat] {
        state.withLock { $0.smoothedLevels.map { CGFloat($0) } }
    }

    /// Resets levels back to completely flat silence.
    func reset() {
        state.withLock { state in
            for i in 0..<Self.barCount {
                state.smoothedLevels[i] = 0.0
            }
            state.lastPublishUptime = 0
        }
    }

    private static func extractMonoWindow(
        from buffer: AVAudioPCMBuffer,
        into monoWindow: inout [Float],
        windowCount: Int,
        stride: Int
    ) -> Bool {
        if let floatChannels = buffer.floatChannelData {
            let channels = Int(buffer.format.channelCount)
            if buffer.format.isInterleaved && channels > 1 {
                let interleaved = floatChannels[0]
                let invChannels = 1.0 / Float(channels)
                for i in 0..<windowCount {
                    let base = i * stride * channels
                    var sum: Float = 0
                    for ch in 0..<channels {
                        sum += interleaved[base + ch]
                    }
                    monoWindow[i] = sum * invChannels
                }
            } else if channels > 1 {
                let ch0 = floatChannels[0]
                let ch1 = floatChannels[1]
                for i in 0..<windowCount {
                    let idx = i * stride
                    monoWindow[i] = (ch0[idx] + ch1[idx]) * 0.5
                }
            } else {
                let ch0 = floatChannels[0]
                for i in 0..<windowCount {
                    monoWindow[i] = ch0[i * stride]
                }
            }
            return true
        }

        if let int16Channels = buffer.int16ChannelData {
            let ch0 = int16Channels[0]
            let scale: Float = 1.0 / Float(Int16.max)
            for i in 0..<windowCount {
                monoWindow[i] = Float(ch0[i * stride]) * scale
            }
            return true
        }

        return false
    }

    /// Maps linear amplitude to a perceptual 0...1 range (-48 dB silence gate to -14 dB peak).
    /// The -14 dB ceiling compensates for the Hann window's -6 dB coherent gain and gives
    /// energetic, high-contrast movement at typical listening volumes while staying flat in silence.
    private static func normalizeAmplitude(_ amplitude: Float) -> Float {
        guard amplitude > 1e-6 else { return 0.0 }
        let db = 20.0 * log10(amplitude)
        let minDB: Float = -48.0
        let maxDB: Float = -14.0
        guard db > minDB else { return 0.0 }
        let clamped = min(db, maxDB)
        let linear = (clamped - minDB) / (maxDB - minDB)
        return pow(linear, 0.88)
    }
}
