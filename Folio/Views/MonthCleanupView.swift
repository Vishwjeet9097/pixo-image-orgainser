import AVKit
import Photos
import SwiftUI
import UIKit

// MARK: - Screen 2: Similar Groups & Photos Wheel

struct MonthCleanupView: View {
    let scope: CleanupScope

    init(scope: CleanupScope) {
        self.scope = scope
    }

    init(month: MonthKey) {
        self.scope = .month(month)
    }

    @Environment(PhotoLibraryService.self) private var library
    @Environment(CleanupStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale

    @Namespace private var zoomNamespace

    private enum ActiveSheet: Identifiable {
        case review
        case video(PhotoItem)
        case preview(PhotoItem)
        case completion

        var id: String {
            switch self {
            case .review: "review"
            case .video(let item): "video-\(item.id)"
            case .preview(let item): "preview-\(item.id)"
            case .completion: "completion"
            }
        }
    }

    @AppStorage("hasSeenCleanupTour") private var hasSeenCleanupTour = false
    @AppStorage("hasCompletedFirstCleanupSwipe") private var hasCompletedFirstSwipe = false

    @State private var session: CleanupSession?
    @State private var activeSheet: ActiveSheet?
    @State private var selectedGroupCard: PhotoCard?
    @State private var pendingCompletion = false
    @State private var centeredCardID: String?
    @State private var dragDeleteProgress: Double = 0
    @State private var showTourGuide = false
    @State private var tourStep = 0

    var body: some View {
        ZStack {
            DesignTokens.wheelBackdrop.ignoresSafeArea()

            // Red edge glow when dragging a photo right to delete
            if dragDeleteProgress > 0.02 {
                HStack {
                    Spacer()
                    LinearGradient(
                        colors: [.clear, .red.opacity(0.35 * dragDeleteProgress)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 110)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }

            if let session {
                content(session)
            } else {
                analysisLoadingView(progress: nil)
            }

            if showTourGuide {
                CleanupTourOverlay(step: $tourStep) {
                    hasSeenCleanupTour = true
                    withAnimation(.easeOut(duration: 0.25)) {
                        showTourGuide = false
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .zIndex(20)
            }
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .bottomMenuHidden()
        .overlay(alignment: .top) { topChrome }
        .overlay(alignment: .bottom) {
            if let session, !session.isAnalyzing, !session.activeCards.isEmpty {
                bottomOverlay(session)
            }
        }
        .task {
            guard session == nil else { return }
            let s = CleanupSession(scope: scope, library: library)
            session = s
            await s.load()
            if centeredCardID == nil {
                centeredCardID = s.activeCards.first?.id
            }
            if !s.activeCards.isEmpty && !hasSeenCleanupTour {
                tourStep = 0
                withAnimation(.smooth) {
                    showTourGuide = true
                }
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .deviceDidShake) {
                guard activeSheet == nil, selectedGroupCard == nil, !pendingCompletion, let session else { continue }
                performUndo(session)
            }
        }
        .navigationDestination(item: $selectedGroupCard) { card in
            if let session {
                GroupDetailView(card: card, session: session, zoomNamespace: zoomNamespace)
                    .navigationTransition(.zoom(sourceID: card.id, in: zoomNamespace))
            }
        }
        .sheet(item: $activeSheet, onDismiss: {
            if pendingCompletion {
                pendingCompletion = false
                activeSheet = .completion
            }
        }) { sheet in
            switch sheet {
            case .review:
                if let session {
                    ReviewSheet(session: session) { await finish(session) }
                }
            case .video(let item):
                VideoPlayerSheet(item: item)
            case .preview(let item):
                QuickPreviewSheet(item: item)
            case .completion:
                if let outcome = session?.outcome {
                    CompletionView(
                        month: session?.month ?? MonthKey(date: .now),
                        scope: scope,
                        outcome: outcome
                    ) {
                        activeSheet = nil
                        dismiss()
                    }
                }
            }
        }
        .alert("Couldn’t Delete", isPresented: Binding(
            get: { session?.errorMessage != nil },
            set: { if !$0 { session?.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(session?.errorMessage ?? "") }
    }

    // MARK: Top Floating Chrome

    private var topChrome: some View {
        HStack(spacing: 10) {
            Button {
                HapticsEngine.shared.tapOpen()
                dismiss()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                    Text(scope.backLabel)
                        .font(.headline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: DesignTokens.minTapTarget)
            }
            .buttonStyle(FolioTactileButtonStyle())
            .folioGlassPill()
            .accessibilityLabel(Text("Back to \(scope.backLabel)"))

            Spacer()

            if let session, !session.isAnalyzing, !session.activeCards.isEmpty {
                Button {
                    HapticsEngine.shared.tapOpen()
                    tourStep = 0
                    withAnimation(.smooth) {
                        showTourGuide = true
                    }
                } label: {
                    Image(systemName: "questionmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: DesignTokens.minTapTarget, height: DesignTokens.minTapTarget)
                }
                .buttonStyle(FolioTactileButtonStyle())
                .folioGlassCircle()
                .accessibilityLabel("How to clean up photos")

                Menu {
                    ForEach(CleanupSortOrder.allCases) { order in
                        Button {
                            HapticsEngine.shared.sortToggle()
                            withAnimation(.smooth) {
                                session.setSortOrder(order)
                                centeredCardID = session.activeCards.first?.id
                            }
                        } label: {
                            Label(
                                order.title,
                                systemImage: session.sortOrder == order ? "checkmark" : order.systemImage
                            )
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: DesignTokens.minTapTarget, height: DesignTokens.minTapTarget)
                }
                .buttonStyle(FolioTactileButtonStyle())
                .folioGlassCircle()
                .accessibilityLabel(Text("Sort photos, currently \(session.sortOrder.title)"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    // MARK: Clean Indigo-Violet Loading State

    private func analysisLoadingView(progress: SimilarityService.AnalysisProgress?) -> some View {
        let accent: Color = {
            switch scope {
            case .month, .year: DesignTokens.onboardingAccent
            case .album, .screenshots: DesignTokens.onboardingSecondary
            }
        }()

        let message: String
        if let progress {
            switch progress.stage {
            case .fetching:
                message = scope == .screenshots
                    ? String(localized: "Loading screenshots…")
                    : String(localized: "Loading photos…")
            case .grouping:
                message = String(localized: "Syncing your photos…")
            case .scoring:
                message = String(localized: "Preparing your best shots…")
            case .finishing:
                message = String(localized: "Almost ready…")
            }
        } else {
            message = String(localized: "Syncing your photos…")
        }

        return WheelLoadingStageView(
            title: String(localized: "Syncing Photos"),
            message: message,
            accentColor: accent,
            progress: progress?.fraction ?? 0.08
        )
    }

    @ViewBuilder
    private func content(_ s: CleanupSession) -> some View {
        if s.isAnalyzing {
            analysisLoadingView(progress: s.analysisProgress)
        } else if s.cards.isEmpty {
            ContentUnavailableView(
                "Nothing to Sort",
                systemImage: "photo",
                description: Text("There are no photos in this collection.")
            )
            .foregroundStyle(.white)
        } else if s.activeCards.isEmpty {
            finished(s)
        } else {
            GeometryReader { geo in
                let leftPadding: CGFloat = 54
                let dateRailWidth = min(92, max(82, geo.size.width * 0.225))
                let gap: CGFloat = 10
                let rightPadding: CGFloat = 18
                let columnWidth = max(160, geo.size.width - leftPadding - dateRailWidth - gap - rightPadding)
                let rowSpacing: CGFloat = 20
                let cardMaxWidth = round(columnWidth * 0.93)
                let cardMaxHeight = round(min(218, max(188, geo.size.height * 0.244)))

                WheelList(
                    items: s.activeCards,
                    focusedID: $centeredCardID,
                    rowSpacing: rowSpacing,
                    estimatedRowHeight: cardMaxHeight * 0.90,
                    isAutoScrollEnabled: false,
                    isScreenActive: activeSheet == nil && selectedGroupCard == nil && dragDeleteProgress == 0
                ) { card, isFocused in
                    WheelPhotoRow(
                        card: card,
                        isFocused: isFocused,
                        viewportSize: geo.size,
                        leftPadding: leftPadding,
                        dateRailWidth: dateRailWidth,
                        gap: gap,
                        rightPadding: rightPadding,
                        cardAreaWidth: columnWidth,
                        cardMaxWidth: cardMaxWidth,
                        cardMaxHeight: cardMaxHeight,
                        bytes: s.cardSize(card),
                        zoomNamespace: zoomNamespace,
                        onDragProgress: { progress in
                            dragDeleteProgress = progress
                        },
                        onRemoveToDelete: {
                            removeCard(card, using: s)
                        },
                        onTapCard: {
                            if !isFocused {
                                withAnimation(.easeOut(duration: 0.24)) {
                                    centeredCardID = card.id
                                }
                                HapticsEngine.shared.selectionForce()
                                return
                            }
                            HapticsEngine.shared.tapOpen()
                            if card.isStack {
                                selectedGroupCard = card
                            } else if card.best.isVideo {
                                activeSheet = .video(card.best)
                            } else {
                                activeSheet = .preview(card.best)
                            }
                        }
                    )
                }
                .task(id: "\(centeredCardID ?? "")-\(s.activeCards.count)-\(Int(cardMaxWidth))x\(Int(cardMaxHeight))") {
                    prewarmWheelWindow(
                        around: centeredCardID,
                        in: s,
                        cardMaxWidth: cardMaxWidth,
                        cardMaxHeight: cardMaxHeight
                    )
                }
            }
            .ignoresSafeArea()
        }
    }

    private func bottomOverlay(_ s: CleanupSession) -> some View {
        HStack(alignment: .bottom, spacing: 12) {
            if s.canUndo {
                Button {
                    performUndo(s)
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: DesignTokens.minTapTarget, height: DesignTokens.minTapTarget)
                }
                .buttonStyle(FolioTactileButtonStyle())
                .folioGlassCircle()
                .accessibilityLabel("Undo")
            } else if !hasCompletedFirstSwipe && s.markedItems.isEmpty && !showTourGuide {
                HStack(spacing: 6) {
                    Image(systemName: "hand.draw")
                        .font(.caption.weight(.semibold))
                    Text("Swipe right to delete")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Button {
                        withAnimation(.snappy) {
                            hasCompletedFirstSwipe = true
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.76))
                            .padding(3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss gesture hint")
                }
                .foregroundStyle(.white.opacity(0.94))
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .frame(height: 36)
                .folioGlassPill()
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            Spacer()

            if !s.markedItems.isEmpty {
                Button {
                    HapticsEngine.shared.tapOpen()
                    activeSheet = .review
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "trash.fill")
                            .font(.subheadline.weight(.semibold))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Delete \(s.markedItems.count)")
                                .font(.subheadline.weight(.bold))
                            Text(Bytes.string(s.markedBytes))
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.white.opacity(0.88))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(.red.gradient, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.75)
                    }
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                }
                .buttonStyle(FolioTactileButtonStyle())
                .accessibilityLabel("Review and Delete \(s.markedItems.count) items, \(Bytes.string(s.markedBytes))")
            } else {
                Button {
                    HapticsEngine.shared.tapOpen()
                    Task { await finish(s) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.semibold))
                        Text("Done")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 18)
                    .frame(height: DesignTokens.minTapTarget)
                }
                .buttonStyle(FolioTactileButtonStyle())
                .folioGlassPill()
                .accessibilityLabel("Finish Cleaning")
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
        .animation(.snappy, value: s.markedItems.count)
        .animation(.snappy, value: s.canUndo)
        .animation(.snappy, value: hasCompletedFirstSwipe)
    }

    private func removeCard(_ card: PhotoCard, using s: CleanupSession) {
        hasCompletedFirstSwipe = true
        let currentList = s.activeCards
        if let idx = currentList.firstIndex(where: { $0.id == card.id }) {
            let nextIndex = idx + 1 < currentList.count ? idx + 1 : idx - 1
            let nextID = nextIndex >= 0 && nextIndex < currentList.count ? currentList[nextIndex].id : nil
            withAnimation(.snappy) {
                s.markForDeletion(card)
                centeredCardID = nextID
                dragDeleteProgress = 0
            }
        } else {
            withAnimation(.snappy) {
                s.markForDeletion(card)
                dragDeleteProgress = 0
            }
        }
        HapticsEngine.shared.deleteFeedback()
    }

    private func performUndo(_ s: CleanupSession) {
        withAnimation(.snappy) {
            if let restoredID = s.undoLastDeletion() {
                centeredCardID = restoredID
            }
        }
        HapticsEngine.shared.selectionForce()
    }

    // MARK: Finished

    private func finished(_ s: CleanupSession) -> some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 72))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("All Sorted").font(.largeTitle.bold())
            Group {
                if s.markedItems.isEmpty {
                    Text("You kept everything here.")
                } else {
                    Text("^[\(s.markedItems.count) photo](inflect: true) set aside, freeing \(Bytes.string(s.markedBytes)).")
                }
            }
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            Spacer()
            HStack(spacing: 12) {
                Button { performUndo(s) } label: {
                    Image(systemName: "arrow.uturn.backward").frame(width: 24, height: 24)
                }
                .buttonStyle(.glass)
                .disabled(!s.canUndo)
                .accessibilityLabel("Undo")

                Button {
                    if s.markedItems.isEmpty {
                        Task { await finish(s) }
                    } else {
                        activeSheet = .review
                    }
                } label: {
                    Text(s.markedItems.isEmpty ? "Finish" : "Review and Delete")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
        }
        .padding()
    }

    private func finish(_ s: CleanupSession) async {
        guard await s.commit(), let o = s.outcome else { return }
        if case .month(let monthKey) = scope {
            store.markCleaned(monthKey, freed: o.freedBytes, deleted: o.deleted, kept: o.kept)
        }
        if activeSheet?.id == ActiveSheet.review.id {
            pendingCompletion = true
            activeSheet = nil
        } else {
            activeSheet = .completion
        }
    }

    /// Pre-warms a circular ±20 card window around the centered card (center-out order) so wheel rotation stays instant.
    private func prewarmWheelWindow(
        around cardID: String?,
        in session: CleanupSession,
        cardMaxWidth: CGFloat,
        cardMaxHeight: CGFloat
    ) {
        let cards = session.activeCards
        guard !cards.isEmpty else { return }
        let centerIndex = cardID.flatMap { id in cards.firstIndex(where: { $0.id == id }) } ?? 0
        let count = cards.count
        let radius = min(20, count / 2)

        var indices: [Int] = [centerIndex]
        if radius > 0 {
            for offset in 1...radius {
                let forward = (centerIndex + offset) % count
                if forward != centerIndex { indices.append(forward) }
                let backward = (centerIndex - offset + count) % count
                if backward != centerIndex && backward != forward { indices.append(backward) }
            }
        }
        // Always include circular wrap edges (first/last 5 items) when collection is larger
        if count > 40 {
            for idx in 0..<5 { indices.append(idx) }
            for idx in (count - 5)..<count { indices.append(idx) }
        }

        var seen = Set<Int>()
        var requests: [PhotoLibraryService.WheelWarmRequest] = []
        requests.reserveCapacity(indices.count)
        for idx in indices where seen.insert(idx).inserted {
            let card = cards[idx]
            let ptSize = ArcCardFace.cardSize(for: card, maxWidth: cardMaxWidth, maxHeight: cardMaxHeight)
            let pxSize = CGSize(width: ptSize.width * displayScale, height: ptSize.height * displayScale)
            requests.append(.init(id: card.best.id, pixelSize: pxSize))
        }
        library.warmWheelThumbnails(for: requests)
    }
}

// MARK: - Wheel Photo Row & Horizontal Drag-to-Delete

private struct WheelPhotoRow: View {
    let card: PhotoCard
    let isFocused: Bool
    let viewportSize: CGSize
    let leftPadding: CGFloat
    let dateRailWidth: CGFloat
    let gap: CGFloat
    let rightPadding: CGFloat
    let cardAreaWidth: CGFloat
    let cardMaxWidth: CGFloat
    let cardMaxHeight: CGFloat
    let bytes: Int64?
    let zoomNamespace: Namespace.ID
    let onDragProgress: (Double) -> Void
    let onRemoveToDelete: () -> Void
    let onTapCard: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragX: CGFloat = 0
    @State private var isRemoving = false

    private var dateLabel: String {
        let c = Calendar.current.dateComponents([.month, .day], from: card.date)
        return "\(c.month ?? 1).\(c.day ?? 1)"
    }

    private var subtitleLabel: String {
        if card.isStack {
            return String(localized: "\(card.items.count) similar")
        }
        if let bytes, bytes > 0 {
            return Bytes.string(bytes)
        }
        return card.best.shortMediaLabel
    }

    var body: some View {
        HStack(spacing: gap) {
            // Left date + size/similar rail with progressive blur from edge -> center
            VStack(alignment: .center, spacing: 3) {
                Text(dateLabel)
                    .font(DesignTokens.serifDisplay(34))
                    .tracking(-0.5)
                    .foregroundStyle(Color.white)
                    .shadow(color: .black.opacity(0.28), radius: 5, y: 1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Text(subtitleLabel)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(DesignTokens.secondaryText)
                    .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                    .lineLimit(1)
            }
            .frame(width: dateRailWidth, alignment: .center)
            .wheelElementVisualEffect(role: .label, viewportSize: viewportSize, reduceMotion: reduceMotion)

            // Right card: 3 center cards stay razor crisp while edge-cropped cards blur smoothly
            ArcCardFace(
                card: card,
                maxWidth: cardMaxWidth,
                maxHeight: cardMaxHeight,
                deleteDragX: dragX,
                enablesTouchEffect: true
            )
            .matchedTransitionSource(id: card.id, in: zoomNamespace)
            .frame(width: cardAreaWidth, alignment: .center)
            .scaleEffect(dragX > 12 ? 1.02 : 1.0)
            .offset(x: dragX)
            .rotationEffect(.degrees(Double(dragX) / 26))
            .animation(.spring(response: 0.25, dampingFraction: 0.78), value: dragX > 12)
            .gesture(
                HorizontalRightPanGesture(
                    onChanged: { translationX in
                        guard !isRemoving else { return }
                        dragX = translationX >= 0 ? translationX : translationX * 0.25
                        onDragProgress(min(1, max(0, Double(dragX) / 110)))
                    },
                    onEnded: { translationX, velocityX in
                        guard !isRemoving else { return }
                        if translationX > 78 || (translationX > 18 && velocityX > 550) {
                            isRemoving = true
                            withAnimation(.easeIn(duration: 0.18)) {
                                dragX = 520
                            } completion: {
                                onRemoveToDelete()
                            }
                        } else {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.76)) {
                                dragX = 0
                            }
                            onDragProgress(0)
                        }
                    }
                )
            )
            .onTapGesture {
                guard !isRemoving, dragX == 0 else { return }
                onTapCard()
            }
            .wheelElementVisualEffect(role: .card, viewportSize: viewportSize, reduceMotion: reduceMotion)
            .accessibilityAction(named: "Set aside to delete") {
                onRemoveToDelete()
            }
            .accessibilityAction(named: card.isStack ? "Inspect similar group" : "Inspect") {
                onTapCard()
            }
        }
        .padding(.leading, leftPadding)
        .padding(.trailing, rightPadding)
    }
}

/// UIKit pan recognizer locked strictly to horizontal swipes so vertical wheel scrolling stays 100% native.
private struct HorizontalRightPanGesture: UIGestureRecognizerRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.15
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {}

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view)
        let velocity = recognizer.velocity(in: recognizer.view)
        switch recognizer.state {
        case .began, .changed:
            onChanged(translation.x)
        case .ended, .cancelled, .failed:
            onEnded(translation.x, velocity.x)
        default:
            break
        }
    }
}

// MARK: - Screen 2 Card Face

struct ArcCardFace: View {
    let card: PhotoCard
    var maxWidth: CGFloat = 220
    var maxHeight: CGFloat = 258
    var deleteDragX: CGFloat = 0
    var enablesTouchEffect: Bool = false

    static func cardSize(for card: PhotoCard, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        let w = CGFloat(card.best.asset.pixelWidth)
        let h = CGFloat(card.best.asset.pixelHeight)
        let rawRatio = (w > 0 && h > 0) ? (w / h) : (4.0 / 3.0)
        let ratio = min(2.0, max(0.56, rawRatio))

        // Balanced visual footprint matching the FlipYear reference while preserving natural aspect ratio
        let targetArea = maxWidth * maxHeight * 0.93
        var width = sqrt(targetArea * ratio)
        var height = sqrt(targetArea / ratio)

        if width > maxWidth {
            width = maxWidth
            height = width / ratio
        }
        if height > maxHeight {
            height = maxHeight
            width = height * ratio
        }
        return CGSize(width: max(112, width), height: max(106, height))
    }

    private var cardSize: CGSize {
        Self.cardSize(for: card, maxWidth: maxWidth, maxHeight: maxHeight)
    }

    private var accessibilityDescription: Text {
        let item = card.best
        let dateString = item.date.formatted(date: .abbreviated, time: .shortened)
        var parts: [String] = []
        if card.isStack {
            parts.append(String(localized: "Stack of \(card.items.count) similar shots"))
        } else {
            parts.append(item.shortMediaLabel)
        }
        if item.isFavorite { parts.append(String(localized: "Favorite")) }
        if let dur = item.durationText { parts.append(dur) }
        parts.append(dateString)
        return Text(parts.joined(separator: ", "))
    }

    var body: some View {
        let item = card.best
        let size = cardSize
        let radius = DesignTokens.photoCardCornerRadius
        let dragProgress = min(1.0, max(0.0, Double(deleteDragX - 14) / 86.0))

        ZStack {
            if card.isStack {
                // Layered frosted glass stack backplates composited offscreen via .drawingGroup()
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(.white.opacity(0.20))
                        .overlay {
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(.white.opacity(0.24), lineWidth: 0.75)
                        }
                        .frame(width: size.width, height: size.height)
                        .rotationEffect(.degrees(5.5))
                        .offset(x: 9, y: -6)

                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(.white.opacity(0.14))
                        .overlay {
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(.white.opacity(0.20), lineWidth: 0.75)
                        }
                        .frame(width: size.width, height: size.height)
                        .rotationEffect(.degrees(-4.5))
                        .offset(x: -6, y: 5)
                }
                .drawingGroup()
                .opacity(1.0 - dragProgress * 0.75)
            }

            AssetImageView(asset: item.asset, size: size)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if card.isStack || item.isFavorite {
                        StarCircularBadge()
                            .padding(10)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 6) {
                        if card.isStack {
                            pillBadge(LocalizedStringKey("\(card.items.count)"), "square.on.square")
                        }
                        if item.isScreenshot {
                            pillBadge("Screenshot", nil)
                        } else if item.isScreenRecording {
                            pillBadge("Recording", "record.circle")
                        } else if item.isVideo {
                            pillBadge(LocalizedStringKey(item.durationText ?? "0:00"), "play.fill")
                        } else if item.isLivePhoto {
                            pillBadge("LIVE", "livephoto")
                        }
                    }
                    .padding(10)
                }
                .overlay {
                    if deleteDragX > 14 {
                        ZStack {
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.red.opacity(0.42 * dragProgress),
                                            Color.red.opacity(0.24 * dragProgress)
                                        ],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )

                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(Color.red.opacity(0.88 * dragProgress), lineWidth: 1.75)

                            HStack(spacing: 5) {
                                Image(systemName: "trash.fill")
                                Text("Delete")
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.red.gradient, in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(.white.opacity(0.32), lineWidth: 0.75)
                            }
                            .shadow(color: .black.opacity(0.32), radius: 8, y: 3)
                            .scaleEffect(0.88 + 0.12 * dragProgress)
                            .opacity(dragProgress)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                        .allowsHitTesting(false)
                    }
                }
                .folioTouchFeedback(cornerRadius: radius, isEnabled: enablesTouchEffect && deleteDragX <= 6)
                .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityHint(
            card.isStack
            ? Text("Swipe right to remove others and keep best, or tap to review all \(card.items.count) photos.")
            : Text("Swipe right to mark for deletion, or tap to inspect.")
        )
    }

    private func pillBadge(_ text: LocalizedStringKey, _ icon: String?) -> some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
            }
            Text(text)
                .monospacedDigit()
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
    }
}

private struct StarCircularBadge: View {
    var body: some View {
        Image(systemName: "star.fill")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.yellow)
            .frame(width: 28, height: 28)
            .background(Color(white: 0.32).opacity(0.82), in: Circle())
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
    }
}

// MARK: - Screen 3: Group Detail View (Two-Column Staggered Tilted Cascade)

struct GroupDetailView: View {
    let card: PhotoCard
    let session: CleanupSession
    let zoomNamespace: Namespace.ID

    @Environment(PhotoLibraryService.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    @State private var selectedDeleteIDs: Set<String> = []
    @State private var previewTarget: PreviewSelection?
    @State private var isDeleting = false

    private struct PreviewSelection: Identifiable, Hashable {
        let id: String
    }

    private var liveCard: PhotoCard {
        session.cards.first(where: { $0.id == card.id }) ?? card
    }

    private var dateLabel: String {
        let c = Calendar.current.dateComponents([.month, .day], from: liveCard.date)
        return "\(c.month ?? 1).\(c.day ?? 1)"
    }

    private var totalBytes: Int64 {
        if let size = session.totalCardSize(liveCard) {
            return size
        }
        return liveCard.items.reduce(Int64(0)) { $0 + (session.itemBytes[$1.id] ?? 0) }
    }

    private var targetDeleteItems: [PhotoItem] {
        if !selectedDeleteIDs.isEmpty {
            return liveCard.items.filter { selectedDeleteIDs.contains($0.id) }
        }
        return liveCard.items.filter { $0.id != liveCard.bestID }
    }

    private var targetDeleteBytes: Int64 {
        targetDeleteItems.reduce(Int64(0)) { $0 + (session.itemBytes[$1.id] ?? 0) }
    }

    private var leftColumnItems: [(offset: Int, element: PhotoItem)] {
        liveCard.items.enumerated().filter { $0.offset.isMultiple(of: 2) }
    }

    private var rightColumnItems: [(offset: Int, element: PhotoItem)] {
        liveCard.items.enumerated().filter { !$0.offset.isMultiple(of: 2) }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            DesignTokens.wheelBackdrop.ignoresSafeArea()

            // Right staggered two-column tilted cascade
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 10) {
                    LazyVStack(spacing: 12) {
                        ForEach(leftColumnItems, id: \.element.id) { entry in
                            cascadeTile(item: entry.element, index: entry.offset)
                        }
                    }

                    LazyVStack(spacing: 12) {
                        ForEach(rightColumnItems, id: \.element.id) { entry in
                            cascadeTile(item: entry.element, index: entry.offset)
                        }
                    }
                    .padding(.top, 42)
                }
                .padding(.leading, 146)
                .padding(.trailing, 14)
                .padding(.top, 78)
                .padding(.bottom, 110)
            }
            .scrollIndicators(.hidden)

            // Fixed left indicator arrow + date + total size rail
            HStack(spacing: 12) {
                FocusArrow()

                VStack(alignment: .center, spacing: 3) {
                    Text(dateLabel)
                        .font(DesignTokens.serifDisplay(40))
                        .tracking(-0.5)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    if totalBytes > 0 {
                        Text(Bytes.string(totalBytes))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(DesignTokens.secondaryText)
                    } else {
                        Text("^[\(liveCard.items.count) photo](inflect: true)")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(DesignTokens.secondaryText)
                    }

                    if !selectedDeleteIDs.isEmpty {
                        Text("\(selectedDeleteIDs.count) marked")
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.red.opacity(0.95))
                            .padding(.top, 2)
                    } else {
                        Text("Tap to slide")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.58))
                            .padding(.top, 2)
                    }
                }
                .frame(width: 96)
            }
            .allowsHitTesting(false)
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .overlay(alignment: .top) {
            HStack(spacing: 10) {
                Button {
                    HapticsEngine.shared.tapOpen()
                    dismiss()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.subheadline.weight(.semibold))
                        Text(dateLabel)
                            .font(.headline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: DesignTokens.minTapTarget)
                }
                .buttonStyle(FolioTactileButtonStyle())
                .folioGlassPill()
                .accessibilityLabel(Text("Back to \(dateLabel)"))

                Spacer()

                if liveCard.items.count > 1 {
                    Button {
                        HapticsEngine.shared.selectionForce()
                        withAnimation(.snappy) {
                            if selectedDeleteIDs.isEmpty {
                                selectedDeleteIDs = Set(liveCard.items.filter { $0.id != liveCard.bestID }.map(\.id))
                            } else {
                                selectedDeleteIDs.removeAll()
                            }
                        }
                    } label: {
                        Image(systemName: selectedDeleteIDs.isEmpty ? "checklist.checked" : "xmark.circle")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: DesignTokens.minTapTarget, height: DesignTokens.minTapTarget)
                    }
                    .buttonStyle(FolioTactileButtonStyle())
                    .folioGlassCircle()
                    .accessibilityLabel(selectedDeleteIDs.isEmpty ? "Select non-best photos" : "Clear selection")
                }

