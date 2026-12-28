//
//  PrestoShelfWidget.swift
//  Presto
//

import DroppyKit
import SwiftUI

/// Shelf widget composition for Presto:
/// - Places Droppy's native sliding `DropletGlassTabBar` (**Recognize** / **History**)
///   beside the physical notch (matching Droppy's Agents and Calculator widgets).
/// - **Recognize**: unified single/split recognition row with live waveform feedback.
/// - **History**: empty state, expanding from 1 up to ~3.5 songs before scrolling
///   vertically with Droppy's edge fade.
struct PrestoShelfWidget: View {
    @ObservedObject var engine: SongRecognitionEngine
    let onStartInPill: () -> Void
    let onOpenSettings: () -> Void

    @Environment(\.dropletWidgetLayout) private var layout
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var metrics: DroppyWidgetMetrics {
        layout?.metrics ?? .single
    }

    private var usesAdaptiveForegrounds: Bool {
        layout?.usesAdaptiveForegrounds ?? false
    }

    private var usesAdaptiveLight: Bool {
        usesAdaptiveForegrounds && colorScheme == .light
    }

    private var isTightSplit: Bool {
        layout?.density == .tight
    }

    private var splitBadgeDiameter: CGFloat {
        isTightSplit ? 28 : 34
    }

    var body: some View {
        DropletWidgetComposition {
            compositionBody(isSplit: false)
        } split: {
            compositionBody(isSplit: true)
        }
        .task {
            engine.refreshShortcutStatusIfNeeded()
        }
    }

    // MARK: - Unified Composition Layout

