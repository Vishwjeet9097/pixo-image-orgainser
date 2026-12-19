import QuartzCore
import SwiftUI

/// Pure, unit-testable math & state mapping for unified spine-hinged page flips.
struct PageFoldMath: Sendable {
    /// Evaluates a unit-interval cubic Bézier curve (defaulting to a crisp fast-out page curve).
    static func cubicBezierY(
        forX x: Double,
        p1x: Double = 0.22,
        p1y: Double = 0.88,
        p2x: Double = 0.30,
        p2y: Double = 1.0
    ) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }

        func sampleX(_ t: Double) -> Double {
            let u = 1.0 - t
            return 3.0 * u * u * t * p1x + 3.0 * u * t * t * p2x + t * t * t
        }

        func sampleDX(_ t: Double) -> Double {
            let u = 1.0 - t
            return 3.0 * u * u * p1x + 6.0 * u * t * (p2x - p1x) + 3.0 * t * t * (1.0 - p2x)
        }

        func sampleY(_ t: Double) -> Double {
            let u = 1.0 - t
            return 3.0 * u * u * t * p1y + 3.0 * u * t * t * p2y + t * t * t
        }

        var t = x
        for _ in 0..<6 {
            let err = sampleX(t) - x
            if abs(err) < 1e-6 { break }
            let dx = sampleDX(t)
            if abs(dx) < 1e-6 { break }
            t = max(0.0, min(1.0, t - err / dx))
        }

        // Bisection safety fallback to guarantee monotonic precision
        var lo = 0.0
        var hi = 1.0
        if abs(sampleX(t) - x) > 1e-4 {
            for _ in 0..<12 {
                let mid = (lo + hi) * 0.5
                if sampleX(mid) < x { lo = mid } else { hi = mid }
            }
            t = (lo + hi) * 0.5
        }

        return max(0.0, min(1.0, sampleY(t)))
    }

    /// True only on the exact transition frame when the folding leaf crosses the 90° vertical midpoint.
    static func didCrossHalfFold(previousProgress: Double, currentProgress: Double) -> Bool {
        abs(previousProgress) < 0.5 && abs(currentProgress) >= 0.5
    }

    /// Maps (isCoverOpen, currentIndex) onto a unified spread index where 0 = Cover and 1...pageCount = Pages.
    static func spreadIndex(isCoverOpen: Bool, currentIndex: Int, pageCount: Int) -> Int {
        guard isCoverOpen, pageCount > 0 else { return 0 }
        return max(1, min(pageCount, currentIndex + 1))
    }

    /// Converts a unified spread index back into (isCoverOpen, currentIndex).
    static func pageState(forSpread spread: Int, pageCount: Int) -> (isCoverOpen: Bool, currentIndex: Int) {
        guard pageCount > 0, spread > 0 else { return (false, 0) }
        return (true, min(pageCount - 1, spread - 1))
    }

    /// Unified spread index supporting an optional Internal Cover Page (`spread 1`) between Cover (`0`) and Months (`2+`).
    static func spreadIndex(
        isCoverOpen: Bool,
        isOnInternalCover: Bool,
        currentIndex: Int,
        pageCount: Int,
        hasInternalCover: Bool
    ) -> Int {
        guard isCoverOpen else { return 0 }
        if hasInternalCover {
            if isOnInternalCover || pageCount == 0 { return 1 }
            return max(2, min(pageCount + 1, currentIndex + 2))
        }
        return spreadIndex(isCoverOpen: isCoverOpen, currentIndex: currentIndex, pageCount: pageCount)
    }

    /// Converts a unified spread index back into `(isCoverOpen, isOnInternalCover, currentIndex)`.
    static func pageState(
        forSpread spread: Int,
        pageCount: Int,
        hasInternalCover: Bool
    ) -> (isCoverOpen: Bool, isOnInternalCover: Bool, currentIndex: Int) {
        guard spread > 0 else { return (false, false, 0) }
        if hasInternalCover {
            if spread == 1 || pageCount == 0 { return (true, true, 0) }
            return (true, false, min(pageCount - 1, spread - 2))
        }
        let legacy = pageState(forSpread: spread, pageCount: pageCount)
        return (legacy.isCoverOpen, false, legacy.currentIndex)
    }

    /// Computes smooth descending spread steps from `startSpread` back to the closed cover (`0`).
    /// Caps intermediate pages so closing from late months stays brisk while always landing smoothly `1 -> 0`.
    static func backwardCloseSequence(from startSpread: Int, maxSteps: Int = 5) -> [Int] {
        guard startSpread > 0 else { return [] }
        let safeMax = max(2, maxSteps)
        if startSpread <= safeMax {
            return Array((0..<startSpread).reversed())
        }
        var sequence: [Int] = []
        let span = Double(startSpread - 1)
        let segments = safeMax - 1
        for step in 1..<segments {
            let candidate = Int((Double(startSpread) - span * Double(step) / Double(segments)).rounded())
            if candidate > 1 && candidate < (sequence.last ?? startSpread) {
                sequence.append(candidate)
            }
        }
        sequence.append(1)
        sequence.append(0)
        return sequence
    }
}

