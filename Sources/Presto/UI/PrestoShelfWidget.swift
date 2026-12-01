//
//  PrestoShelfWidget.swift
//  Presto
//
//

@_weakLinked import DroppyKit
import SwiftUI

/// Shelf widget composition for Presto:
/// - Places two flat-wash sliding tabs (**Recognize** / **History**) up
///   beside the physical notch, using the same flat veil surface color as the
///   trailing source/trash icons (no Liquid Glass).
/// - **Recognize**: compact recognition controls with live waveform feedback.
/// - **History**: horizontal empty state, then dynamically expands from 1 up to
///   ~3.5 songs before scrolling vertically with Droppy's edge fade.
struct PrestoShelfWidget: View {
    @ObservedObject var engine: SongRecognitionEngine
    let onStartInPill: () -> Void
    let onOpenSettings: () -> Void

    @Environment(\.dropletWidgetLayout) private var layout
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var tabNamespace

    private var metrics: DroppyWidgetMetrics {
        layout?.metrics ?? .single
    }

    private var usesAdaptiveForegrounds: Bool {
        layout?.usesAdaptiveForegrounds ?? false
    }

    private var usesAdaptiveLight: Bool {
        usesAdaptiveForegrounds && colorScheme == .light
    }

    var body: some View {
        DropletWidgetComposition {
            singleComposition
        } split: {
            splitComposition
        }
        .task {
            engine.refreshShortcutStatusIfNeeded()
        }
    }

    // MARK: - Single (Solo) Composition

    private var singleComposition: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar(isSplit: false)

