import SwiftUI
import UIKit

private struct WheelSlot<Item: Identifiable>: Identifiable where Item.ID == String {
    enum Region: String {
        case prev
        case main
        case next
    }

    let region: Region
    let copyIndex: Int
    let distanceFromOuterEdge: Int
    let item: Item

    var id: String {
        if region == .main {
            return "main#\(item.id)"
        }
        return "\(region.rawValue)#\(copyIndex)#\(item.id)"
    }
}

enum WheelRingBuilder {
    /// Builds continuous cyclic slots (`prev + main + next`) with generous buffers so flicking never reveals blank ends.
    static func bufferCount(for itemCount: Int, minimumBuffer: Int = 48) -> Int {
        guard itemCount >= 2 else { return 0 }
        return max(minimumBuffer, itemCount)
    }
}

@MainActor
private final class WheelScrollTracker: NSObject {
    weak var scrollView: UIScrollView?
    var scrollProxy: ScrollViewProxy?
    var direction: CGFloat = 1.0
    var isViewVisible: Bool = false
    var isAutoScrolling: Bool = false
    var isScrollPhaseMoving: Bool = false
    var hasCompletedInitialPositioning: Bool = false
    var positionedSignature: String = ""
    var lastPropagatedFocusedID: String?
    var autoScrollOffsetY: CGFloat = 0
    var resyncSkipFrames: Int = 0
    var pauseUntilUptime: TimeInterval = 0
    var suppressCrossingUntilUptime: TimeInterval = 0
    var autoScrollStartUptime: TimeInterval = 0
    var idleTask: Task<Void, Never>?
    var snapTask: Task<Void, Never>?
    var displayLink: CADisplayLink?
    var onTick: ((TimeInterval) -> Void)?
    var slotMeasurements: [String: WheelSlotMeasurement] = [:]

    func startDisplayLink() {
        stopDisplayLink()
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let dt = min(0.05, max(0.004, link.targetTimestamp - link.timestamp))
        onTick?(dt)
    }
}

/// Zero-footprint UIKit bridge that locates the backing `UIScrollView` so idle drift
/// runs smoothly at native refresh rate using exact floating-point offset accumulation.
private struct WheelScrollViewIntrospector: UIViewRepresentable {
    let onResolve: (UIScrollView) -> Void

    final class ProbeView: UIView {
        var onResolve: ((UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            resolveIfPossible()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            resolveIfPossible()
        }

        private func resolveIfPossible() {
            var ancestor = superview
            while let current = ancestor {
                if let sv = current as? UIScrollView {
                    onResolve?(sv)
                    return
                }
                ancestor = current.superview
            }
        }
    }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onResolve = onResolve
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onResolve = onResolve
    }
}

/// Circular wheel list used by the library shelf and cleanup review.
/// Wraps seamlessly for multiple items and stays still when the user stops scrolling.
struct WheelList<Item: Identifiable, RowContent: View>: View where Item.ID == String {
    let items: [Item]
    @Binding var focusedID: String?
    var rowSpacing: CGFloat = 24
    var estimatedRowHeight: CGFloat = 192
    var isAutoScrollEnabled: Bool = false
    var idleAutoScrollDelay: Duration = .seconds(10)
    var isScreenActive: Bool = true
    var onUserScrollActivity: ((Bool) -> Void)? = nil
    var onInitialPositionReady: (() -> Void)? = nil
    @ViewBuilder let rowContent: (_ item: Item, _ isFocused: Bool) -> RowContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var liveFocusedID: String?
    @State private var liveSlotID: String?
    @State private var tracker = WheelScrollTracker()

    private var activeID: String? {
        liveFocusedID ?? focusedID ?? items.first?.id
    }

    private var isWrapped: Bool {
        items.count >= 2
    }

    private var itemsSignature: String {
        items.map(\.id).joined(separator: ",")
    }