/// 120Hz display-linked curve driver ensuring page-turn haptics fire on the exact vsync frame at 90°.
@MainActor
private final class PageFlipDisplayDriver: NSObject {
    private var displayLink: CADisplayLink?
    private var startTimestamp: CFTimeInterval?
    private var duration: TimeInterval = 0.28
    private var fromValue: Double = 0
    private var toValue: Double = 0
    private var onStep: ((Double) -> Void)?
    private var onComplete: ((Bool) -> Void)?

    func animate(
        from: Double,
        to: Double,
        duration: TimeInterval,
        onStep: @escaping (Double) -> Void,
        onComplete: @escaping (Bool) -> Void
    ) {
        stop()

        guard duration > 0.008 else {
            onStep(to)
            onComplete(true)
            return
        }

        self.fromValue = from
        self.toValue = to
        self.duration = duration
        self.startTimestamp = nil
        self.onStep = onStep
        self.onComplete = onComplete

        let link = CADisplayLink(target: self, selector: #selector(handleFrame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        startTimestamp = nil
        let pendingComplete = onComplete
        onStep = nil
        onComplete = nil
        pendingComplete?(false)
    }

    @objc private nonisolated func handleFrame(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            guard let stepHandler = self.onStep else {
                self.stop()
                return
            }
            let origin: CFTimeInterval
            if let existing = self.startTimestamp {
                origin = existing
            } else {
                origin = link.timestamp
                self.startTimestamp = origin
            }

            let elapsed = max(0.0, link.targetTimestamp - origin)
            let normalized = min(1.0, elapsed / self.duration)
            let eased = PageFoldMath.cubicBezierY(forX: normalized)
            let current = self.fromValue + (self.toValue - self.fromValue) * eased

            stepHandler(current)

            if normalized >= 1.0 {
                let complete = self.onComplete
                self.displayLink?.invalidate()
                self.displayLink = nil
                self.startTimestamp = nil
                self.onStep = nil
                self.onComplete = nil
                complete?(true)
            }
        }
    }
}

/// Unified interruptible 3D spine-hinged page flipper for both Book Cover and Calendar Spreads.
/// Treats Cover as spread 0 and pages 0..<(pageCount) as spreads 1...pageCount so the first page flip
/// shares the exact center-spine physics, lift, lighting, and vsync-locked 90° midpoint haptic as every page turn.
struct PageFlipContainer<CoverView: View, InternalCoverView: View, PageView: View>: View {
    let pageCount: Int
    @Binding var isCoverOpen: Bool
    @Binding var isOnInternalCover: Bool
    @Binding var currentIndex: Int
    @Binding var jumpTargetIndex: Int?
    @Binding var closeBookTrigger: Bool
    var autoFlipFirstPageDelay: TimeInterval? = nil
    var hasInternalCover: Bool = false
    var onBookClosed: (() -> Void)? = nil
    @ViewBuilder let coverContent: () -> CoverView
    @ViewBuilder let internalCoverContent: () -> InternalCoverView
    @ViewBuilder let pageContent: (_ index: Int) -> PageView