                Button {
                    HapticsEngine.shared.tapOpen()
                    let startID = liveCard.items.first(where: { $0.id == liveCard.bestID })?.id ?? liveCard.items.first?.id
                    if let startID {
                        previewTarget = PreviewSelection(id: startID)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.stack.fill")
                            .font(.caption.weight(.semibold))
                        Text("Slide All")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: DesignTokens.minTapTarget)
                }
                .buttonStyle(FolioTactileButtonStyle())
                .folioGlassPill()
                .accessibilityLabel("Preview all photos by sliding")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .safeAreaInset(edge: .bottom) {
            if liveCard.items.count > 1 {
                bottomActionBar
            }
        }
        .fullScreenCover(item: $previewTarget) { selection in
            GroupGalleryPreviewSheet(
                items: liveCard.items,
                bestID: liveCard.bestID,
                initialID: selection.id,
                itemBytes: session.itemBytes,
                selectedDeleteIDs: $selectedDeleteIDs,
                onKeepOnly: { keeper in
                    HapticsEngine.shared.deleteFeedback()
                    session.resolveStack(liveCard, keeping: keeper.id)
                    previewTarget = nil
                    dismiss()
                },
                onDeleteMarked: {
                    await deleteTargetPhotos()
                }
            )
        }
        .task(id: liveCard.id) {
            let previewPx = CGSize(width: 960 * displayScale / 2, height: 1280 * displayScale / 2)
            library.warmWheelThumbnails(for: liveCard.items.map(\.id), pixelSize: previewPx)
        }
    }

    @ViewBuilder
    private func cascadeTile(item: PhotoItem, index: Int) -> some View {
        let isBest = item.id == liveCard.bestID || item.isFavorite
        let isSelected = selectedDeleteIDs.contains(item.id)
        let isReduceMotion = reduceMotion
        let tilts: [Double] = [-4.2, 3.8, 3.2, -4.5, -3.0, 4.6, -3.6, 3.4]
        let baseTilt = isReduceMotion ? 0.0 : tilts[index % tilts.count]
        let w = CGFloat(item.asset.pixelWidth)
        let h = CGFloat(item.asset.pixelHeight)
        let ratio = (w > 0 && h > 0) ? min(2.2, max(0.42, w / h)) : 0.78
        let tileBytes = session.itemBytes[item.id]

        AssetImageView(asset: item.asset, size: CGSize(width: 160, height: 160 / ratio))
            .aspectRatio(ratio, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.detailCardCornerRadius, style: .continuous))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: DesignTokens.detailCardCornerRadius, style: .continuous)
                        .fill(.red.opacity(0.24))
                        .overlay {
                            RoundedRectangle(cornerRadius: DesignTokens.detailCardCornerRadius, style: .continuous)
                                .strokeBorder(Color.red, lineWidth: 3)
                        }
                }
            }
            .overlay(alignment: .topLeading) {
                if isBest {
                    StarCircularBadge()
                        .padding(8)
                }
            }
            .overlay(alignment: .topTrailing) {
                Button {
                    toggleSelection(for: item.id)
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3.weight(.semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(
                            isSelected ? Color.white : Color.white.opacity(0.85),
                            isSelected ? Color.red : Color.black.opacity(0.35)
                        )
                        .frame(width: DesignTokens.minTapTarget, height: DesignTokens.minTapTarget)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(isSelected ? "Deselect photo for deletion" : "Select photo for deletion"))
            }
            .overlay(alignment: .bottomLeading) {
                if let tileBytes, tileBytes > 0 {
                    HStack(spacing: 4) {
                        if item.isVideo {
                            Image(systemName: "play.fill")
                                .font(.system(size: 8, weight: .bold))
                        }
                        Text(Bytes.string(tileBytes))
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(7)
                } else if let dur = item.durationText {
                    Label(dur, systemImage: "play.fill")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(7)
                }
            }
            .rotationEffect(.degrees(baseTilt))
            .visualEffect { content, proxy in
                let frame = proxy.frame(in: .scrollView(axis: .vertical))
                let bounds = proxy.bounds(of: .scrollView(axis: .vertical)) ?? CGRect(x: 0, y: 0, width: 393, height: 852)
                let norm = Double(frame.midY - bounds.midY) / max(320.0, Double(bounds.height) * 0.65)
                let drumTilt = isReduceMotion ? 0.0 : max(-5.0, min(5.0, norm * 3.5))
                let fade = isReduceMotion ? 1.0 : max(0.65, 1.0 - abs(norm) * 0.22)
                return content
                    .rotationEffect(.degrees(drumTilt))
                    .opacity(fade)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                HapticsEngine.shared.tapOpen()
                previewTarget = PreviewSelection(id: item.id)
            }
            .onLongPressGesture(minimumDuration: 0.35) {
                toggleSelection(for: item.id)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("\(isBest ? "Best shot, " : "")\(item.shortMediaLabel)"))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var bottomActionBar: some View {
        HStack(spacing: 10) {
            Button {
                HapticsEngine.shared.deleteFeedback()
                session.resolveStack(liveCard, keeping: liveCard.bestID)
                dismiss()
            } label: {
                Text("Keep Best")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(height: DesignTokens.minTapTarget)
            }
            .buttonStyle(.plain)
            .folioGlassPill()
            .disabled(isDeleting)

            Button {
                Task { await deleteTargetPhotos() }
            } label: {
                let count = targetDeleteItems.count
                let sizeStr = targetDeleteBytes > 0 ? ", \(Bytes.string(targetDeleteBytes))" : ""
                Text(selectedDeleteIDs.isEmpty
                     ? "Delete Others (\(count)\(sizeStr))"
                     : "Delete Selected (\(count)\(sizeStr))")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
                    .frame(height: DesignTokens.minTapTarget)
                    .padding(.horizontal, 14)
            }
            .buttonStyle(.plain)
            .folioGlassPill()
            .disabled(isDeleting || targetDeleteItems.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private func toggleSelection(for id: String) {
        HapticsEngine.shared.selectionForce()
        withAnimation(.snappy) {
            if selectedDeleteIDs.contains(id) {
                selectedDeleteIDs.remove(id)
            } else {
                selectedDeleteIDs.insert(id)
            }
        }
    }

    private func deleteTargetPhotos() async {
        let items = targetDeleteItems
        guard !items.isEmpty else { return }
        isDeleting = true
        let succeeded = await session.deleteDirectly(items)
        isDeleting = false
        if succeeded {
            HapticsEngine.shared.deleteFeedback()
            selectedDeleteIDs.removeAll()
            if liveCard.items.count <= 1 || !session.cards.contains(where: { $0.id == liveCard.id }) {
                previewTarget = nil
                dismiss()
            }
        }
    }
}

// MARK: - Media Previews (Swipeable Group Gallery + Single Zoom Preview)

private struct GroupGalleryPreviewSheet: View {
    let items: [PhotoItem]
    let bestID: String
    let initialID: String
    let itemBytes: [String: Int64]
    @Binding var selectedDeleteIDs: Set<String>
    let onKeepOnly: (PhotoItem) -> Void
    let onDeleteMarked: () async -> Void

    @Environment(PhotoLibraryService.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale

    @State private var activeID: String
    @State private var activeVideoPlayer: AVPlayer?
    @State private var playingVideoID: String?
    @State private var isDeleting = false

    init(
        items: [PhotoItem],
        bestID: String,
        initialID: String,
        itemBytes: [String: Int64],
        selectedDeleteIDs: Binding<Set<String>>,
        onKeepOnly: @escaping (PhotoItem) -> Void,
        onDeleteMarked: @escaping () async -> Void
    ) {
        self.items = items
        self.bestID = bestID
        self.initialID = initialID
        self.itemBytes = itemBytes
        self._selectedDeleteIDs = selectedDeleteIDs
        self.onKeepOnly = onKeepOnly
        self.onDeleteMarked = onDeleteMarked
        self._activeID = State(initialValue: items.contains(where: { $0.id == initialID }) ? initialID : (items.first?.id ?? ""))
    }

    private var currentIndex: Int {
        items.firstIndex(where: { $0.id == activeID }) ?? 0
    }

    private var currentItem: PhotoItem? {
        items.first(where: { $0.id == activeID }) ?? items.first
    }

    var body: some View {
        ZStack {
            DesignTokens.themeStageBackground()

            TabView(selection: $activeID) {
                ForEach(items) { item in
                    slideContent(for: item)
                        .tag(item.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            .onChange(of: activeID) { _, newID in
                HapticsEngine.shared.selectionTick()
                if playingVideoID != newID {
                    activeVideoPlayer?.pause()
                    activeVideoPlayer = nil
                    playingVideoID = nil
                }
                warmAdjacentSlides()
            }

            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomDock
            }
        }
        .preferredColorScheme(.dark)
        .task {
            warmAdjacentSlides()
        }
        .onDisappear {
            activeVideoPlayer?.pause()
            activeVideoPlayer = nil
        }
    }

    @ViewBuilder
    private func slideContent(for item: PhotoItem) -> some View {
        if item.isVideo {
            ZStack {
                if playingVideoID == item.id, let player = activeVideoPlayer {
                    VideoPlayer(player: player)
                        .ignoresSafeArea()
                } else {
                    AssetImageView(asset: item.asset, size: CGSize(width: 1100, height: 1500), fit: true)
                        .ignoresSafeArea()
                    Button {
                        Task { await startVideo(for: item) }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(.black.opacity(0.42))
                                .background(.ultraThinMaterial, in: Circle())
                            Circle()
                                .strokeBorder(.white.opacity(0.38), lineWidth: 1)
                            Image(systemName: "play.fill")
                                .font(.title.weight(.semibold))
                                .foregroundStyle(.white)
                                .offset(x: 2)
                        }
                        .frame(width: 68, height: 68)
                        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                    }
                    .buttonStyle(FolioTactileButtonStyle())
                    .accessibilityLabel("Play video")
                }
            }
        } else {
            ZoomablePhotoSlide(asset: item.asset)
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                HapticsEngine.shared.tapOpen()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: DesignTokens.minTapTarget, height: DesignTokens.minTapTarget)
            }
            .buttonStyle(FolioTactileButtonStyle())
            .folioGlassCircle()
            .accessibilityLabel("Close preview")

            Spacer()

            if let item = currentItem {
                let isBest = item.id == bestID
                let bytes = itemBytes[item.id] ?? 0
                VStack(spacing: 1) {
                    HStack(spacing: 6) {
                        if isBest {
                            HStack(spacing: 3) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 10, weight: .bold))
                                Text("Best")
                                    .font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(.yellow)
                        }

                        Text("\(currentIndex + 1) of \(items.count)")
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)

                        if item.isFavorite {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.pink)
                        }
                    }

                    let dims = "\(item.asset.pixelWidth)×\(item.asset.pixelHeight)"
                    let meta = bytes > 0 ? "\(Bytes.string(bytes)) · \(dims)" : dims
                    Text(meta)
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.76))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .folioGlassPill()
            }

            Spacer()

            // Balance the leading close circle
            Color.clear
                .frame(width: DesignTokens.minTapTarget, height: DesignTokens.minTapTarget)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var bottomDock: some View {
        VStack(spacing: 12) {
            if items.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(items) { item in
                                let isActive = item.id == activeID
                                let isBest = item.id == bestID
                                let isMarked = selectedDeleteIDs.contains(item.id)
                                Button {
                                    HapticsEngine.shared.selectionForce()
                                    withAnimation(.snappy) {
                                        activeID = item.id
                                    }
                                } label: {
                                    ZStack {
                                        AssetImageView(asset: item.asset, size: CGSize(width: 110, height: 132))
                                            .frame(width: isActive ? 50 : 44, height: isActive ? 60 : 54)
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .strokeBorder(
                                                        isMarked ? Color.red : (isActive ? Color.white : Color.white.opacity(0.24)),
                                                        lineWidth: isActive ? 2.2 : (isMarked ? 1.8 : 0.7)
                                                    )
                                            }
                                            .overlay {
                                                if isMarked {
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .fill(.red.opacity(0.26))
                                                }
                                            }
                                            .overlay(alignment: .topLeading) {
                                                if isBest {
                                                    Image(systemName: "star.fill")
                                                        .font(.system(size: 8.5, weight: .bold))
                                                        .foregroundStyle(.yellow)
                                                        .padding(3)
                                                        .background(.black.opacity(0.55), in: Circle())
                                                        .padding(3)
                                                }
                                            }
                                            .overlay(alignment: .topTrailing) {
                                                if isMarked {
                                                    Image(systemName: "trash.fill")
                                                        .font(.system(size: 8, weight: .bold))
                                                        .foregroundStyle(.white)
                                                        .padding(3.5)
                                                        .background(.red, in: Circle())
                                                        .padding(3)
                                                }
                                            }
                                    }
                                    .frame(width: 52, height: 62)
                                }
                                .buttonStyle(.plain)
                                .id(item.id)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: activeID) { _, newID in
                        withAnimation(.snappy) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                    .onAppear {
                        proxy.scrollTo(activeID, anchor: .center)
                    }
                }
                .frame(height: 64)
            }

            if let item = currentItem {
                let isMarked = selectedDeleteIDs.contains(item.id)
                HStack(spacing: 10) {
                    Button {
                        HapticsEngine.shared.selectionForce()
                        withAnimation(.snappy) {
                            if isMarked {
                                selectedDeleteIDs.remove(item.id)
                            } else {
                                selectedDeleteIDs.insert(item.id)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isMarked ? "checkmark.circle.fill" : "trash")
                                .font(.subheadline.weight(.semibold))
                            Text(isMarked ? "Marked" : "Mark Delete")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(isMarked ? .red : .white)
                        .padding(.horizontal, 16)
                        .frame(height: DesignTokens.minTapTarget)
                    }
                    .buttonStyle(.plain)
                    .folioGlassPill()

                    if selectedDeleteIDs.isEmpty {
                        Button {
                            onKeepOnly(item)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DesignTokens.primaryAmber)
                                Text("Keep Only This")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: DesignTokens.minTapTarget)
                            .padding(.horizontal, 14)
                        }
                        .buttonStyle(.plain)
                        .folioGlassPill()
                    } else {
                        Button {
                            Task {
                                isDeleting = true
                                await onDeleteMarked()
                                isDeleting = false
                            }
                        } label: {
                            let markedBytes = items
                                .filter { selectedDeleteIDs.contains($0.id) }
                                .reduce(Int64(0)) { $0 + (itemBytes[$1.id] ?? 0) }
                            let sizePart = markedBytes > 0 ? ", \(Bytes.string(markedBytes))" : ""
                            Text(isDeleting ? "Deleting…" : "Delete Marked (\(selectedDeleteIDs.count)\(sizePart))")
                                .font(.subheadline.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(.red)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                                .frame(maxWidth: .infinity)
                                .frame(height: DesignTokens.minTapTarget)
                                .padding(.horizontal, 14)
                        }
                        .buttonStyle(.plain)
                        .folioGlassPill()
                        .disabled(isDeleting)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 12)
        .background(
            LinearGradient(
                colors: [.clear, .black.opacity(0.55), .black.opacity(0.75)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private func startVideo(for item: PhotoItem) async {
        if let playerItem = await library.playerItem(for: item.asset) {
            let avPlayer = AVPlayer(playerItem: playerItem)
            activeVideoPlayer = avPlayer
            playingVideoID = item.id
            avPlayer.play()
        }
    }

    private func warmAdjacentSlides() {
        guard !items.isEmpty else { return }
        let idx = currentIndex
        var nearby: [String] = []
        for offset in -2...2 {
            let i = idx + offset
            if i >= 0 && i < items.count {
                nearby.append(items[i].id)
            }
        }
        let px = CGSize(width: 550 * displayScale, height: 750 * displayScale)
        library.warmWheelThumbnails(for: nearby, pixelSize: px)
    }
}

private struct ZoomablePhotoSlide: View {
    let asset: PHAsset

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            AssetImageView(asset: asset, size: CGSize(width: 1100, height: 1500), fit: true)
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(scale)
                .offset(offset)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                        if scale > 1.05 {
                            scale = 1.0
                            lastScale = 1.0
                            offset = .zero
                            lastOffset = .zero
                        } else {
                            scale = 2.4
                            lastScale = 2.4
                        }
                    }
                }
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            let next = min(4.0, max(1.0, lastScale * value.magnification))
                            scale = next
                            if next <= 1.01 {
                                offset = .zero
                                lastOffset = .zero
                            }
                        }
                        .onEnded { _ in
                            lastScale = scale
                            if scale <= 1.02 {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    scale = 1.0
                                    lastScale = 1.0
                                    offset = .zero
                                    lastOffset = .zero
                                }
                            }
                        }
                )
                .simultaneousGesture(
                    scale > 1.02 ?
                    DragGesture()
                        .onChanged { value in
                            offset = CGSize(
                                width: lastOffset.width + value.translation.width,
                                height: lastOffset.height + value.translation.height
                            )
                        }
                        .onEnded { _ in
                            lastOffset = offset
                        } : nil
                )
        }
        .ignoresSafeArea()
    }
}

