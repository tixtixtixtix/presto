//
//  LiveAudioWaveformView.swift
//  Presto
//

import DroppyKit
import SwiftUI

/// Deterministic multi-harmonic waveform levels used while listening in Apple
/// Shortcuts mode so the notch, shelf, and live activity stay visually alive
/// without opening the microphone or system audio tap.
enum SyntheticWaveformLevels {
    /// Calm static bar silhouette rendered when Reduce Motion is enabled.
    static let reducedMotionLevels: [CGFloat] = [0.24, 0.56, 0.82, 0.64, 0.42, 0.28]

    /// Computes organic per-bar listening levels (`0.0...1.0`) for `time`.
    static func levels(at time: TimeInterval, barCount: Int = AudioLevelMeter.barCount) -> [CGFloat] {
        let count = max(1, barCount)
        let phases: [Double] = [0.0, 1.15, 2.35, 3.60, 4.75, 5.85]
        let speedsA: [Double] = [3.1, 3.8, 4.3, 3.5, 4.1, 3.3]
        let speedsB: [Double] = [5.7, 4.9, 6.3, 5.2, 6.1, 4.6]
        let weights: [Double] = [0.68, 0.90, 1.00, 0.96, 0.84, 0.64]
        let breath = 0.78 + 0.22 * sin(time * 1.45)

        return (0..<count).map { index in
            let i = index % phases.count
            let phase = phases[i]
            let waveA = 0.5 + 0.5 * sin(time * speedsA[i] + phase)
            let waveB = 0.5 + 0.5 * sin(time * speedsB[i] - phase * 1.37)
            let waveC = 0.5 + 0.5 * cos(time * 2.15 + Double(index) * 0.9)
            let raw = (waveA * 0.52 + waveB * 0.33 + waveC * 0.15) * weights[i] * breath
            let shaped = pow(min(max(raw, 0.0), 1.0), 1.15)
            return CGFloat(min(max(0.08 + shaped * 0.86, 0.08), 0.94))
        }
    }
}

/// Live blue vertical-bar audio waveform matching Apple / Droppy Dynamic Island
/// proportions: sits flat as uniform minimal capsules during silence and rises
/// organically per frequency band when real audio is playing.
///
/// Observes `WaveformMeterState` directly so 30 Hz level ticks only re-render
/// the bars without invalidating enclosing views.
struct LiveAudioWaveformView: View {
    let meterState: WaveformMeterState
    var maxBars: Int = AudioLevelMeter.barCount
    var tint: Color = PrestoPalette.blue
    var barWidth: CGFloat = 3
    var barSpacing: CGFloat = 2.5
    var minBarHeight: CGFloat = 3
    var maxBarHeight: CGFloat = 40

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let levels = meterState.levels
        WaveformBarsRow(
            levels: levels,
            maxBars: maxBars,
            tint: tint,
            barWidth: barWidth,
            barSpacing: barSpacing,
            minBarHeight: minBarHeight,
            maxBarHeight: maxBarHeight
        )
        .animation(reduceMotion ? nil : DroppyAnimation.press, value: levels)
        .accessibilityHidden(true)
    }
}

/// Animated synthetic listening waveform used in Apple Shortcuts mode without
/// capturing audio. Pauses automatically on the shelf via `DroppyWidgetTimeline`
/// when `useWidgetTimeline` is enabled, and renders a calm static silhouette
/// when Reduce Motion is active.
struct AmbientListeningWaveformView: View {
    var maxBars: Int = AudioLevelMeter.barCount
    var tint: Color = PrestoPalette.blue
    var barWidth: CGFloat = 3
    var barSpacing: CGFloat = 2.5
    var minBarHeight: CGFloat = 3
    var maxBarHeight: CGFloat = 40
    var useWidgetTimeline: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let tickInterval: TimeInterval = 1.0 / 20.0

    var body: some View {
        Group {
            if reduceMotion {
                bars(for: SyntheticWaveformLevels.reducedMotionLevels)
            } else if useWidgetTimeline {
                DroppyWidgetTimeline(every: Self.tickInterval) { now in
                    let levels = SyntheticWaveformLevels.levels(
                        at: now.timeIntervalSinceReferenceDate,
                        barCount: maxBars
                    )
                    bars(for: levels)
                        .animation(.linear(duration: Self.tickInterval), value: levels)
                }
            } else {
                TimelineView(.periodic(from: .now, by: Self.tickInterval)) { context in
                    let levels = SyntheticWaveformLevels.levels(
                        at: context.date.timeIntervalSinceReferenceDate,
                        barCount: maxBars
                    )
                    bars(for: levels)
                        .animation(.linear(duration: Self.tickInterval), value: levels)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func bars(for levels: [CGFloat]) -> some View {
        WaveformBarsRow(
            levels: levels,
            maxBars: maxBars,
            tint: tint,
            barWidth: barWidth,
            barSpacing: barSpacing,
            minBarHeight: minBarHeight,
            maxBarHeight: maxBarHeight
        )
    }
}

private struct WaveformBarsRow: View {
    let levels: [CGFloat]
    let maxBars: Int
    let tint: Color
    let barWidth: CGFloat
    let barSpacing: CGFloat
    let minBarHeight: CGFloat
    let maxBarHeight: CGFloat

    var body: some View {
        let count = min(levels.count, maxBars)
        HStack(alignment: .center, spacing: barSpacing) {
            ForEach(0..<count, id: \.self) { index in
                let clamped = min(max(levels[index], 0.0), 1.0)
                let height = minBarHeight + clamped * (maxBarHeight - minBarHeight)
                Capsule(style: .continuous)
                    .fill(tint)
                    .frame(width: barWidth, height: height)
            }
        }
        .frame(height: maxBarHeight, alignment: .center)
    }
}

/// Compact live-activity wing waveform paced exclusively by `DroppyCompactClock`,
/// rendering live audio levels in ShazamKit mode or synthetic listening motion
/// in Apple Shortcuts mode.
struct CompactLiveWaveformView: View {
    let sampleLevels: @MainActor (Date) -> [CGFloat]
    var isAmbient: Bool = false
    var tint: Color = PrestoPalette.blue

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isAmbient && reduceMotion {
                WaveformBarsRow(
                    levels: SyntheticWaveformLevels.reducedMotionLevels,
                    maxBars: 5,
                    tint: tint,
                    barWidth: 2.5,
                    barSpacing: 2,
                    minBarHeight: 2.5,
                    maxBarHeight: 14
                )
            } else {
                DroppyCompactClock(every: 1.0 / 20.0) { now in
                    WaveformBarsRow(
                        levels: sampleLevels(now),
                        maxBars: 5,
                        tint: tint,
                        barWidth: 2.5,
                        barSpacing: 2,
                        minBarHeight: 2.5,
                        maxBarHeight: 14
                    )
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Flat circular recognition badge using Presto's unified blue and the generic
/// `waveform` SF Symbol (no gradients, blur glows, or third-party brand logos).
///
/// TODO: Replace the `waveform` lines mark inside the blue circle with Jordy's
/// official droplet icon once available (keeping error/muted SF symbols intact).
struct RecognitionBadgeView: View {
    let diameter: CGFloat
    var isMuted: Bool = false
    var symbolName: String = "waveform"

    var body: some View {
        ZStack {
            Circle()
                .fill(isMuted ? AdaptiveColors.notchSurfaceCardFill : PrestoPalette.blue)

            Image(systemName: symbolName)
                .font(.system(size: diameter * 0.44, weight: .semibold))
                .foregroundStyle(isMuted ? AdaptiveColors.notchSurfaceSecondaryText : Color.white)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}
