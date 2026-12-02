//
//  PrestoLiveActivity.swift
//  Presto
//

import Combine
import DroppyKit
import SwiftUI

extension PrestoDroplet: LiveActivityProviding {
    public var liveActivityState: AnyPublisher<LiveActivityState?, Never> {
        activitySubject.eraseToAnyPublisher()
    }

    public func liveActivitySeatDidChange(_ seat: DropletLiveActivitySeat) {
        host?.log.debug("Presto live activity seat changed to \(seat)")
    }

    public func makeCompactLeading(context: CompactLiveActivityContext) -> AnyView {
        let badgeDiameter: CGFloat = min(18, max(14, context.slotSize.height - 12))
        let shift = context.roundEndShift(diameter: badgeDiameter)
        return AnyView(
            RecognitionBadgeView(diameter: badgeDiameter, symbolName: "waveform")
                .offset(x: -shift)
        )
    }

    public func makeCompactTrailing(context: CompactLiveActivityContext) -> AnyView {
        let engine = self.engine
        let isAmbient = engine.provider == .appleShortcuts
        return AnyView(
            CompactLiveWaveformView(
                sampleLevels: { [weak engine] now in
                    engine?.currentWaveformSnapshot(at: now) ?? AudioLevelMeter.idleLevels
                },
                isAmbient: isAmbient
            )
        )
    }

    public func makeCompanionCompact(context: CompactLiveActivityContext) -> AnyView {
        let side = min(context.slotSize.width, context.slotSize.height)
        return AnyView(
            RecognitionBadgeView(diameter: max(14, side), symbolName: "waveform")
        )
    }

    public func makeExpanded(context: LiveActivityContext) -> AnyView {
        AnyView(EmptyView())
    }

    func updateLiveActivity(for state: RecognitionState) {
        switch state {
        case .listening:
            let engine = self.engine
            activitySubject.send(
                LiveActivityState(
                    priority: .progress,
                    kind: .custom,
                    accessibilityTitle: "Listening for song",
                    accessibilityValue: { [weak engine] in
                        guard let engine else { return "" }
                        return engine.provider == .appleShortcuts
                            ? "Listening via Apple Shortcuts"
                            : "Listening via \(engine.inputMode.title)"
                    },
                    isInteractive: false,
                    joinsPersistentActivitySet: false,
                    compactPresentation: CompactLiveActivityPresentationMetadata(
                        id: "presto.listening",
                        accessibilityLabel: "Presto song recognition",
                        accessibilityValue: "Listening",
                        preferredWidth: 52
                    ),
                    expandedWidgetID: PrestoDroplet.widgetID.rawValue
                )
            )
        case .idle, .matched, .noMatch, .error:
            activitySubject.send(nil)
        }
    }
}