struct QuickPreviewSheet: View {
    let item: PhotoItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                DesignTokens.themeStageBackground()
                ZoomablePhotoSlide(asset: item.asset)
            }
            .navigationTitle(item.date.formatted(date: .abbreviated, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct VideoPlayerSheet: View {
    let item: PhotoItem

    @Environment(PhotoLibraryService.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            ZStack {
                DesignTokens.themeStageBackground()
                if let player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea(edges: .bottom)
                } else if failed {
                    ContentUnavailableView("Couldn’t Load Video", systemImage: "video.slash")
                        .foregroundStyle(.white)
                } else {
                    WheelLoadingStageView(
                        title: String(localized: "Loading Video"),
                        message: String(localized: "Preparing playback…"),
                        progress: nil
                    )
                }
            }
            .navigationTitle(item.date.formatted(date: .abbreviated, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
            .task {
                if let playerItem = await library.playerItem(for: item.asset) {
                    let avPlayer = AVPlayer(playerItem: playerItem)
                    player = avPlayer
                    avPlayer.play()
                } else {
                    failed = true
                }
            }
            .onDisappear {
                player?.pause()
            }
        }
    }
}

// MARK: - Interactive Cleanup Tour Guide

private struct CleanupTourOverlay: View {
    @Binding var step: Int
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let totalSteps = 3

    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.03, blue: 0.14)
                .opacity(0.58)
                .background(.ultraThinMaterial.opacity(0.45))
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            VStack(spacing: 20) {
                HStack {
                    HStack(spacing: 6) {
                        ForEach(0..<totalSteps, id: \.self) { index in
                            Capsule()
                                .fill(index == step ? Color.white : Color.white.opacity(0.32))
                                .frame(width: index == step ? 24 : 8, height: 5)
                        }
                    }
                    .animation(.snappy, value: step)

                    Spacer()

                    Button("Skip", action: onDismiss)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.82))
                }

                tourVisual
                    .frame(height: 174)

                VStack(spacing: 8) {
                    Text(stepTitle)
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)

                    Text(stepDescription)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.82))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)

                HStack(spacing: 10) {
                    if step > 0 {
                        Button {
                            HapticsEngine.shared.selectionForce()
                            withAnimation(.smooth) { step -= 1 }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 50, height: 50)
                                .background(.white.opacity(0.14), in: Circle())
                                .overlay {
                                    Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.75)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Previous tip")
                    }

                    Button {
                        HapticsEngine.shared.tapOpen()
                        if step < totalSteps - 1 {
                            withAnimation(.smooth) { step += 1 }
                        } else {
                            onDismiss()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(step == totalSteps - 1 ? "Start Cleaning" : "Next")
                                .font(.headline.weight(.semibold))
                            Image(systemName: "arrow.right")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(DesignTokens.onboardingDeepIndigo)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(.white, in: Capsule())
                        .shadow(color: .black.opacity(0.20), radius: 10, y: 4)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(22)
            .background {
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                DesignTokens.primaryCobalt.opacity(0.84),
                                DesignTokens.primaryViolet.opacity(0.82),
                                DesignTokens.primaryMagenta.opacity(0.82)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 30, style: .continuous)
                            .strokeBorder(.white.opacity(0.32), lineWidth: 1)
                    }
            }
            .padding(.horizontal, 24)
            .shadow(color: .black.opacity(0.40), radius: 28, y: 12)
        }
    }

    private var stepTitle: LocalizedStringKey {
        switch step {
        case 0: "Swipe Right to Delete"
        case 1: "Tap Stacks to Compare"
        default: "Safe Review & Undo"
        }
    }

    private var stepDescription: LocalizedStringKey {
        switch step {
        case 0: "Drag any photo or stack to the right to mark it for deletion. Scroll vertically to browse."
        case 1: "Similar shots group automatically with a ★ on the best shot. Tap any stack to open and pick keepers."
        default: "Nothing is permanently deleted until you tap Delete at the bottom. Shake or tap Undo anytime."
        }
    }

    @ViewBuilder
    private var tourVisual: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = reduceMotion ? 0.45 : (context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2) / 2.2)
            let wave = 0.5 - 0.5 * cos(t * .pi * 2.0)

            ZStack {
                if step == 0 {
                    // Animated card swiping right to delete
                    let slideX: CGFloat = wave * 76
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.white.opacity(0.10))
                        .overlay {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(.white.opacity(0.20), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        }
                        .frame(width: 118, height: 136)
                        .offset(x: -16)

                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [DesignTokens.primaryCoral, DesignTokens.primaryAmber],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay {
                            if wave > 0.25 {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .fill(.red.opacity(0.28 * wave))
                            }
                        }
                        .overlay {
                            Image(systemName: "photo.fill")
                                .font(.system(size: 32, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                        }
                        .overlay(alignment: .leading) {
                            Label("Delete", systemImage: "trash.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(.red.gradient, in: Capsule())
                                .padding(8)
                                .opacity(min(1, max(0, (wave - 0.2) * 1.4)))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(.white.opacity(0.36), lineWidth: 1)
                        }
                        .frame(width: 118, height: 136)
                        .offset(x: -16 + slideX)
                        .rotationEffect(.degrees(Double(slideX) / 16))
                        .shadow(color: .black.opacity(0.26), radius: 12, y: 6)

                    Image(systemName: "hand.point.up.left.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                        .offset(x: -4 + slideX, y: 42)
                } else if step == 1 {
                    // Stacked photo cards with tap ripple
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.white.opacity(0.16))
                        .frame(width: 114, height: 132)
                        .rotationEffect(.degrees(8))
                        .offset(x: 10, y: -4)

                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.white.opacity(0.12))
                        .frame(width: 114, height: 132)
                        .rotationEffect(.degrees(-7))
                        .offset(x: -8, y: 4)

                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [DesignTokens.primaryCobalt, DesignTokens.primaryMagenta],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(.white.opacity(0.38), lineWidth: 1)
                        }
                        .overlay(alignment: .topLeading) {
                            Image(systemName: "star.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.yellow)
                                .frame(width: 24, height: 24)
                                .background(.black.opacity(0.35), in: Circle())
                                .padding(8)
                        }
                        .overlay(alignment: .bottomLeading) {
                            HStack(spacing: 4) {
                                Image(systemName: "square.on.square")
                                Text("3")
                            }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(8)
                        }
                        .frame(width: 114, height: 132)
                        .scaleEffect(1.0 - 0.04 * wave)
                        .shadow(color: .black.opacity(0.26), radius: 12, y: 6)

                    Circle()
                        .stroke(.white.opacity(0.75 * (1.0 - wave)), lineWidth: 2)
                        .frame(width: 28 + 34 * wave, height: 28 + 34 * wave)
                        .offset(x: 10, y: 12)
                } else {
                    // Undo + Bottom Review Delete CTA preview
                    HStack(spacing: 16) {
                        VStack(spacing: 6) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 50, height: 50)
                                .background(.white.opacity(0.18), in: Circle())
                                .overlay {
                                    Circle().strokeBorder(.white.opacity(0.34), lineWidth: 1)
                                }
                                .rotationEffect(.degrees(-14 * wave))
                            Text("Undo")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.84))
                        }

                        VStack(spacing: 6) {
                            VStack(spacing: 1) {
                                Text("Delete 4")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.red)
                                Text("12.4 MB")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.86))
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(.white.opacity(0.18), in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(.white.opacity(0.34), lineWidth: 1)
                            }
                            .scaleEffect(1.0 + 0.04 * wave)

                            Text("Review first")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.84))
                        }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - SwiftUI Previews (Mock States: Empty, Small, Large 5,000 Items)