    private func compositionBody(isSplit: Bool) -> some View {
        let model = RecognizeRowModel(
            state: engine.state,
            provider: engine.provider,
            inputMode: engine.inputMode,
            needsShortcutSetup: engine.needsShortcutSetup,
            isSplit: isSplit
        )

        return VStack(alignment: .leading, spacing: 0) {
            headerBar(isSplit: isSplit)
                .zIndex(1)

            ZStack(alignment: .topLeading) {
                switch engine.selectedWidgetTab {
                case .recognize:
                    recognizePage(model: model, isSplit: isSplit)
                        .transition(pageTransition)
                case .history:
                    historyPage(isSplit: isSplit)
                        .transition(pageTransition)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, metrics.sectionSpacing)
            .animation(DroppyAnimation.state, value: engine.selectedWidgetTab)
            .zIndex(0)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
    }

    private var pageTransition: AnyTransition {
        let blur: CGFloat = {
            guard !reduceMotion else { return 0 }
            return ProcessInfo.processInfo.isLowPowerModeEnabled ? 3 : 8
        }()
        let scale: CGFloat = reduceMotion ? 1 : 0.985
        let insertionDelay: Double = reduceMotion ? 0 : 0.05

        return .asymmetric(
            insertion: .modifier(
                active: PrestoPageBlurFadeModifier(blur: blur, opacity: 0, scale: scale),
                identity: PrestoPageBlurFadeModifier(blur: 0, opacity: 1, scale: 1)
            )
            .animation(DroppyAnimation.state.delay(insertionDelay)),
            removal: .modifier(
                active: PrestoPageBlurFadeModifier(blur: blur, opacity: 0, scale: scale),
                identity: PrestoPageBlurFadeModifier(blur: 0, opacity: 1, scale: 1)
            )
            .animation(.easeIn(duration: reduceMotion ? 0.10 : 0.13))
        )
    }

    @ViewBuilder
    private func recognizePage(model: RecognizeRowModel, isSplit: Bool) -> some View {
        if isSplit {
            VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                recognizeRow(model: model, isSplit: true)
                    .frame(
                        minWidth: 0,
                        maxWidth: .infinity,
                        minHeight: 0,
                        maxHeight: .infinity,
                        alignment: .leading
                    )
                splitActionRow(model: model)
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        } else {
            recognizeRow(model: model, isSplit: false)
                .frame(
                    minWidth: 0,
                    maxWidth: .infinity,
                    minHeight: 0,
                    maxHeight: .infinity,
                    alignment: .topLeading
                )
        }
    }

    private func splitActionRow(model: RecognizeRowModel) -> some View {
        HStack(spacing: metrics.controlSpacing) {
            Button(model.actionTitle) {
                perform(model.action)
            }
            .buttonStyle(
                DroppyWashPillButtonStyle(
                    height: metrics.controlSize,
                    tone: model.action.isAccent ? .accent(PrestoPalette.blue) : .neutral,
                    fillsWidth: true,
                    usesAdaptiveForegrounds: usesAdaptiveForegrounds
                )
            )
        }
        .environment(\.droppyWashControlSize, metrics.controlSize)
        .frame(maxWidth: .infinity)
        .frame(height: metrics.controlRowHeight)
    }

    private func historyPage(isSplit: Bool) -> some View {
        PrestoHistoryListView(
            engine: engine,
            compact: isSplit,
            badgeDiameter: isSplit ? splitBadgeDiameter : 38,
            rowSpacing: isTightSplit ? DroppySpacing.sm : DroppySpacing.smd,
            controlSize: isSplit ? metrics.listRowControlSize : metrics.headerControlSize,
            usesAdaptiveLight: usesAdaptiveLight
        )
        .frame(
            minWidth: 0,
            maxWidth: .infinity,
            minHeight: 0,
            maxHeight: .infinity,
            alignment: (isSplit && engine.songHistory.isEmpty) ? .leading : .topLeading
        )
    }

    // MARK: - Notch-Wrapped Native Glass Tab Header

    private static let tabItems: [DropletGlassTabBarItem<PrestoWidgetTab>] = [
        DropletGlassTabBarItem(
            id: PrestoWidgetTab.recognize,
            title: "Recognize",
            systemImage: "waveform",
            showsTitle: false
        ),
        DropletGlassTabBarItem(
            id: PrestoWidgetTab.history,
            title: "History",
            systemImage: "clock.arrow.circlepath",
            showsTitle: false
        )
    ]

    @ViewBuilder
    private func headerBar(isSplit: Bool) -> some View {
        Group {
            if let wrap = layout?.notchWrap {
                ShelfWidgetNotchWrapRow(wrap) {
                    tabBar
                } trailing: {
                    trailingHeaderControls
                }
            } else {
                HStack(spacing: metrics.headerSpacing) {
                    tabBar
                    Spacer(minLength: DroppySpacing.xs)
                    trailingHeaderControls
                }
                .frame(maxWidth: .infinity)
                .frame(height: metrics.headerHeight)
            }
        }
        .preference(key: ShelfWidgetHeaderPresenceKey.self, value: true)
    }

    private var tabBar: some View {
        DropletGlassTabBar(
            "Section",
            items: Self.tabItems,
            selection: Binding(
                get: { Optional(engine.selectedWidgetTab) },
                set: { newTab in
                    guard let newTab else { return }
                    engine.selectWidgetTab(newTab)
                }
            ),
            size: isTightSplit ? .compact : .header,
            floatsOverContent: true
        )
        .buttonStyle(.plain)
    }

    private var trailingHeaderControls: some View {
        HStack(spacing: metrics.controlSpacing) {
            if engine.selectedWidgetTab == .history {
                if !engine.songHistory.isEmpty {
                    Button {
                        confirmClearHistory()
                    } label: {
                        Image(systemName: "trash")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .help("Clear song history")
                    .accessibilityLabel("Clear history")
                    .transition(.opacity)
                }
            } else if engine.provider == .shazamKit {
                Button {
                    withAnimation(DroppyAnimation.state) {
                        engine.toggleInputMode(restartIfActive: true)
                    }
                } label: {
                    Image(systemName: engine.inputMode.systemImage)
                        .contentTransition(.symbolEffect(.replace))
                }
                .help("Input: \(engine.inputMode.title). Click to switch to \(engine.inputMode.toggled.title)")
                .accessibilityLabel(engine.inputMode.title)
                .transition(.opacity)
            }
        }
        .environment(\.droppyWashControlSize, metrics.headerControlSize)
        .animation(DroppyAnimation.state, value: engine.selectedWidgetTab)
    }

    // MARK: - Recognize Row

    private func recognizeRow(model: RecognizeRowModel, isSplit: Bool) -> some View {
        let spacing: CGFloat = isSplit
            ? (model.showsAnyWaveform || isTightSplit ? DroppySpacing.sm : DroppySpacing.smd)
            : DroppySpacing.md
        let leadingSize: CGFloat = isSplit ? splitBadgeDiameter : 38
        let hideLeading = isSplit && isTightSplit && model.showsAnyWaveform

        return HStack(spacing: spacing) {
            if !hideLeading {
                switch model.leading {
                case .artwork(let url):
                    AlbumArtworkView(url: url, side: leadingSize, cornerRadius: DroppyRadius.small)
                case .badge(let symbol, let isMuted):
                    RecognitionBadgeView(diameter: leadingSize, isMuted: isMuted, symbolName: symbol)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.title)
                    .droppyWidgetText(.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(verbatim: model.subtitle)
                    .droppyWidgetText(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if model.showsLiveWaveform {
                LiveAudioWaveformView(
                    meterState: engine.waveformState,
                    maxBars: isSplit ? 5 : AudioLevelMeter.barCount,
                    barWidth: isSplit ? 2.5 : 3,
                    barSpacing: isSplit ? 2 : 2.5,
                    minBarHeight: isSplit ? 2.5 : 3,
                    maxBarHeight: isSplit ? (isTightSplit ? 28 : 32) : 36
                )
            } else if model.showsAmbientWaveform {
                AmbientListeningWaveformView(
                    maxBars: isSplit ? 5 : AudioLevelMeter.barCount,
                    barWidth: isSplit ? 2.5 : 3,
                    barSpacing: isSplit ? 2 : 2.5,
                    minBarHeight: isSplit ? 2.5 : 3,
                    maxBarHeight: isSplit ? (isTightSplit ? 28 : 32) : 36,
                    useWidgetTimeline: true
                )
            }

            if !isSplit {
                if model.action == .stopListening {
                    Button {
                        withAnimation(DroppyAnimation.state) {
                            perform(model.action)
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .help("Stop listening")
                    .accessibilityLabel("Stop listening")
                } else {
                    HStack(spacing: metrics.controlSpacing) {
                        if let secondary = model.secondaryAction {
                            Button {
                                perform(secondary)
                            } label: {
                                Image(systemName: "gearshape")
                            }
                            .help("Open Presto settings")
                            .accessibilityLabel("Open Presto settings")
                        }

                        Button(model.actionTitle) {
                            withAnimation(DroppyAnimation.state) {
                                perform(model.action)
                            }
                        }
                        .buttonStyle(DroppyWashButtonStyle(tone: .accent(PrestoPalette.blue)))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: - Actions

    private func perform(_ action: RecognizeRowModel.Action) {
        switch action {
        case .startListening:
            onStartInPill()
        case .stopListening:
            engine.cancelListening()
        case .switchToShortcuts:
            engine.switchToAppleShortcuts(startListeningIfReady: false)
        case .openSettings:
            onOpenSettings()
        case .openSystemSettings(let permission):
            engine.openSystemSettings(for: permission)
        }
    }

    private func confirmClearHistory() {
        Task {
            let confirmed = await DropletConfirmationDialog.confirm(
                title: "Clear song history?",
                message: "Removes all saved songs from Presto's recognition history.",
                confirmTitle: "Clear",
                symbol: "trash.fill",
                isDestructive: true
            )
            guard confirmed else { return }
            withAnimation(DroppyAnimation.state) {
                engine.clearHistory()
            }
        }
    }
}

/// Keeps `.blur`, `.scaleEffect`, and `.opacity` in the view modifier chain across
/// both active and identity states so SwiftUI interpolates smoothly without
/// swapping compositing layers mid-transition.
private struct PrestoPageBlurFadeModifier: ViewModifier {
    let blur: CGFloat
    let opacity: Double
    let scale: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale, anchor: .center)
            .blur(radius: blur)
            .opacity(opacity)
    }
}