    private var slots: [WheelSlot<Item>] {
        guard isWrapped else {
            return items.map { WheelSlot(region: .main, copyIndex: 0, distanceFromOuterEdge: 0, item: $0) }
        }
        let count = items.count
        let buffer = WheelRingBuilder.bufferCount(for: count)

        var prev: [WheelSlot<Item>] = []
        prev.reserveCapacity(buffer)
        for i in 0..<buffer {
            let idx = (count - (buffer - i) % count) % count
            prev.append(
                WheelSlot(
                    region: .prev,
                    copyIndex: i / count,
                    distanceFromOuterEdge: i,
                    item: items[idx]
                )
            )
        }

        let main = items.map {
            WheelSlot(region: .main, copyIndex: 0, distanceFromOuterEdge: buffer, item: $0)
        }

        var next: [WheelSlot<Item>] = []
        next.reserveCapacity(buffer)
        for i in 0..<buffer {
            let idx = i % count
            next.append(
                WheelSlot(
                    region: .next,
                    copyIndex: i / count,
                    distanceFromOuterEdge: buffer - 1 - i,
                    item: items[idx]
                )
            )
        }

        return prev + main + next
    }

    private var canRunAutoScroll: Bool {
        isAutoScrollEnabled
            && isScreenActive
            && tracker.isViewVisible
            && tracker.hasCompletedInitialPositioning
            && scenePhase == .active
            && !reduceMotion
            && items.count > 1
    }

    private var canCrossingUpdateSelection: Bool {
        guard tracker.hasCompletedInitialPositioning else { return false }
        guard ProcessInfo.processInfo.systemUptime >= tracker.suppressCrossingUntilUptime else { return false }
        if tracker.isAutoScrolling || tracker.isScrollPhaseMoving {
            return true
        }
        if let sv = tracker.scrollView, sv.isTracking || sv.isDragging || sv.isDecelerating {
            return true
        }
        return false
    }