#Preview("Screen 2 - Empty") {
    NavigationStack {
        MonthCleanupView(month: MonthKey(year: 2026, month: 8))
    }
    .environment(PhotoLibraryService())
    .environment(CleanupStore())
}

#Preview("Screen 2 - Small Mock Wheel") {
    PreviewWheelWrapper.smallMock()
}

#Preview("Screen 2 - Large 5000 Items Stress") {
    PreviewWheelWrapper.stressMock()
}

private struct PreviewWheelWrapper: View {
    let cards: [PhotoCard]
    @State private var focusedID: String?

    static func smallMock() -> some View {
        let baseDate = Date(timeIntervalSince1970: 1_786_000_000)
        var items: [PhotoItem] = []
        for i in 0..<12 {
            items.append(
                PhotoItem(
                    testID: "mock-\(i)",
                    date: baseDate.addingTimeInterval(Double(i) * 86_400),
                    duration: i == 2 ? 15 : 0,
                    isVideo: i == 2,
                    isScreenshot: i == 4
                )
            )
        }
        let cards: [PhotoCard] = [
            PhotoCard(id: "g1", items: [items[0], items[1]], bestID: items[0].id),
            PhotoCard(id: "v1", items: [items[2]], bestID: items[2].id),
            PhotoCard(id: "g2", items: Array(items[5...9]), bestID: items[5].id)
        ]
        return PreviewWheelWrapper(cards: cards)
    }