    init(
        pageCount: Int,
        isCoverOpen: Binding<Bool>,
        isOnInternalCover: Binding<Bool>,
        currentIndex: Binding<Int>,
        jumpTargetIndex: Binding<Int?>,
        closeBookTrigger: Binding<Bool> = .constant(false),
        autoFlipFirstPageDelay: TimeInterval? = nil,
        onBookClosed: (() -> Void)? = nil,
        @ViewBuilder coverContent: @escaping () -> CoverView,
        @ViewBuilder internalCoverContent: @escaping () -> InternalCoverView,
        @ViewBuilder pageContent: @escaping (_ index: Int) -> PageView
    ) {
        self.pageCount = pageCount
        self._isCoverOpen = isCoverOpen
        self._isOnInternalCover = isOnInternalCover
        self._currentIndex = currentIndex
        self._jumpTargetIndex = jumpTargetIndex
        self._closeBookTrigger = closeBookTrigger
        self.autoFlipFirstPageDelay = autoFlipFirstPageDelay
        self.hasInternalCover = true
        self.onBookClosed = onBookClosed
        self.coverContent = coverContent
        self.internalCoverContent = internalCoverContent
        self.pageContent = pageContent
    }

    init(
        pageCount: Int,
        isCoverOpen: Binding<Bool>,
        currentIndex: Binding<Int>,
        jumpTargetIndex: Binding<Int?>,
        closeBookTrigger: Binding<Bool> = .constant(false),
        autoFlipFirstPageDelay: TimeInterval? = nil,
        onBookClosed: (() -> Void)? = nil,
        @ViewBuilder coverContent: @escaping () -> CoverView,
        @ViewBuilder pageContent: @escaping (_ index: Int) -> PageView
    ) where InternalCoverView == EmptyView {
        self.pageCount = pageCount
        self._isCoverOpen = isCoverOpen
        self._isOnInternalCover = .constant(false)
        self._currentIndex = currentIndex
        self._jumpTargetIndex = jumpTargetIndex
        self._closeBookTrigger = closeBookTrigger
        self.autoFlipFirstPageDelay = autoFlipFirstPageDelay
        self.hasInternalCover = false
        self.onBookClosed = onBookClosed
        self.coverContent = coverContent
        self.internalCoverContent = { EmptyView() }
        self.pageContent = pageContent
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dragProgress: Double = 0
    @State private var isAnimatingFlip = false
    @State private var isClosingToCover = false
    @State private var overrideBackwardTargetSpread: Int?
    @State private var didCrossMidpoint = false
    @State private var didPrepareHapticsForDrag = false
    @State private var didTriggerAutoFlip = false
    @State private var crossfadeOpacity: Double = 1.0
    @State private var jumpTask: Task<Void, Never>?
    @State private var autoFlipTask: Task<Void, Never>?
    @State private var displayDriver = PageFlipDisplayDriver()

    private var totalSpreads: Int {
        hasInternalCover ? max(2, pageCount + 2) : max(1, pageCount + 1)
    }

    private var activeSpreadIndex: Int {
        PageFoldMath.spreadIndex(
            isCoverOpen: isCoverOpen,
            isOnInternalCover: isOnInternalCover,
            currentIndex: currentIndex,
            pageCount: pageCount,
            hasInternalCover: hasInternalCover
        )
    }

    var body: some View {
        GeometryReader { geo in
            let spreadWidth = min(max(264, geo.size.width * 0.83), 348)
            let spreadHeight = spreadWidth / 1.26

            ZStack {
                // Soft table-surface contact shadow beneath the book
                Ellipse()
                    .fill(Color.black.opacity(0.46))
                    .frame(width: spreadWidth * 0.90, height: 32)
                    .blur(radius: 18)
                    .offset(y: spreadHeight * 0.48)
                    .allowsHitTesting(false)

                unifiedBookStage(spreadWidth: spreadWidth, spreadHeight: spreadHeight)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(flipDragGesture(spreadWidth: spreadWidth))
        }
        .accessibilityAdjustableAction { direction in
            handleAccessibilityStep(direction)
        }
        .onChange(of: jumpTargetIndex) { _, target in
            guard let target, !isClosingToCover else { return }
            jumpTargetIndex = nil
            performJump(to: target)
        }
        .onChange(of: closeBookTrigger) { _, shouldClose in
            guard shouldClose else { return }
            closeBookTrigger = false
            performCloseToCover()
        }
        .task(id: pageCount) {
            scheduleAutoFlipIfNeeded()
        }
        .onDisappear {
            autoFlipTask?.cancel()
            jumpTask?.cancel()
            displayDriver.stop()
        }
    }

    // MARK: - Unified Spread Builder (0 = Cover, [1 = Internal Cover], Pages)

    @ViewBuilder
    private func spreadView(at spread: Int, spreadWidth: CGFloat) -> some View {
        if spread <= 0 {
            coverContent()
                .id("book-cover")
                .frame(width: spreadWidth)
        } else if hasInternalCover && (spread == 1 || pageCount == 0) {
            internalCoverContent()
                .id("book-internal-cover")
                .frame(width: spreadWidth)
        } else if pageCount == 0 {
            coverContent()
                .id("book-cover")
                .frame(width: spreadWidth)
        } else {
            let offset = hasInternalCover ? 2 : 1
            let pageIndex = max(0, min(pageCount - 1, spread - offset))
            pageContent(pageIndex)
                .id("spread-\(pageIndex)")
                .frame(width: spreadWidth)
        }
    }

    // MARK: - Unified Stage with Peeking Neighbors & Center-Spine 3D Leaf

    @ViewBuilder
    private func unifiedBookStage(spreadWidth: CGFloat, spreadHeight: CGFloat) -> some View {
        let spread = activeSpreadIndex
        let clampedProgress = max(-1.0, min(1.0, dragProgress))
        let absProgress = abs(clampedProgress)
        let isTurningForward = clampedProgress < -0.001 && spread < totalSpreads - 1
        let isTurningBackward = clampedProgress > 0.001 && spread > 0
        let peekOffset = spreadWidth * 0.11

        ZStack {
            // Peeking left edge (hidden when on closed Cover; smoothly reveals earlier spreads while flipping backward)
            if spread > 0 {
                let prevTarget = max(0, overrideBackwardTargetSpread ?? (spread - 1))
                if isTurningBackward {
                    if prevTarget > 0 {
                        spreadView(at: prevTarget - 1, spreadWidth: spreadWidth)
                            .scaleEffect(0.95)
                            .offset(x: -peekOffset * min(1.0, absProgress * 1.4))
                            .opacity(min(1.0, absProgress * 2.2))
                            .shadow(color: .black.opacity(0.20), radius: 8, y: 4)
                            .allowsHitTesting(false)
                    }
                    spreadView(at: prevTarget, spreadWidth: spreadWidth)
                        .scaleEffect(0.95 + 0.05 * absProgress)
                        .offset(x: -peekOffset * (1.0 - absProgress))
                        .opacity(max(0.0, 1.0 - absProgress * 3.5))
                        .allowsHitTesting(false)
                } else {
                    spreadView(at: spread - 1, spreadWidth: spreadWidth)
                        .scaleEffect(0.95)
                        .offset(x: -peekOffset)
                        .shadow(color: .black.opacity(0.20), radius: 8, y: 4)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard !isAnimatingFlip, !isClosingToCover else { return }
                            autoFlipTask?.cancel()
                            commitTurn(delta: -1)
                        }
                }
            }

            // Peeking right edge (next page — cleanly reveals deeper pages as the current leaf lifts forward)
            if spread < totalSpreads - 1 {
                if spread < totalSpreads - 2 {
                    BookSpreadShape(cornerRadius: 20, spineDip: 6)
                        .fill(Color(white: 0.94))
                        .frame(width: spreadWidth, height: spreadHeight)
                        .scaleEffect(0.90)
                        .offset(x: spreadWidth * 0.135)
                        .allowsHitTesting(false)
                }

                if isTurningForward {
                    if spread + 2 < totalSpreads {
                        spreadView(at: spread + 2, spreadWidth: spreadWidth)
                            .scaleEffect(0.95)
                            .offset(x: peekOffset * min(1.0, absProgress * 1.4))
                            .opacity(min(1.0, absProgress * 2.2))
                            .shadow(color: .black.opacity(0.20), radius: 8, y: 4)
                            .allowsHitTesting(false)
                    }
                    spreadView(at: spread + 1, spreadWidth: spreadWidth)
                        .scaleEffect(0.95 + 0.05 * absProgress)
                        .offset(x: peekOffset * (1.0 - absProgress))
                        .opacity(max(0.0, 1.0 - absProgress * 3.5))
                        .allowsHitTesting(false)
                } else {
                    spreadView(at: spread + 1, spreadWidth: spreadWidth)
                        .scaleEffect(0.95)
                        .offset(x: peekOffset)
                        .shadow(color: .black.opacity(0.20), radius: 8, y: 4)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard !isAnimatingFlip, !isClosingToCover else { return }
                            autoFlipTask?.cancel()
                            commitTurn(delta: 1)
                        }
                }
            }

            // Active spread + center-spine turning leaf
            if reduceMotion || absProgress < 0.001 {
                spreadView(at: spread, spreadWidth: spreadWidth)
                    .opacity(crossfadeOpacity * (1.0 - absProgress * 0.45))
                    .shadow(color: .black.opacity(0.28), radius: 14, y: 8)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard spread == 0, totalSpreads > 1, !isAnimatingFlip, !isClosingToCover else { return }
                        autoFlipTask?.cancel()
                        commitTurn(delta: 1)
                    }
            } else if clampedProgress < 0 {
                if spread < totalSpreads - 1 {
                    forwardFlipLeaf(
                        from: spread,
                        to: spread + 1,
                        progress: -clampedProgress,
                        spreadWidth: spreadWidth
                    )
                } else {
                    spreadView(at: spread, spreadWidth: spreadWidth)
                        .shadow(color: .black.opacity(0.28), radius: 14, y: 8)
                        .rotation3DEffect(
                            .degrees(clampedProgress * 22),
                            axis: (x: 0, y: 1, z: 0),
                            anchor: .center,
                            perspective: 0.5
                        )
                }
            } else {
                if spread > 0 {
                    let prevTarget = max(0, overrideBackwardTargetSpread ?? (spread - 1))
                    backwardFlipLeaf(
                        from: spread,
                        to: prevTarget,
                        progress: clampedProgress,
                        spreadWidth: spreadWidth
                    )
                } else {
                    spreadView(at: spread, spreadWidth: spreadWidth)
                        .shadow(color: .black.opacity(0.28), radius: 14, y: 8)
                        .rotation3DEffect(
                            .degrees(clampedProgress * 22),
                            axis: (x: 0, y: 1, z: 0),
                            anchor: .center,
                            perspective: 0.5
                        )
                }
            }
        }
    }

    @ViewBuilder
    private func forwardFlipLeaf(
        from current: Int,
        to next: Int,
        progress: Double,
        spreadWidth: CGFloat
    ) -> some View {
        let angle = -progress * 180.0
        let arcBell = sin(progress * .pi)
        let leafLift = 1.0 + 0.018 * arcBell
        let gutterShadow = max(0, 0.26 * (1.0 - progress))

        ZStack {
            // Underneath base: Left half = current spread, Right half = next spread
            HStack(spacing: 0) {
                spreadView(at: current, spreadWidth: spreadWidth)
                    .frame(width: spreadWidth * 0.5, alignment: .leading)
                    .clipped()

                spreadView(at: next, spreadWidth: spreadWidth)
                    .frame(width: spreadWidth * 0.5, alignment: .trailing)
                    .clipped()
                    .overlay {
                        LinearGradient(
                            colors: [.black.opacity(gutterShadow), .black.opacity(gutterShadow * 0.25), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .allowsHitTesting(false)
                    }
            }
            .frame(width: spreadWidth)
            .allowsHitTesting(false)

            // Rotating turning leaf around center spine with physical lift, shading, and exact 90° face swap
            Group {
                if angle > -90.0 {
                    spreadView(at: current, spreadWidth: spreadWidth)
                        .overlay(alignment: .trailing) {
                            LinearGradient(
                                colors: [.clear, .black.opacity(arcBell * 0.24)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: spreadWidth * 0.5)
                            .allowsHitTesting(false)
                        }
                        .mask(alignment: .trailing) {
                            Rectangle().frame(width: spreadWidth * 0.5)
                        }
                } else {
                    spreadView(at: next, spreadWidth: spreadWidth)
                        .overlay(alignment: .leading) {
                            LinearGradient(
                                colors: [.black.opacity(arcBell * 0.22), .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: spreadWidth * 0.5)
                            .allowsHitTesting(false)
                        }
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: spreadWidth * 0.5)
                        }
                        .scaleEffect(x: -1, y: 1, anchor: .center)
                }
            }
            .frame(width: spreadWidth)
            .scaleEffect(leafLift, anchor: .center)
            .rotation3DEffect(
                .degrees(angle),
                axis: (x: 0, y: 1, z: 0),
                anchor: .center,
                perspective: 0.48
            )
            .allowsHitTesting(false)
        }
        .opacity(crossfadeOpacity)
    }

    @ViewBuilder
    private func backwardFlipLeaf(
        from current: Int,
        to previous: Int,
        progress: Double,
        spreadWidth: CGFloat
    ) -> some View {
        let angle = progress * 180.0
        let arcBell = sin(progress * .pi)
        let leafLift = 1.0 + 0.018 * arcBell
        let gutterShadow = max(0, 0.26 * (1.0 - progress))

        ZStack {
            // Underneath base: Left half = previous spread, Right half = current spread
            HStack(spacing: 0) {
                spreadView(at: previous, spreadWidth: spreadWidth)
                    .frame(width: spreadWidth * 0.5, alignment: .leading)
                    .clipped()
                    .overlay {
                        LinearGradient(
                            colors: [.clear, .black.opacity(gutterShadow * 0.25), .black.opacity(gutterShadow)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .allowsHitTesting(false)
                    }

                spreadView(at: current, spreadWidth: spreadWidth)
                    .frame(width: spreadWidth * 0.5, alignment: .trailing)
                    .clipped()
            }
            .frame(width: spreadWidth)
            .allowsHitTesting(false)

            // Rotating turning leaf around center spine with physical lift, shading, and exact 90° face swap
            Group {
                if angle < 90.0 {
                    spreadView(at: current, spreadWidth: spreadWidth)
                        .overlay(alignment: .leading) {
                            LinearGradient(
                                colors: [.black.opacity(arcBell * 0.24), .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: spreadWidth * 0.5)
                            .allowsHitTesting(false)
                        }
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: spreadWidth * 0.5)
                        }
                } else {
                    spreadView(at: previous, spreadWidth: spreadWidth)
                        .overlay(alignment: .trailing) {
                            LinearGradient(
                                colors: [.clear, .black.opacity(arcBell * 0.22)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: spreadWidth * 0.5)
                            .allowsHitTesting(false)
                        }
                        .mask(alignment: .trailing) {
                            Rectangle().frame(width: spreadWidth * 0.5)
                        }
                        .scaleEffect(x: -1, y: 1, anchor: .center)
                }
            }
            .frame(width: spreadWidth)
            .scaleEffect(leafLift, anchor: .center)
            .rotation3DEffect(
                .degrees(angle),
                axis: (x: 0, y: 1, z: 0),
                anchor: .center,
                perspective: 0.48
            )
            .allowsHitTesting(false)
        }
        .opacity(crossfadeOpacity)
    }

    // MARK: - Gestures & Frame-Synced Vsync Animations

    private func flipDragGesture(spreadWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                autoFlipTask?.cancel()
                guard !isAnimatingFlip, !isClosingToCover else { return }

                if !didPrepareHapticsForDrag {
                    didPrepareHapticsForDrag = true
                    HapticsEngine.shared.prepare()
                }

                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) >= abs(dy) * 0.85 || abs(dragProgress) > 0.04 else { return }

                let spread = activeSpreadIndex
                var raw = Double(dx) / Double(spreadWidth)
                if raw < 0 && spread >= totalSpreads - 1 {
                    raw *= 0.22
                } else if raw > 0 && spread <= 0 {
                    raw *= 0.22
                }

                let previous = dragProgress
                let next = max(-1.0, min(1.0, raw))
                dragProgress = next

                if !didCrossMidpoint && PageFoldMath.didCrossHalfFold(previousProgress: previous, currentProgress: next) {
                    didCrossMidpoint = true
                    HapticsEngine.shared.pageFlipMid()
                } else if abs(next) < 0.46 {
                    didCrossMidpoint = false
                }
            }
            .onEnded { value in
                didPrepareHapticsForDrag = false
                guard !isAnimatingFlip else { return }

                let spread = activeSpreadIndex
                let progress = dragProgress
                let vx = value.velocity.width

                let canGoNext = progress < 0 && spread < totalSpreads - 1 && (abs(progress) > 0.24 || vx < -420)
                let canGoPrev = progress > 0 && spread > 0 && (abs(progress) > 0.24 || vx > 420)

                if canGoNext {
                    commitTurn(delta: 1)
                } else if canGoPrev {
                    commitTurn(delta: -1)
                } else {
                    didCrossMidpoint = false
                    bounceBackToNeutral()
                }
            }
    }

    private func scheduleAutoFlipIfNeeded() {
        guard let delay = autoFlipFirstPageDelay,
              !didTriggerAutoFlip,
              (hasInternalCover || pageCount > 0),
              !isCoverOpen,
              !isClosingToCover else { return }

        didTriggerAutoFlip = true
        autoFlipTask?.cancel()
        autoFlipTask = Task { @MainActor in
            HapticsEngine.shared.prepare()
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, !isCoverOpen, !isAnimatingFlip, !isClosingToCover, abs(dragProgress) < 0.01 else { return }
            commitTurn(delta: 1, durationOverride: reduceMotion ? 0.16 : 0.38)
        }
    }

    private func bounceBackToNeutral() {
        guard abs(dragProgress) > 0.001 else {
            dragProgress = 0
            return
        }
        isAnimatingFlip = true
        let start = dragProgress
        let duration = reduceMotion ? 0.12 : max(0.14, abs(start) * 0.24)
        displayDriver.animate(from: start, to: 0.0, duration: duration) { value in
            self.dragProgress = value
        } onComplete: { _ in
            self.dragProgress = 0
            self.isAnimatingFlip = false
            self.didCrossMidpoint = false
        }
    }

    private func applySpreadState(_ spread: Int) {
        let state = PageFoldMath.pageState(
            forSpread: spread,
            pageCount: pageCount,
            hasInternalCover: hasInternalCover
        )
        isCoverOpen = state.isCoverOpen
        isOnInternalCover = state.isOnInternalCover
        currentIndex = state.currentIndex
    }

    private func commitTurn(delta: Int, durationOverride: TimeInterval? = nil) {
        let currentSpread = activeSpreadIndex
        let nextSpread = max(0, min(totalSpreads - 1, currentSpread + delta))
        guard nextSpread != currentSpread else {
            bounceBackToNeutral()
            return
        }

        isAnimatingFlip = true
        HapticsEngine.shared.prepare()

        let start = dragProgress
        let target = delta > 0 ? -1.0 : 1.0
        let remaining = max(0.25, abs(target - start))
        let flipDuration = durationOverride ?? (reduceMotion ? 0.14 : max(0.18, min(0.32, remaining * 0.30)))

        displayDriver.animate(from: start, to: target, duration: flipDuration) { value in
            let prev = self.dragProgress
            self.dragProgress = value
            if !self.didCrossMidpoint && !self.reduceMotion && PageFoldMath.didCrossHalfFold(previousProgress: prev, currentProgress: value) {
                self.didCrossMidpoint = true
                HapticsEngine.shared.pageFlipMid()
            }
        } onComplete: { completed in
            if completed {
                self.applySpreadState(nextSpread)
            }
            self.dragProgress = 0
            self.isAnimatingFlip = false
            self.didCrossMidpoint = false
        }
    }

    private func performJump(to targetPageIndex: Int) {
        guard pageCount > 0 else { return }
        autoFlipTask?.cancel()
        jumpTask?.cancel()
        displayDriver.stop()
        HapticsEngine.shared.prepare()

        let clampedPage = max(0, min(pageCount - 1, targetPageIndex))
        let targetSpread = clampedPage + (hasInternalCover ? 2 : 1)
        let startSpread = activeSpreadIndex
        guard targetSpread != startSpread else { return }

        let distance = abs(targetSpread - startSpread)
        if distance <= 3 && !reduceMotion {
            let step = targetSpread > startSpread ? 1 : -1
            jumpTask = Task { @MainActor in
                isAnimatingFlip = true
                var current = startSpread
                for _ in 0..<distance {
                    if Task.isCancelled { break }
                    let next = current + step
                    let targetProg = step > 0 ? -1.0 : 1.0
                    didCrossMidpoint = false

                    let finished = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                        displayDriver.animate(from: 0.0, to: targetProg, duration: 0.17) { value in
                            let prev = self.dragProgress
                            self.dragProgress = value
                            if !self.didCrossMidpoint && PageFoldMath.didCrossHalfFold(previousProgress: prev, currentProgress: value) {
                                self.didCrossMidpoint = true
                                HapticsEngine.shared.pageFlipMid()
                            }
                        } onComplete: { completed in
                            continuation.resume(returning: completed)
                        }
                    }

                    if !finished || Task.isCancelled { break }
                    current = next
                    applySpreadState(current)
                    dragProgress = 0
                    didCrossMidpoint = false
                }
                isAnimatingFlip = false
            }
        } else {
            jumpTask = Task { @MainActor in
                isAnimatingFlip = true
                withAnimation(.easeIn(duration: 0.10)) {
                    crossfadeOpacity = 0.25
                }
                try? await Task.sleep(for: .milliseconds(100))
                if !Task.isCancelled {
                    isCoverOpen = true
                    isOnInternalCover = false
                    currentIndex = clampedPage
                    HapticsEngine.shared.pageFlipMid()
                    withAnimation(.easeOut(duration: 0.16)) {
                        crossfadeOpacity = 1.0
                    }
                }
                isAnimatingFlip = false
            }
        }
    }

    private func performCloseToCover() {
        guard !isClosingToCover else { return }
        autoFlipTask?.cancel()
        jumpTask?.cancel()
        displayDriver.stop()

        let startSpread = activeSpreadIndex
        guard startSpread > 0 else {
            dragProgress = 0
            isAnimatingFlip = false
            onBookClosed?()
            return
        }

        isClosingToCover = true
        isAnimatingFlip = true
        HapticsEngine.shared.prepare()

        if reduceMotion {
            jumpTask = Task { @MainActor in
                withAnimation(.easeIn(duration: 0.12)) {
                    crossfadeOpacity = 0.25
                }
                try? await Task.sleep(for: .milliseconds(120))
                if !Task.isCancelled {
                    applySpreadState(0)
                    dragProgress = 0
                    withAnimation(.easeOut(duration: 0.14)) {
                        crossfadeOpacity = 1.0
                    }
                    try? await Task.sleep(for: .milliseconds(80))
                }
                isAnimatingFlip = false
                isClosingToCover = false
                if !Task.isCancelled {
                    onBookClosed?()
                }
            }
            return
        }

        let sequence = PageFoldMath.backwardCloseSequence(from: startSpread, maxSteps: 5)
        let startDrag = max(0.0, dragProgress)

        jumpTask = Task { @MainActor in
            for (idx, nextSpread) in sequence.enumerated() {
                if Task.isCancelled { break }
                let isFinalCoverFlip = (nextSpread == 0)
                let initialProgress = (idx == 0) ? startDrag : 0.0
                let remainingFraction = max(0.25, 1.0 - initialProgress)
                let baseDuration: TimeInterval
                if isFinalCoverFlip {
                    baseDuration = 0.21
                } else if sequence.count <= 2 {
                    baseDuration = 0.16
                } else {
                    baseDuration = 0.115
                }
                let duration = baseDuration * remainingFraction

                overrideBackwardTargetSpread = nextSpread
                didCrossMidpoint = false
                let completed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    displayDriver.animate(from: initialProgress, to: 1.0, duration: duration) { value in
                        let prev = self.dragProgress
                        self.dragProgress = value
                        if !self.didCrossMidpoint && PageFoldMath.didCrossHalfFold(previousProgress: prev, currentProgress: value) {
                            self.didCrossMidpoint = true
                            if isFinalCoverFlip {
                                HapticsEngine.shared.pageFlipMid()
                            } else {
                                HapticsEngine.shared.selectionTick()
                            }
                        }
                    } onComplete: { ok in
                        continuation.resume(returning: ok)
                    }
                }

                guard completed, !Task.isCancelled else { break }

                applySpreadState(nextSpread)
                dragProgress = 0
                didCrossMidpoint = false

                if isFinalCoverFlip {
                    HapticsEngine.shared.pageFlipLand()
                }
            }

            overrideBackwardTargetSpread = nil

            // Brief beat on the closed cover so the cover closes visibly before zooming smoothly back onto the shelf
            if !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
            }

            isAnimatingFlip = false
            isClosingToCover = false

            if !Task.isCancelled {
                onBookClosed?()
            }
        }
    }

    private func handleAccessibilityStep(_ direction: AccessibilityAdjustmentDirection) {
        autoFlipTask?.cancel()
        switch direction {
        case .increment:
            if activeSpreadIndex < totalSpreads - 1 {
                commitTurn(delta: 1)
            }
        case .decrement:
            if activeSpreadIndex > 0 {
                commitTurn(delta: -1)
            }
        @unknown default:
            break
        }
    }
}