    var body: some View {
        GeometryReader { geo in
            let verticalMargin = isWrapped ? 0 : max(140, (geo.size.height - estimatedRowHeight) * 0.5)
            let midY = geo.size.height * 0.5

            ZStack(alignment: .leading) {
                ScrollViewReader { scrollProxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: rowSpacing) {
                            ForEach(slots) { slot in
                                let isFocused = !tracker.isScrollPhaseMoving && (liveSlotID ?? "main#\(activeID ?? "")") == slot.id
                                rowContent(slot.item, isFocused)
                                    .onGeometryChange(for: CGFloat.self) { proxy in
                                        let frame = proxy.frame(in: .named(WheelCoordinateSpace.name))
                                        return ((frame.midY - midY) * 2.0).rounded() * 0.5
                                    } action: { delta in
                                        if abs(delta) < 520 {
                                            tracker.slotMeasurements[slot.id] = WheelSlotMeasurement(
                                                slotID: slot.id,
                                                itemID: slot.item.id,
                                                deltaY: Double(delta)
                                            )
                                        } else {
                                            tracker.slotMeasurements.removeValue(forKey: slot.id)
                                        }
                                        let halfGap = rowSpacing * 0.5
                                        let rowHalf = max(20.0, estimatedRowHeight * 0.5)
                                        if abs(delta) <= (rowHalf + halfGap) {
                                            handleCrossing(threshold: rowHalf + halfGap, proxy: scrollProxy)
                                        }
                                    }
                                    .onDisappear {
                                        tracker.slotMeasurements.removeValue(forKey: slot.id)
                                    }
                                    .id(slot.id)
                            }
                        }
                        .scrollTargetLayout()
                        .background(
                            WheelScrollViewIntrospector { sv in
                                if tracker.scrollView !== sv {
                                    tracker.scrollView = sv
                                }
                                if sv.decelerationRate != .fast {
                                    sv.decelerationRate = .fast
                                }
                            }
                            .frame(width: 0, height: 0)
                        )
                    }
                    .contentMargins(.vertical, verticalMargin, for: .scrollContent)
                    .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
                    .scrollIndicators(.hidden)
                    .onScrollPhaseChange { oldPhase, newPhase in
                        switch newPhase {
                        case .interacting, .tracking:
                            tracker.isScrollPhaseMoving = true
                            stopAutoScroll()
                            tracker.snapTask?.cancel()
                            onUserScrollActivity?(true)
                            if newPhase == .interacting {
                                HapticsEngine.shared.resetWheelStream()
                            }
                        case .decelerating:
                            if !tracker.isAutoScrolling {
                                tracker.isScrollPhaseMoving = true
                                tracker.idleTask?.cancel()
                                onUserScrollActivity?(true)
                            }
                        case .idle:
                            tracker.isScrollPhaseMoving = false
                            if !tracker.isAutoScrolling {
                                onUserScrollActivity?(false)
                                settleNearestItem(wasDecelerating: oldPhase == .decelerating, proxy: scrollProxy)
                            }
                        case .animating:
                            break
                        @unknown default:
                            break
                        }
                    }
                    .onChange(of: focusedID) { _, newID in
                        guard let newID else { return }
                        if newID == tracker.lastPropagatedFocusedID || newID == liveFocusedID {
                            tracker.lastPropagatedFocusedID = nil
                            return
                        }
                        let targetSlotID = preferredSlotID(for: newID)
                        liveFocusedID = newID
                        liveSlotID = targetSlotID
                        stopAutoScroll()
                        tracker.snapTask?.cancel()
                        tracker.suppressCrossingUntilUptime = ProcessInfo.processInfo.systemUptime + 0.55
                        tracker.resyncSkipFrames = 3
                        withAnimation(reduceMotion ? nil : .spring(response: 0.44, dampingFraction: 0.86)) {
                            scrollProxy.scrollTo(targetSlotID, anchor: .center)
                        }
                        scheduleIdleAutoScroll()
                    }
                    .task(id: itemsSignature) {
                        tracker.scrollProxy = scrollProxy
                        await positionInitialShelfIfNeeded(viewportHeight: geo.size.height, proxy: scrollProxy)
                    }
                    .onChange(of: geo.size.height) { oldHeight, newHeight in
                        tracker.scrollProxy = scrollProxy
                        if oldHeight <= 100 && newHeight > 100 && !tracker.hasCompletedInitialPositioning {
                            Task { @MainActor in
                                await positionInitialShelfIfNeeded(viewportHeight: newHeight, proxy: scrollProxy)
                            }
                        }
                    }
                    .onAppear {
                        tracker.scrollProxy = scrollProxy
                    }
                }

                FocusArrow()
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .coordinateSpace(name: WheelCoordinateSpace.name)
        }
        .ignoresSafeArea()
        .accessibilityAdjustableAction { direction in
            stepSelection(direction: direction)
        }
        .onAppear {
            HapticsEngine.shared.prepare()
            tracker.isViewVisible = true
            if !tracker.hasCompletedInitialPositioning {
                tracker.suppressCrossingUntilUptime = ProcessInfo.processInfo.systemUptime + 0.35
                if let initialItemID = focusedID ?? items.first?.id {
                    let slotID = "main#\(initialItemID)"
                    liveFocusedID = initialItemID
                    liveSlotID = slotID
                    tracker.scrollProxy?.scrollTo(slotID, anchor: .center)
                }
            }
            scheduleIdleAutoScroll()
        }
        .onDisappear {
            tracker.isViewVisible = false
            tracker.isScrollPhaseMoving = false
            tracker.snapTask?.cancel()
            onUserScrollActivity?(false)
            stopAutoScroll()
        }
        .onChange(of: isScreenActive) { _, active in
            if active {
                if !tracker.hasCompletedInitialPositioning, let targetID = activeID {
                    tracker.scrollProxy?.scrollTo("main#\(targetID)", anchor: .center)
                } else {
                    scheduleIdleAutoScroll()
                }
            } else {
                stopAutoScroll()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                if !tracker.hasCompletedInitialPositioning, let targetID = activeID {
                    tracker.scrollProxy?.scrollTo("main#\(targetID)", anchor: .center)
                } else {
                    scheduleIdleAutoScroll()
                }
            } else {
                stopAutoScroll()
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                stopAutoScroll()
            } else {
                scheduleIdleAutoScroll()
            }
        }
        .onChange(of: itemsSignature) { _, newSignature in
            guard newSignature != tracker.positionedSignature else { return }
            stopAutoScroll()
            tracker.snapTask?.cancel()
            tracker.slotMeasurements.removeAll()
            tracker.hasCompletedInitialPositioning = false
            tracker.suppressCrossingUntilUptime = ProcessInfo.processInfo.systemUptime + 0.35
            if let current = (focusedID.flatMap { id in items.contains(where: { $0.id == id }) ? id : nil }) ?? items.first?.id {
                let slotID = "main#\(current)"
                liveFocusedID = current
                liveSlotID = slotID
                if focusedID != current {
                    tracker.lastPropagatedFocusedID = current
                    focusedID = current
                }
                tracker.scrollProxy?.scrollTo(slotID, anchor: .center)
            }
        }
    }

    // MARK: - Initial Positioning & Slot Lookup

    private func positionInitialShelfIfNeeded(viewportHeight: CGFloat, proxy: ScrollViewProxy) async {
        guard viewportHeight > 100 else { return }
        if tracker.hasCompletedInitialPositioning && tracker.positionedSignature == itemsSignature {
            return
        }
        guard let targetID = (focusedID.flatMap { id in items.contains(where: { $0.id == id }) ? id : nil }) ?? items.first?.id else {
            return
        }
        let slotID = "main#\(targetID)"
        tracker.hasCompletedInitialPositioning = false
        tracker.suppressCrossingUntilUptime = ProcessInfo.processInfo.systemUptime + 0.35
        liveFocusedID = targetID
        liveSlotID = slotID
        if focusedID != targetID {
            tracker.lastPropagatedFocusedID = targetID
            focusedID = targetID
        }
        proxy.scrollTo(slotID, anchor: .center)
        await Task.yield()
        guard !Task.isCancelled else { return }
        if let currentMeasurement = tracker.slotMeasurements[slotID],
           abs(currentMeasurement.deltaY) > 1.5 {
            proxy.scrollTo(slotID, anchor: .center)
            await Task.yield()
        }
        guard !Task.isCancelled else { return }
        tracker.positionedSignature = itemsSignature
        tracker.suppressCrossingUntilUptime = ProcessInfo.processInfo.systemUptime + 0.12
        tracker.hasCompletedInitialPositioning = true
        onInitialPositionReady?()
        scheduleIdleAutoScroll()
    }

    private func preferredSlotID(for itemID: String) -> String {
        let validMatches = tracker.slotMeasurements.values.filter { $0.itemID == itemID }
        if let nearby = WheelSnapTargetSelector.nearestSlot(in: validMatches) {
            return nearby.slotID
        }
        return "main#\(itemID)"
    }

    // MARK: - Crossing, Safe Outer-Edge Wrapping & Accessibility

    private func handleCrossing(threshold: CGFloat, proxy: ScrollViewProxy) {
        guard canCrossingUpdateSelection else { return }

        let validIDs = Set(items.map(\.id))
        let nearCenter = tracker.slotMeasurements.values.filter {
            validIDs.contains($0.itemID) && abs($0.deltaY) <= Double(threshold)
        }
        guard let winner = WheelSnapTargetSelector.nearestSlot(in: nearCenter) else { return }

        let itemID = winner.itemID
        if liveSlotID == nil {
            liveSlotID = winner.slotID
            liveFocusedID = itemID
            if focusedID != itemID {
                tracker.lastPropagatedFocusedID = itemID
                focusedID = itemID
            }
            return
        }

        if liveSlotID != winner.slotID {
            liveSlotID = winner.slotID
            liveFocusedID = itemID
            if focusedID != itemID {
                tracker.lastPropagatedFocusedID = itemID
                focusedID = itemID
            }
            // Haptics are reserved for settling, avoiding repeated feedback during a fast swipe.

            // Re-anchor into `.main` only at the extreme outer edge of the 48-slot ring buffer
            if isWrapped,
               !winner.slotID.hasPrefix("main#"),
               let slot = slots.first(where: { $0.id == winner.slotID }),
               slot.distanceFromOuterEdge < 4 {
                wrapSilentlyToMain(itemID: itemID, proxy: proxy)
            }
        }
    }

    private func wrapSilentlyToMain(itemID: String, proxy: ScrollViewProxy) {
        let mainID = "main#\(itemID)"
        liveSlotID = mainID
        liveFocusedID = itemID
        tracker.suppressCrossingUntilUptime = ProcessInfo.processInfo.systemUptime + 0.12
        tracker.resyncSkipFrames = 4
        proxy.scrollTo(mainID, anchor: .center)
    }

    private func settleNearestItem(wasDecelerating: Bool, proxy: ScrollViewProxy) {
        guard !items.isEmpty,
              !tracker.isAutoScrolling,
              tracker.hasCompletedInitialPositioning,
              ProcessInfo.processInfo.systemUptime >= tracker.suppressCrossingUntilUptime else {
            return
        }
        if let sv = tracker.scrollView, sv.isTracking || sv.isDragging || sv.isDecelerating {
            return
        }

        let validIDs = Set(items.map(\.id))
        let candidates = tracker.slotMeasurements.values.filter { validIDs.contains($0.itemID) }

        guard let nearest = WheelSnapTargetSelector.nearestSlot(in: candidates) else {
            if wasDecelerating {
                HapticsEngine.shared.settleThud()
            }
            scheduleIdleAutoScroll()
            return
        }

        if liveSlotID != nearest.slotID {
            liveSlotID = nearest.slotID
        }
        if liveFocusedID != nearest.itemID {
            liveFocusedID = nearest.itemID
        }
        if focusedID != nearest.itemID {
            tracker.lastPropagatedFocusedID = nearest.itemID
            focusedID = nearest.itemID
        }

        // Let the native view-aligned behavior settle the wheel, then update selection
        // without issuing a second programmatic scroll that can look like continued drift.
        tracker.snapTask?.cancel()
        if wasDecelerating {
            HapticsEngine.shared.settleThud()
        }
    }

    private func stepSelection(direction: AccessibilityAdjustmentDirection) {
        guard !items.isEmpty else { return }
        stopAutoScroll()
        let currentIndex = activeID.flatMap { id in items.firstIndex(where: { $0.id == id }) } ?? 0
        let targetIndex: Int
        switch direction {
        case .increment:
            targetIndex = (currentIndex + 1) % items.count
        case .decrement:
            targetIndex = (currentIndex - 1 + items.count) % items.count
        @unknown default:
            return
        }
        guard targetIndex != currentIndex else { return }
        let nextID = items[targetIndex].id
        let targetSlotID = preferredSlotID(for: nextID)
        liveFocusedID = nextID
        liveSlotID = targetSlotID
        tracker.lastPropagatedFocusedID = nextID
        focusedID = nextID
        tracker.suppressCrossingUntilUptime = ProcessInfo.processInfo.systemUptime + 0.50
        withAnimation(reduceMotion ? nil : .spring(response: 0.44, dampingFraction: 0.86)) {
            tracker.scrollProxy?.scrollTo(targetSlotID, anchor: .center)
        }
        HapticsEngine.shared.selectionForce()
        scheduleIdleAutoScroll()
    }

    // MARK: - 10s Idle In-Place Wait -> Very Slow Forward Drift (0 -> 4.2 pt/s, No Reset)

    private func stopAutoScroll() {
        tracker.idleTask?.cancel()
        tracker.idleTask = nil
        tracker.stopDisplayLink()
        tracker.onTick = nil
        tracker.isAutoScrolling = false
    }

    private func scheduleIdleAutoScroll() {
        tracker.idleTask?.cancel()
        guard canRunAutoScroll else { return }
        let delay = idleAutoScrollDelay
        tracker.idleTask = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, canRunAutoScroll else { return }
            startAutoScrollDrift()
        }
    }

    private func startAutoScrollDrift() {
        guard canRunAutoScroll, let sv = tracker.scrollView else { return }

        let insetMinY = -sv.adjustedContentInset.top
        let insetMaxY = max(insetMinY, sv.contentSize.height + sv.adjustedContentInset.bottom - sv.bounds.height)
        guard insetMaxY - insetMinY > 8 else { return }

        // Start from the exact current offset where the user stopped — never recenter or reset!
        tracker.autoScrollOffsetY = sv.contentOffset.y
        if !isWrapped && tracker.autoScrollOffsetY >= insetMaxY - 2 {
            tracker.direction = -1.0
        } else {
            tracker.direction = 1.0
        }

        tracker.isAutoScrolling = true
        tracker.pauseUntilUptime = 0
        tracker.resyncSkipFrames = 0
        tracker.autoScrollStartUptime = ProcessInfo.processInfo.systemUptime

        let maxSpeedPointsPerSecond: CGFloat = 4.2
        let rampDuration: TimeInterval = 2.5
        tracker.onTick = { dt in
            guard canRunAutoScroll,
                  tracker.isAutoScrolling,
                  let scrollView = tracker.scrollView,
                  !scrollView.isTracking,
                  !scrollView.isDragging,
                  !scrollView.isDecelerating else {
                stopAutoScroll()
                return
            }

            let now = ProcessInfo.processInfo.systemUptime
            if now < tracker.pauseUntilUptime { return }

            if tracker.resyncSkipFrames > 0 {
                tracker.resyncSkipFrames -= 1
                tracker.autoScrollOffsetY = scrollView.contentOffset.y
                return
            }

            let minY = -scrollView.adjustedContentInset.top
            let maxY = max(minY, scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height)
            guard maxY - minY > 8 else {
                stopAutoScroll()
                return
            }

            // Re-sync accumulator only if external layout/scroll shifted offset unexpectedly
            if abs(scrollView.contentOffset.y - tracker.autoScrollOffsetY) > 4.0 {
                tracker.autoScrollOffsetY = scrollView.contentOffset.y
            }

            // Smooth cosine ease-in over 2.5s so auto-scroll begins imperceptibly soft
            let elapsed = max(0, now - tracker.autoScrollStartUptime)
            let rampProgress = min(1.0, elapsed / rampDuration)
            let easedFactor = 0.5 - 0.5 * cos(rampProgress * .pi)
            let currentSpeed = maxSpeedPointsPerSecond * CGFloat(easedFactor)

            var nextY = tracker.autoScrollOffsetY + currentSpeed * CGFloat(dt) * tracker.direction

            if nextY >= maxY - 24 {
                if isWrapped, let currentID = activeID, let proxy = tracker.scrollProxy {
                    // Wrap silently while staying on the SAME current year/album instead of resetting to items.first
                    wrapSilentlyToMain(itemID: currentID, proxy: proxy)
                    return
                }
                nextY = maxY
                tracker.autoScrollOffsetY = nextY
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: nextY), animated: false)
                tracker.direction = -1.0
                tracker.pauseUntilUptime = now + 1.2
                return
            } else if nextY <= minY + 24 {
                if isWrapped, let currentID = activeID, let proxy = tracker.scrollProxy {
                    wrapSilentlyToMain(itemID: currentID, proxy: proxy)
                    return
                }
                nextY = minY
                tracker.autoScrollOffsetY = nextY
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: nextY), animated: false)
                tracker.direction = 1.0
                tracker.pauseUntilUptime = now + 1.2
                return
            }

            tracker.autoScrollOffsetY = nextY
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: nextY), animated: false)
        }
        tracker.startDisplayLink()
    }
}
