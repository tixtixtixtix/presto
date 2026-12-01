//
//  WaveformMeterState.swift
//  Presto
//

import CoreGraphics
import Observation

/// Isolated 30 Hz audio-level state observed only by live waveform views so
/// high-frequency metering never triggers SwiftUI redraws on Settings, History,
/// or other surfaces observing `SongRecognitionEngine`.
@Observable
@MainActor
public final class WaveformMeterState {
    public private(set) var levels: [CGFloat] = AudioLevelMeter.idleLevels

    public init() {}

    func update(_ newLevels: [CGFloat]) {
        guard levels != newLevels else { return }
        levels = newLevels
    }

    func reset() {
        update(AudioLevelMeter.idleLevels)
    }
}