    static func stressMock() -> some View {
        let baseDate = Date(timeIntervalSince1970: 1_786_000_000)
        let items: [PhotoItem] = (0..<5000).map { i in
            PhotoItem(testID: "stress-\(i)", date: baseDate.addingTimeInterval(Double(i) * 300))
        }
        let cards: [PhotoCard] = items.map { PhotoCard(id: $0.id, items: [$0], bestID: $0.id) }
        return PreviewWheelWrapper(cards: cards)
    }

    var body: some View {
        ZStack {
            DesignTokens.wheelBackdrop.ignoresSafeArea()
            WheelList(items: cards, focusedID: $focusedID) { card, isFocused in
                HStack(spacing: 14) {
                    Text(isFocused ? "8.1" : "8.28")
                        .font(DesignTokens.serifDisplay(isFocused ? 38 : 32))
                        .foregroundStyle(.white)
                        .frame(width: 100)
                    RoundedRectangle(cornerRadius: DesignTokens.cardCornerRadius, style: .continuous)
                        .fill(Color.gray.opacity(0.35))
                        .frame(width: 180, height: 150)
                        .overlay {
                            Text(card.isStack ? "\(card.items.count) similar" : card.id)
                                .foregroundStyle(.white)
                        }
                }
                .padding(.leading, 42)
            }
        }
        .preferredColorScheme(.dark)
    }
}