            Group {
                switch engine.selectedWidgetTab {
                case .recognize:
                    singleRecognizeContent
                case .history:
                    singleHistoryContent
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, metrics.sectionSpacing)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Notch-Wrapped Flat-Wash Tab Header

    @ViewBuilder
    private func headerBar(isSplit: Bool) -> some View {
        Group {
            if let wrap = layout?.notchWrap {
                ShelfWidgetNotchWrapRow(wrap) {
                    PrestoFlatTabBar(
                        selection: engine.selectedWidgetTab,
                        showsTitles: false,
                        height: metrics.headerControlSize,
                        usesAdaptiveLight: usesAdaptiveLight,
                        namespace: tabNamespace
                    ) { tab in
                        withAnimation(DroppyAnimation.tabSelect) {
                            engine.selectWidgetTab(tab)
                        }
                    }
                } trailing: {
                    trailingHeaderControls
                }
            } else {
                HStack(spacing: metrics.headerSpacing) {
                    PrestoFlatTabBar(
                        selection: engine.selectedWidgetTab,
                        showsTitles: !isSplit,
                        height: metrics.headerControlSize,
                        usesAdaptiveLight: usesAdaptiveLight,
                        namespace: tabNamespace
                    ) { tab in
                        withAnimation(DroppyAnimation.tabSelect) {
                            engine.selectWidgetTab(tab)
                        }
                    }
                    Spacer(minLength: DroppySpacing.xs)
                    trailingHeaderControls
                }
                .frame(maxWidth: .infinity)
                .frame(height: metrics.headerHeight)
            }
        }
        .preference(key: ShelfWidgetHeaderPresenceKey.self, value: true)
    }

    private var trailingHeaderControls: some View {
        HStack(spacing: metrics.controlSpacing) {
            if engine.selectedWidgetTab == .recognize || !engine.songHistory.isEmpty {
                let isHistoryClear = engine.selectedWidgetTab == .history
                let symbolName = isHistoryClear ? "trash" : engine.inputMode.systemImage
                let helpText = isHistoryClear
                    ? "Clear song history"
                    : "Input: \(engine.inputMode.title). Click to switch to \(engine.inputMode.toggled.title)"

                Button {
                    if isHistoryClear {
                        let confirmed = DropletConfirmationDialog.present(
                            title: "Clear song history?",
                            message: "Removes all saved songs from Presto's recognition history.",
                            confirmTitle: "Clear",
                            symbol: "trash.fill"
                        )
                        if confirmed {
                            withAnimation(DroppyAnimation.state) {
                                engine.clearHistory()
                            }
                        }
                    } else {
                        withAnimation(DroppyAnimation.state) {
                            engine.toggleInputMode(restartIfActive: true)
                        }
                    }
                } label: {
                    Image(systemName: symbolName)
                        .contentTransition(.symbolEffect(.replace))
                }
                .help(helpText)
                .accessibilityLabel(isHistoryClear ? "Clear history" : engine.inputMode.title)
            }
        }
        .environment(\.droppyWashControlSize, metrics.headerControlSize)
    }

    // MARK: - Single · Recognize Tab

    @ViewBuilder
    private var singleRecognizeContent: some View {
        switch engine.state {
        case .listening:
            HStack(spacing: DroppySpacing.md) {
                RecognitionBadgeView(diameter: 38, symbolName: "waveform")

                VStack(alignment: .leading, spacing: 2) {
                    Text("Listening...")
                        .droppyWidgetText(.title)
                        .lineLimit(1)
                    Text(verbatim: engine.inputMode.title)
                        .droppyWidgetText(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                LiveAudioWaveformView(
                    levels: engine.waveformLevels,
                    barWidth: 3,
                    barSpacing: 2.5,
                    minBarHeight: 3,
                    maxBarHeight: 18
                )

                Button {
                    withAnimation(DroppyAnimation.state) {
                        engine.cancelListening()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .contentTransition(.symbolEffect(.replace))
                }
                .help("Stop listening")
                .accessibilityLabel("Stop listening")
            }
            .frame(maxWidth: .infinity, alignment: .center)

        case .matched(let song):
            HStack(spacing: DroppySpacing.md) {
                AlbumArtworkView(url: song.artworkURL, side: 38, cornerRadius: DroppyRadius.small)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: song.title)
                        .droppyWidgetText(.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(verbatim: song.artist)
                        .droppyWidgetText(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button("Listen") {
                    onStartInPill()
                }
                .buttonStyle(DroppyWashButtonStyle(tone: .accent(PrestoPalette.blue)))
            }
            .frame(maxWidth: .infinity, alignment: .center)

        case .noMatch:
            HStack(spacing: DroppySpacing.md) {
                RecognitionBadgeView(diameter: 38, isMuted: true, symbolName: "waveform.slash")

                VStack(alignment: .leading, spacing: 2) {
                    Text("No match found")
                        .droppyWidgetText(.title)
                        .lineLimit(1)
                    Text(verbatim: "Source: \(engine.inputMode.title)")
                        .droppyWidgetText(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button("Try again") {
                    onStartInPill()
                }
                .buttonStyle(DroppyWashButtonStyle(tone: .accent(PrestoPalette.blue)))
            }
            .frame(maxWidth: .infinity, alignment: .center)

        case .error(let error):
            HStack(spacing: DroppySpacing.md) {
                RecognitionBadgeView(diameter: 38, isMuted: true, symbolName: error.symbolName)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: error.title)
                        .droppyWidgetText(.title)
                        .lineLimit(1)
                    Text(verbatim: error.message)
                        .droppyWidgetText(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if error.opensDropletSettings {
                    Button("Set up") {
                        onOpenSettings()
                    }
                    .buttonStyle(DroppyWashButtonStyle(tone: .accent(PrestoPalette.blue)))
                } else if let permission = error.permissionToOpen {
                    Button("Settings") {
                        engine.openSystemSettings(for: permission)
                    }
                    .buttonStyle(DroppyWashButtonStyle(tone: .accent(PrestoPalette.blue)))
                } else {
                    Button("Retry") {
                        onStartInPill()
                    }
                    .buttonStyle(DroppyWashButtonStyle(tone: .accent(PrestoPalette.blue)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)

        case .idle:
            if engine.needsShortcutSetup {
                HStack(spacing: DroppySpacing.md) {
                    RecognitionBadgeView(diameter: 38, symbolName: "square.2.layers.3d")

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Quick setup needed")
                            .droppyWidgetText(.title)
                            .lineLimit(1)
                        Text("Add the free macOS Recognize Music shortcut")
                            .droppyWidgetText(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button("Set up") {
                        onOpenSettings()
                    }
                    .buttonStyle(DroppyWashButtonStyle(tone: .accent(PrestoPalette.blue)))
                }
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                HStack(spacing: DroppySpacing.md) {
                    RecognitionBadgeView(diameter: 38, symbolName: "waveform")

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Identify a song")
                            .droppyWidgetText(.title)
                            .lineLimit(1)
                        Text(verbatim: "Listening via \(engine.inputMode.title)")
                            .droppyWidgetText(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button("Listen") {
                        onStartInPill()
                    }
                    .buttonStyle(DroppyWashButtonStyle(tone: .accent(PrestoPalette.blue)))
                }
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    // MARK: - Single · History Tab

    @ViewBuilder
    private var singleHistoryContent: some View {
        if engine.songHistory.isEmpty {
            HStack(spacing: DroppySpacing.md) {
                RecognitionBadgeView(diameter: 38, isMuted: true, symbolName: "music.note")

                VStack(alignment: .leading, spacing: 2) {
                    Text("No songs yet")
                        .droppyWidgetText(.title)
                        .lineLimit(1)
                    Text("Songs you recognize will appear here.")
                        .droppyWidgetText(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        } else {
            let isScrollable = engine.songHistory.count > 3
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: DroppySpacing.sm) {
                    ForEach(engine.songHistory) { song in
                        PrestoHistorySongCard(
                            song: song,
                            isCopied: engine.isCopied(song),
                            canOpen: engine.canOpenSong(song),
                            musicServiceTitle: engine.musicService.title,
                            compact: false,
                            usesAdaptiveLight: usesAdaptiveLight,
                            onCopy: {
                                withAnimation(DroppyAnimation.state) {
                                    _ = engine.copySong(song)
                                }
                            },
                            onOpen: {
                                engine.openSong(song)
                            }
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDisabled(!isScrollable)
            .scrollIndicators(isScrollable ? .visible : .never)
            .droppyScrollEdgeFade(.vertical)
            .environment(\.droppyWashControlSize, metrics.headerControlSize)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var isTightSplit: Bool {
        layout?.density == .tight
    }

    private var splitBadgeDiameter: CGFloat {
        isTightSplit ? 28 : 34
    }

    // MARK: - Split (Paired) Composition

    private var splitComposition: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar(isSplit: true)

            Group {
                switch engine.selectedWidgetTab {
                case .recognize:
                    splitRecognizeBody
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .leading)
                case .history:
                    splitHistoryBody
                        .frame(
                            minWidth: 0,
                            maxWidth: .infinity,
                            minHeight: 0,
                            maxHeight: .infinity,
                            alignment: engine.songHistory.isEmpty ? .leading : .topLeading
                        )
                }
            }
            .padding(.top, metrics.sectionSpacing)

            if engine.selectedWidgetTab == .recognize {
                HStack(spacing: metrics.controlSpacing) {
                    splitRecognizeFooter
                }
                .environment(\.droppyWashControlSize, metrics.controlSize)
                .frame(maxWidth: .infinity)
                .frame(height: metrics.controlRowHeight)
                .padding(.top, metrics.rowSpacing)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var splitRecognizeBody: some View {
        let spacing = isTightSplit ? DroppySpacing.sm : DroppySpacing.smd
        switch engine.state {
        case .listening:
            HStack(spacing: DroppySpacing.sm) {
                if !isTightSplit {
                    RecognitionBadgeView(diameter: splitBadgeDiameter, symbolName: "waveform")
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Listening...")
                        .droppyWidgetText(.title)
                        .lineLimit(1)
                    Text(verbatim: engine.inputMode.title)
                        .droppyWidgetText(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                LiveAudioWaveformView(
                    levels: Array(engine.waveformLevels.prefix(5)),
                    barWidth: 2.5,
                    barSpacing: 2,
                    minBarHeight: 2.5,
                    maxBarHeight: 16
                )
            }
        case .matched(let song):
            HStack(spacing: spacing) {
                AlbumArtworkView(
                    url: song.artworkURL,
                    side: splitBadgeDiameter,
                    cornerRadius: DroppyRadius.small
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: song.title)
                        .droppyWidgetText(.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(verbatim: song.artist)
                        .droppyWidgetText(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .noMatch:
            HStack(spacing: spacing) {
                RecognitionBadgeView(diameter: splitBadgeDiameter, isMuted: true, symbolName: "waveform.slash")

                VStack(alignment: .leading, spacing: 2) {
                    Text("No match found")
                        .droppyWidgetText(.title)
                        .lineLimit(1)
                    Text(verbatim: engine.inputMode.title)
                        .droppyWidgetText(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .error(let error):
            HStack(spacing: spacing) {
                RecognitionBadgeView(diameter: splitBadgeDiameter, isMuted: true, symbolName: error.symbolName)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: error.title)
                        .droppyWidgetText(.title)
                        .lineLimit(1)
                    Text(verbatim: error.message)
                        .droppyWidgetText(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .idle:
            if engine.needsShortcutSetup {
                HStack(spacing: spacing) {
                    RecognitionBadgeView(diameter: splitBadgeDiameter, symbolName: "square.2.layers.3d")

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Setup needed")
                            .droppyWidgetText(.title)
                            .lineLimit(1)
                        Text("Recognize Music shortcut")
                            .droppyWidgetText(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(spacing: spacing) {
                    RecognitionBadgeView(diameter: splitBadgeDiameter, isMuted: true, symbolName: "waveform")

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Identify a song")
                            .droppyWidgetText(.title)
                            .lineLimit(1)
                        Text(verbatim: engine.inputMode.title)
                            .droppyWidgetText(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private var splitRecognizeFooter: some View {
        switch engine.state {
        case .listening:
            splitFooterButton("Stop", tone: .neutral) {
                engine.cancelListening()
            }
        case .matched:
            splitFooterButton("Listen", tone: .accent(PrestoPalette.blue)) {
                onStartInPill()
            }
        case .noMatch:
            splitFooterButton("Try again", tone: .accent(PrestoPalette.blue)) {
                onStartInPill()
            }
        case .error(let error):
            if error.opensDropletSettings {
                splitFooterButton("Set up", tone: .accent(PrestoPalette.blue)) {
                    onOpenSettings()
                }
            } else if let permission = error.permissionToOpen {
                splitFooterButton("Settings", tone: .accent(PrestoPalette.blue)) {
                    engine.openSystemSettings(for: permission)
                }
            } else {
                splitFooterButton("Retry", tone: .accent(PrestoPalette.blue)) {
                    onStartInPill()
                }
            }
        case .idle:
            if engine.needsShortcutSetup {
                splitFooterButton("Set up", tone: .accent(PrestoPalette.blue)) {
                    onOpenSettings()
                }
            } else {
                splitFooterButton("Listen", tone: .accent(PrestoPalette.blue)) {
                    onStartInPill()
                }
            }
        }
    }

    private func splitFooterButton(
        _ title: String,
        tone: DroppyWashTone,
        action: @escaping () -> Void
    ) -> some View {
        Button(title, action: action)
            .buttonStyle(
                DroppyWashPillButtonStyle(
                    height: metrics.controlSize,
                    tone: tone,
                    fillsWidth: true,
                    usesAdaptiveForegrounds: usesAdaptiveForegrounds
                )
            )
    }

    @ViewBuilder
    private var splitHistoryBody: some View {
        if engine.songHistory.isEmpty {
            HStack(spacing: isTightSplit ? DroppySpacing.sm : DroppySpacing.smd) {
                RecognitionBadgeView(diameter: splitBadgeDiameter, isMuted: true, symbolName: "music.note")

                VStack(alignment: .leading, spacing: 2) {
                    Text("No songs yet")
                        .droppyWidgetText(.title)
                        .lineLimit(1)
                    Text("Recognized songs appear here.")
                        .droppyWidgetText(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            let isScrollable = engine.songHistory.count > 3
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: DroppySpacing.xsm) {
                    ForEach(engine.songHistory.prefix(20)) { song in
                        PrestoHistorySongCard(
                            song: song,
                            isCopied: engine.isCopied(song),
                            canOpen: engine.canOpenSong(song),
                            musicServiceTitle: engine.musicService.title,
                            compact: true,
                            usesAdaptiveLight: usesAdaptiveLight,
                            onCopy: {
                                withAnimation(DroppyAnimation.state) {
                                    _ = engine.copySong(song)
                                }
                            },
                            onOpen: {
                                engine.openSong(song)
                            }
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDisabled(!isScrollable)
            .scrollIndicators(isScrollable ? .visible : .never)
            .droppyScrollEdgeFade(.vertical)
            .environment(\.droppyWashControlSize, metrics.listRowControlSize)
        }
    }
}

// MARK: - Flat-Wash Sliding / Expanding Tab Bar

/// Two-tab segmented pill matching Droppy's flat wash veil fill (`white 14%`
/// on dark / `black 8%` on adaptive light — matching the trailing icon buttons)
/// with a sliding, press-expanding active pill.
private struct PrestoFlatTabBar: View {
    let selection: PrestoWidgetTab
    let showsTitles: Bool
    let height: CGFloat
    let usesAdaptiveLight: Bool
    let namespace: Namespace.ID
    let onSelect: (PrestoWidgetTab) -> Void

    private var trackFill: Color {
        usesAdaptiveLight ? Color.black.opacity(0.08) : Color.white.opacity(0.14)
    }

    var body: some View {
        HStack(spacing: 2) {
            tabSegment(
                tab: .recognize,
                title: "Recognize",
                systemImage: "waveform"
            )
            tabSegment(
                tab: .history,
                title: "History",
                systemImage: "clock.arrow.circlepath"
            )
        }
        .padding(2)
        .frame(height: height)
        .background(
            Capsule(style: .continuous)
                .fill(trackFill)
        )
    }

    private func tabSegment(
        tab: PrestoWidgetTab,
        title: String,
        systemImage: String
    ) -> some View {
        let isSelected = selection == tab
        return Button {
            onSelect(tab)
        } label: {
            PrestoFlatTabSegmentLabel(
                title: title,
                systemImage: systemImage,
                showsTitle: showsTitles,
                isSelected: isSelected,
                segmentHeight: max(18, height - 4),
                usesAdaptiveLight: usesAdaptiveLight,
                namespace: namespace
            )
        }
        .buttonStyle(PrestoFlatTabPressStyle())
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct PrestoFlatTabSegmentLabel: View {
    let title: String
    let systemImage: String
    let showsTitle: Bool
    let isSelected: Bool
    let segmentHeight: CGFloat
    let usesAdaptiveLight: Bool
    let namespace: Namespace.ID

    @State private var isHovering = false

    private var foregroundColor: Color {
        if isSelected {
            return .white
        }
        let opacity = isHovering ? 0.92 : 0.68
        return usesAdaptiveLight ? Color.black.opacity(opacity) : Color.white.opacity(opacity)
    }

    var body: some View {
        HStack(spacing: DroppySpacing.xs) {
            Image(systemName: systemImage)
                .font(.system(size: showsTitle ? 11 : 12, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
            if showsTitle {
                Text(verbatim: title)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, showsTitle ? 9 : 0)
        .frame(minWidth: showsTitle ? nil : segmentHeight + 8, minHeight: segmentHeight, maxHeight: segmentHeight)
        .background {
            if isSelected {
                Capsule(style: .continuous)
                    .fill(PrestoPalette.blue)
                    .matchedGeometryEffect(id: "prestoActiveTabPill", in: namespace)
            }
        }
        .contentShape(Capsule(style: .continuous))
        .onHover { isHovering = $0 }
    }
}

private struct PrestoFlatTabPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(
                x: configuration.isPressed ? 1.07 : 1.0,
                y: configuration.isPressed ? 1.03 : 1.0
            )
            .animation(DroppyAnimation.press, value: configuration.isPressed)
    }
}

// MARK: - History Song Card

private struct PrestoHistorySongCard: View {
    let song: MatchedSong
    let isCopied: Bool
    let canOpen: Bool
    let musicServiceTitle: String
    let compact: Bool
    let usesAdaptiveLight: Bool
    let onCopy: () -> Void
    let onOpen: () -> Void

    private var cardFill: Color {
        usesAdaptiveLight ? Color.black.opacity(0.05) : AdaptiveColors.notchSurfaceCardFill
    }

    var body: some View {
        HStack(spacing: compact ? DroppySpacing.xs : DroppySpacing.sm) {
            AlbumArtworkView(
                url: song.artworkURL,
                side: compact ? 32 : 44,
                cornerRadius: compact ? DroppyRadius.small : DroppyRadius.ms
            )

            VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                Text(verbatim: song.title)
                    .droppyWidgetText(.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(verbatim: song.artist)
                    .droppyWidgetText(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: compact ? DroppySpacing.xs : DroppySpacing.xsm) {
                Button(action: onCopy) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                }
                .help("Copy \"\(song.copyString)\"")
                .accessibilityLabel(isCopied ? "Copied" : "Copy \(song.copyString)")

                if canOpen {
                    Button(action: onOpen) {
                        Image(systemName: "arrow.up.right")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .help("Open \(song.title) in \(musicServiceTitle)")
                    .accessibilityLabel("Open \(song.title) in \(musicServiceTitle)")
                }
            }
        }
        .padding(.horizontal, compact ? DroppySpacing.sm : DroppySpacing.smd)
        .padding(.vertical, compact ? DroppySpacing.xsm : DroppySpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: compact ? DroppyRadius.ms : DroppyRadius.medium, style: .continuous)
                .fill(cardFill)
        )
    }
}
