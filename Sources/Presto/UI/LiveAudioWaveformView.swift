//
//  LiveAudioWaveformView.swift
//  Presto
//

@_weakLinked import DroppyKit
import SwiftUI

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
        .animation(reduceMotion ? nil : DroppyAnimation.press, value: levels)
        .accessibilityHidden(true)
    }
}

/// Compact live-activity wing waveform paced exclusively by `DroppyCompactClock`,
/// sitting flat during silence and responding cleanly to live audio buffers.
struct CompactLiveWaveformView: View {
    let sampleLevels: @MainActor () -> [CGFloat]
    var tint: Color = PrestoPalette.blue

    var body: some View {
        DroppyCompactClock(every: 1.0 / 20.0) { _ in
            let levels = sampleLevels()
            let count = min(levels.count, 5)
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<count, id: \.self) { index in
                    let clamped = min(max(levels[index], 0.0), 1.0)
                    let height = 2.5 + clamped * 11.5
                    Capsule(style: .continuous)
                        .fill(tint)
                        .frame(width: 2.5, height: height)
                }
            }
            .frame(height: 14, alignment: .center)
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
