@preconcurrency import AVFoundation
import Foundation
@testable import Presto
import Testing

@Suite("AudioLevelMeter")
struct AudioLevelMeterTests {
    private func makeFloatBuffer(sampleRate: Double = 48_000, frames: Int = 2048, frequency: Double?, amplitude: Float) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let samples = try #require(buffer.floatChannelData?[0])
        for i in 0..<frames {
            if let frequency {
                samples[i] = amplitude * Float(sin(2.0 * Double.pi * frequency * Double(i) / sampleRate))
            } else {
                samples[i] = 0
            }
        }
        return buffer
    }

    @Test("Silence stays strictly flat at 0.0")
    func silenceRemainsFlat() throws {
        let meter = AudioLevelMeter()
        let silent = try makeFloatBuffer(frequency: nil, amplitude: 0)
        let levels = try #require(meter.process(buffer: silent))
        #expect(levels.count == AudioLevelMeter.barCount)
        #expect(levels.allSatisfy { $0 == 0.0 })
    }

    @Test("Audible tone produces energetic normalized response and resets to flat")
    func audibleToneProducesResponseAndResets() throws {
        let meter = AudioLevelMeter()
        let tone = try makeFloatBuffer(frequency: 620, amplitude: 0.25)
        let levels = try #require(meter.process(buffer: tone))
        #expect(levels.count == AudioLevelMeter.barCount)
        #expect(levels.allSatisfy { $0 >= 0.0 && $0 <= 1.0 })
        // Band index 2 is centered on 620 Hz and should respond strongly.
        #expect(levels[2] > 0.5)

        meter.reset()
        #expect(meter.snapshotLevels() == AudioLevelMeter.idleLevels)
    }

    @Test("Handles changing frame sizes without crashing")
    func handlesChangingWindowCounts() throws {
        let meter = AudioLevelMeter()
        let small = try makeFloatBuffer(frames: 128, frequency: 280, amplitude: 0.2)
        let large = try makeFloatBuffer(frames: 4096, frequency: 1350, amplitude: 0.2)

        _ = meter.process(buffer: small)
        meter.reset()
        let levels = try #require(meter.process(buffer: large))
        #expect(levels.count == AudioLevelMeter.barCount)
        #expect(levels.contains { $0 > 0.3 })
    }
}
