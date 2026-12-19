import CoreGraphics
import Foundation
import Testing
@testable import Folio

@Suite("Folio Core Logic")
struct FolioTests {

    @Test("MonthKey ordering and range")
    func monthKeyOrderingAndRange() {
        #expect(MonthKey(year: 2023, month: 12) < MonthKey(year: 2024, month: 1))
        #expect(MonthKey(year: 2024, month: 2) < MonthKey(year: 2024, month: 11))

        let leapFeb = MonthKey(year: 2024, month: 2)
        #expect(leapFeb.daysInMonth == 29)
        #expect(leapFeb.monthNumberString == "02")
        #expect(leapFeb.startDate < leapFeb.endDate)
    }

    @Test("Suggestion picks largest uncleaned month")
    func suggestionPicksBiggestUncleanedMonth() {
        let a = MonthSummary(key: MonthKey(year: 2024, month: 1), count: 50, coverID: nil)
        let b = MonthSummary(key: MonthKey(year: 2024, month: 2), count: 300, coverID: nil)
        let years = [YearSummary(year: 2024, months: [a, b], coverID: nil)]
        #expect(Suggestion.nextMonth(years: years, cleaned: [])?.key == b.key)
        #expect(Suggestion.nextMonth(years: years, cleaned: [b.key])?.key == a.key)
        #expect(Suggestion.nextMonth(years: years, cleaned: [a.key, b.key]) == nil)
    }

    @MainActor
    @Test("CleanupStore accumulates re-cleaned months and persists cover/title")
    func cleanupStorePersistenceAndAccumulation() throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let storeURL = tempDir.appending(path: "history.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let key = MonthKey(year: 2026, month: 3)
        let store1 = CleanupStore(url: storeURL)
        store1.markCleaned(key, freed: 500_000, deleted: 5, kept: 20)
        store1.markCleaned(key, freed: 250_000, deleted: 3, kept: 17)
        store1.setCover("asset-cover-1", for: 2026)
        store1.setTitle("Trip Year", for: 2026)

        #expect(store1.totalFreed == 750_000)
        #expect(store1.records.first?.deleted == 8)
        #expect(store1.records.first?.kept == 17)

        let store2 = CleanupStore(url: storeURL)
        let year = YearSummary(year: 2026, months: [], coverID: "default-cover")
        #expect(store2.totalFreed == 750_000)
        #expect(store2.coverID(for: year) == "asset-cover-1")
        #expect(store2.title(for: 2026) == "Trip Year")

        store2.setTitle("   ", for: 2026)
        #expect(store2.title(for: 2026) == "My 2026")
    }

    @MainActor
    @Test("CleanupStore migrates legacy array format")
    func cleanupStoreLegacyMigration() throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let storeURL = tempDir.appending(path: "legacy.json")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let legacy = [CleanedMonth(key: MonthKey(year: 2025, month: 8), date: .now, freedBytes: 1_234_567, deleted: 12, kept: 40)]
        let data = try JSONEncoder().encode(legacy)
        try data.write(to: storeURL)

        let store = CleanupStore(url: storeURL)
        #expect(store.records.count == 1)
        #expect(store.totalFreed == 1_234_567)
    }

    @MainActor
    @Test("CleanupSession undo clears excluded items and supports stack/sort")
    func cleanupSessionUndoRestoreAndSort() {
        let d1 = Date(timeIntervalSince1970: 1_700_000_000)
        let d2 = d1.addingTimeInterval(60)
        let d3 = d1.addingTimeInterval(120)

        let p1 = PhotoItem(testID: "p1", date: d1)
        let p2a = PhotoItem(testID: "p2a", date: d2)
        let p2b = PhotoItem(testID: "p2b", date: d2.addingTimeInterval(1))
        let p3 = PhotoItem(testID: "p3", date: d3, isScreenshot: true)

        let c1 = PhotoCard(id: "c1", items: [p1], bestID: "p1")
        let c2 = PhotoCard(id: "c2", items: [p2a, p2b], bestID: "p2a")
        let c3 = PhotoCard(id: "c3", items: [p3], bestID: "p3")

        let lib = PhotoLibraryService()
        let session = CleanupSession(month: MonthKey(year: 2024, month: 1), library: lib)
        session.loadForTesting(
            items: [p1, p2a, p2b, p3],
            cards: [c1, c2, c3],
            itemBytes: ["p1": 1_000, "p2a": 2_000, "p2b": 3_000, "p3": 9_000]
        )

        // Decide c1 -> delete, then restore p1 in ReviewSheet, then undo c1, then re-delete c1.
        session.decide(.delete)
        #expect(session.markedItems.map(\.id) == ["p1"])
        #expect(session.markedBytes == 1_000)

        session.restore("p1")
        #expect(session.markedItems.isEmpty)

        session.undo()
        #expect(session.cursor == 0)
        #expect(!session.excluded.contains("p1"))

        session.decide(.delete)
        #expect(session.markedItems.map(\.id) == ["p1"])

        // Sort remaining cards [c2, c3] by largest -> c3 (9_000) comes before c2 (3_000 removable).
        session.setSortOrder(.largest)
        #expect(session.current?.id == "c3")

        // Sort remaining by suggested -> stack c2 comes before screenshot c3.
        session.setSortOrder(.suggested)
        #expect(session.current?.id == "c2")

        // Resolve stack keeping p2b -> p2a is marked for deletion.
        session.resolveStack(keeping: "p2b")
        #expect(session.markedItems.map(\.id) == ["p1", "p2a"])
        #expect(session.markedBytes == 3_000)
    }

    @MainActor
    @Test("Arc slider random-access drag-right deletion and undo restore")
    func arcSliderMarkAndUndoDeletion() {
        let d1 = Date(timeIntervalSince1970: 1_700_000_000)
        let p1 = PhotoItem(testID: "p1", date: d1)
        let p2 = PhotoItem(testID: "p2", date: d1.addingTimeInterval(60))
        let p3a = PhotoItem(testID: "p3a", date: d1.addingTimeInterval(120))
        let p3b = PhotoItem(testID: "p3b", date: d1.addingTimeInterval(121))

        let c1 = PhotoCard(id: "c1", items: [p1], bestID: "p1")
        let c2 = PhotoCard(id: "c2", items: [p2], bestID: "p2")
        let c3 = PhotoCard(id: "c3", items: [p3a, p3b], bestID: "p3a")

        let session = CleanupSession(month: MonthKey(year: 2026, month: 11), library: PhotoLibraryService())
        session.loadForTesting(
            items: [p1, p2, p3a, p3b],
            cards: [c1, c2, c3],
            itemBytes: ["p1": 2_000, "p2": 5_000, "p3a": 3_000, "p3b": 4_000]
        )

        #expect(session.activeCards.map(\.id) == ["c1", "c2", "c3"])

        // Drag middle card c2 right to mark for deletion
        session.markForDeletion(c2)
        #expect(session.activeCards.map(\.id) == ["c1", "c3"])
        #expect(session.markedItems.map(\.id) == ["p2"])
        #expect(session.markedBytes == 5_000)

        // Resolve stack c3 keeping p3b
        session.resolveStack(c3, keeping: "p3b")
        #expect(session.activeCards.map(\.id) == ["c1"])
        #expect(session.markedItems.map(\.id) == ["p2", "p3a"])
        #expect(session.markedBytes == 8_000)

        // Undo last deletion restores c3 back into activeCards
        let restored = session.undoLastDeletion()
        #expect(restored == "c3")
        #expect(session.activeCards.map(\.id) == ["c1", "c3"])
        #expect(session.markedItems.map(\.id) == ["p2"])
        #expect(session.markedBytes == 5_000)
    }

    @MainActor
    @Test("YearSummary provides all 12 calendar months and CleanupStore handles color & photo covers")
    func yearBookTwelveMonthsAndCoverChoice() throws {
        let tempDir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let storeURL = tempDir.appending(path: "covers.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mar = MonthSummary(key: MonthKey(year: 2024, month: 3), count: 42, coverID: "mar-cover")
        let year = YearSummary(year: 2024, months: [mar], coverID: "mar-cover")

        let allMonths = year.calendarMonths
        #expect(allMonths.count == 12)
        #expect(allMonths.map(\.key.month) == Array(1...12))
        #expect(allMonths[2].count == 42)
        #expect(allMonths[0].count == 0)

        let store = CleanupStore(url: storeURL)
        #expect(store.coverChoice(for: year) == .color(.yellow))

        store.setCover(BookCoverStyle.cobalt.rawValue, for: 2024)
        #expect(store.coverChoice(for: year) == .color(.cobalt))

        store.setCover("asset-123", for: 2024)
        #expect(store.coverChoice(for: year) == .photo("asset-123"))
    }

    @Test("WheelMetrics circular turntable math and progressive label vs edge card blur")
    func wheelMetricsCurveMath() {
        let center = WheelMetrics.evaluate(offset: 0)
        #expect(center.rotationZDegrees == 0)
        #expect(center.rotationXDegrees == 0)
        #expect(center.scale == 1.0)
        #expect(center.opacity == 1.0)
        #expect(center.labelOpacity == 1.0)
        #expect(center.labelBlurRadius == 0.0)
        #expect(center.cardBlurRadius == 0.0)
        #expect(center.horizontalOffset == 0.0)
        #expect(center.verticalCorrection == 0.0)

        let plusOne = WheelMetrics.evaluate(offset: 1)
        let minusOne = WheelMetrics.evaluate(offset: -1)
        // deltaY = 222, radius = 740 -> ~17.19 deg
        #expect(abs(plusOne.rotationZDegrees - (222.0 / 740.0 * 180.0 / .pi)) < 0.05)
        #expect(abs(plusOne.rotationZDegrees + minusOne.rotationZDegrees) < 0.0001)
        // First neighbor number gets light blur while all 3 complete cards stay completely sharp
        #expect(plusOne.labelBlurRadius > 0.5 && plusOne.labelBlurRadius < 1.5)
        #expect(minusOne.labelBlurRadius == plusOne.labelBlurRadius)
        #expect(plusOne.cardBlurRadius == 0.0)
        #expect(minusOne.cardBlurRadius == 0.0)
        #expect(abs(plusOne.scale - minusOne.scale) < 0.0001)
        #expect(abs(plusOne.opacity - minusOne.opacity) < 0.0001)
        #expect(plusOne.opacity > 0.9)
        #expect(plusOne.horizontalOffset < -13.0 && plusOne.horizontalOffset > -30.0)

        // Second neighbor (~34.4 deg) sits 40-50% visible at top/bottom edges: medium number blur + edge card blur
        let plusTwo = WheelMetrics.evaluate(offset: 2)
        let minusTwo = WheelMetrics.evaluate(offset: -2)
        #expect(plusTwo.labelBlurRadius > plusOne.labelBlurRadius)
        #expect(plusTwo.labelBlurRadius > 2.5 && plusTwo.labelBlurRadius < 4.5)
        #expect(minusTwo.labelBlurRadius == plusTwo.labelBlurRadius)
        #expect(plusTwo.cardBlurRadius > 2.0 && plusTwo.cardBlurRadius < 4.0)
        #expect(minusTwo.cardBlurRadius == plusTwo.cardBlurRadius)
        #expect(plusTwo.opacity > 0.5 && plusTwo.opacity < 0.9)

        // Outer edge (~51.6 deg): heaviest edge blur on numbers & cropped edge cards
        let edge = WheelMetrics.evaluate(offset: 3)
        #expect(edge.labelBlurRadius > plusTwo.labelBlurRadius)
        #expect(edge.cardBlurRadius > plusTwo.cardBlurRadius)
        #expect(edge.opacity > 0.0 && edge.opacity < 0.65)

        // Beyond edge angle (>= 68 deg): faded behind left wheel edge
        let behind = WheelMetrics.evaluate(offset: 4)
        #expect(behind.opacity == 0.0)
        #expect(behind.labelOpacity == 0.0)
    }

    @Test("CalendarGridModel builds leap Feb 2024 and respects firstWeekday")
    func calendarGridCalculation() {
        var sundayCal = Calendar(identifier: .gregorian)
        sundayCal.firstWeekday = 1

        var mondayCal = Calendar(identifier: .gregorian)
        mondayCal.firstWeekday = 2

        let feb2024 = MonthKey(year: 2024, month: 2)
        let sunFeb = CalendarGridModel.build(for: feb2024, calendar: sundayCal)
        #expect(sunFeb.daysInMonth == 29)
        #expect(sunFeb.leadingBlanks == 4) // Feb 1, 2024 is Thursday
        #expect(sunFeb.rowCount == 5)
        #expect(sunFeb.leadingBlanks + sunFeb.daysInMonth + sunFeb.trailingBlanks == 35)

        let monFeb = CalendarGridModel.build(for: feb2024, calendar: mondayCal)
        #expect(monFeb.leadingBlanks == 3)
        #expect(monFeb.rowCount == 5)

        // March 2026 starts on Sunday -> Monday-start grid needs 6 rows
        let mar2026 = MonthKey(year: 2026, month: 3)
        let monMar = CalendarGridModel.build(for: mar2026, calendar: mondayCal)
        #expect(monMar.leadingBlanks == 6)
        #expect(monMar.daysInMonth == 31)
        #expect(monMar.rowCount == 6)
        #expect(monMar.trailingBlanks == 5)
    }

    @Test("MonthTheme assigns valid distinct ink colors across all 12 months")
    func monthThemePalette() {
        let jan = MonthTheme.rgb(for: 1)
        let feb = MonthTheme.rgb(for: 2)
        let mar = MonthTheme.rgb(for: 3)
        #expect(jan != feb && feb != mar && jan != mar)

        for m in 1...12 {
            let rgb = MonthTheme.rgb(for: m)
            #expect(rgb.0 >= 0 && rgb.0 <= 1)
            #expect(rgb.1 >= 0 && rgb.1 <= 1)
            #expect(rgb.2 >= 0 && rgb.2 <= 1)
        }
    }

    @Test("HapticDebounceGate enforces 35ms debounce and >25 items/s velocity cap")
    func hapticDebounceAndVelocityCap() {
        var gate = HapticDebounceGate(minInterval: 0.035, maxItemsPerSecond: 25.0)
        #expect(gate.shouldFire(at: 10.000) == true)
        #expect(gate.shouldFire(at: 10.020) == false) // < 35ms debounced
        #expect(gate.shouldFire(at: 10.040) == true)  // >= 35ms fires
        #expect(gate.shouldFire(at: 10.080) == true)
        #expect(gate.shouldFire(at: 10.120) == true)
        #expect(gate.shouldFire(at: 10.160) == true)
        #expect(gate.shouldFire(at: 10.200) == false) // 7th crossing inside 250ms window -> 28/sec > 25

        gate.reset()
        #expect(gate.shouldFire(at: 10.220) == true)
    }

    @Test("WheelRingBuilder provides deep continuous buffers for 2+ items and none for singletons")
    func wheelRingBuilderBufferCount() {
        #expect(WheelRingBuilder.bufferCount(for: 0) == 0)
        #expect(WheelRingBuilder.bufferCount(for: 1) == 0)
        #expect(WheelRingBuilder.bufferCount(for: 2) == 48)
        #expect(WheelRingBuilder.bufferCount(for: 12) == 48)
        #expect(WheelRingBuilder.bufferCount(for: 80) == 80)
    }

    @Test("PageFoldMath triggers midpoint haptic once strictly on 90° crossing and maps unified cover/month spreads")
    func pageFoldMathMidpointAndUnifiedSpreads() {
        // Endpoints & monotonicity of fast-out cubic Bézier
        #expect(PageFoldMath.cubicBezierY(forX: 0) == 0)
        #expect(PageFoldMath.cubicBezierY(forX: 1) == 1)
        let midCurve = PageFoldMath.cubicBezierY(forX: 0.3)
        #expect(midCurve > 0.5 && midCurve < 1.0)

        // Haptic must NOT trigger on release before 90°, triggers strictly when crossing |0.5|, and never double-fires
        #expect(PageFoldMath.didCrossHalfFold(previousProgress: 0.0, currentProgress: -0.28) == false)
        #expect(PageFoldMath.didCrossHalfFold(previousProgress: -0.45, currentProgress: -0.50) == true)
        #expect(PageFoldMath.didCrossHalfFold(previousProgress: -0.50, currentProgress: -0.78) == false)
        #expect(PageFoldMath.didCrossHalfFold(previousProgress: 0.42, currentProgress: 0.53) == true)
        #expect(PageFoldMath.didCrossHalfFold(previousProgress: -0.60, currentProgress: -0.35) == false)

        // Unified spread mapping: 0 = Cover, 1...pageCount = Pages
        #expect(PageFoldMath.spreadIndex(isCoverOpen: false, currentIndex: 0, pageCount: 12) == 0)
        #expect(PageFoldMath.spreadIndex(isCoverOpen: true, currentIndex: 0, pageCount: 12) == 1)
        #expect(PageFoldMath.spreadIndex(isCoverOpen: true, currentIndex: 11, pageCount: 12) == 12)

        let closed = PageFoldMath.pageState(forSpread: 0, pageCount: 12)
        #expect(closed.isCoverOpen == false && closed.currentIndex == 0)

        let jan = PageFoldMath.pageState(forSpread: 1, pageCount: 12)
        #expect(jan.isCoverOpen == true && jan.currentIndex == 0)

        let dec = PageFoldMath.pageState(forSpread: 12, pageCount: 12)
        #expect(dec.isCoverOpen == true && dec.currentIndex == 11)
    }

    @Test("CleanupScope provides consistent titles and labels including screenshots")
    func cleanupScopeTitlesAndLabels() {
        let month = MonthKey(year: 2026, month: 8)
        let monthScope = CleanupScope.month(month)
        #expect(monthScope.backLabel == "2026")
        #expect(monthScope.monthKey == month)
        #expect(!monthScope.completionTitle.isEmpty)

        let screenshotsScope = CleanupScope.screenshots
        #expect(screenshotsScope.monthKey == nil)
        #expect(screenshotsScope.backLabel == String(localized: "Screenshots"))
        #expect(screenshotsScope.completionTitle == String(localized: "Screenshots Cleaned"))
        #expect(screenshotsScope.shareSubtitle == String(localized: "Screenshots"))
    }

    @Test("PageFoldMath backwardCloseSequence steps smoothly back to cover 0")
    func pageFoldBackwardCloseSequence() {
        #expect(PageFoldMath.backwardCloseSequence(from: 0) == [])
        #expect(PageFoldMath.backwardCloseSequence(from: 1) == [0])
        #expect(PageFoldMath.backwardCloseSequence(from: 5) == [4, 3, 2, 1, 0])

        let fromDec = PageFoldMath.backwardCloseSequence(from: 12)
        #expect(fromDec.count <= 5)
        #expect(fromDec.last == 0)
        #expect(fromDec.dropLast().last == 1)
        #expect(zip(fromDec, fromDec.dropFirst()).allSatisfy { $0 > $1 })
    }

    @Test("PageFoldMath maps Internal Cover spread cleanly between cover 0 and month pages")
    func pageFoldInternalCoverSpreadMapping() {
        #expect(PageFoldMath.spreadIndex(isCoverOpen: false, isOnInternalCover: false, currentIndex: 0, pageCount: 12, hasInternalCover: true) == 0)
        #expect(PageFoldMath.spreadIndex(isCoverOpen: true, isOnInternalCover: true, currentIndex: 0, pageCount: 12, hasInternalCover: true) == 1)
        #expect(PageFoldMath.spreadIndex(isCoverOpen: true, isOnInternalCover: false, currentIndex: 0, pageCount: 12, hasInternalCover: true) == 2)
        #expect(PageFoldMath.spreadIndex(isCoverOpen: true, isOnInternalCover: false, currentIndex: 11, pageCount: 12, hasInternalCover: true) == 13)

        let coverState = PageFoldMath.pageState(forSpread: 0, pageCount: 12, hasInternalCover: true)
        #expect(!coverState.isCoverOpen && !coverState.isOnInternalCover)

        let internalCoverState = PageFoldMath.pageState(forSpread: 1, pageCount: 12, hasInternalCover: true)
        #expect(internalCoverState.isCoverOpen && internalCoverState.isOnInternalCover)

        let janState = PageFoldMath.pageState(forSpread: 2, pageCount: 12, hasInternalCover: true)
        #expect(janState.isCoverOpen && !janState.isOnInternalCover && janState.currentIndex == 0)
    }

    @Test("WheelSnapTargetSelector always snaps to nearest item and prefers main ring on tie")
    func wheelSnapTargetSelectorDetent() {
        let measurements = [
            WheelSlotMeasurement(slotID: "prev#0#year-2024", itemID: "year-2024", deltaY: -120.0),
            WheelSlotMeasurement(slotID: "main#year-2026", itemID: "year-2026", deltaY: 32.5),
            WheelSlotMeasurement(slotID: "main#year-2025", itemID: "year-2025", deltaY: 190.0)
        ]
        #expect(WheelSnapTargetSelector.nearestSlot(in: measurements)?.itemID == "year-2026")

        let tie = [
            WheelSlotMeasurement(slotID: "prev#0#year-2025", itemID: "year-2025", deltaY: -40.0),
            WheelSlotMeasurement(slotID: "main#year-2026", itemID: "year-2026", deltaY: 40.0)
        ]
        #expect(WheelSnapTargetSelector.nearestSlot(in: tie)?.slotID == "main#year-2026")
        #expect(WheelSnapTargetSelector.nearestSlot(in: []) == nil)
    }

    @Test("WheelShelfDefaultSelection picks current year cleanly even if not first item")
    func wheelShelfDefaultCurrentYearSelection() {
        let y2027 = WheelShelfItem.year(YearSummary(year: 2027, months: [], coverID: nil))
        let y2026 = WheelShelfItem.year(YearSummary(year: 2026, months: [], coverID: nil))
        let album = WheelShelfItem.album(AlbumSummary(id: "fav", title: "Favorites", count: 12, coverID: nil, isStarred: true))

        #expect(WheelShelfDefaultSelection.initialFocusID(in: [y2027, album, y2026], currentYear: 2026) == "year-2026")
        #expect(WheelShelfDefaultSelection.initialFocusID(in: [album, y2027], currentYear: 2026) == "year-2027")
        #expect(WheelShelfDefaultSelection.initialFocusID(in: [album], currentYear: 2026) == "album-fav")
        #expect(WheelShelfDefaultSelection.initialFocusID(in: [], currentYear: 2026) == nil)
    }

    @Test("BottomMenuCoordinator stays open by default, collapses on scroll, and re-expands after idle delay")
    @MainActor
    func bottomMenuCollapseAndAutoExpand() async {
        let coordinator = BottomMenuCoordinator(expandDelay: .milliseconds(120))
        #expect(!coordinator.isCollapsed)

        coordinator.reportScrollActive(true)
        #expect(coordinator.isCollapsed)
        #expect(coordinator.isScrolling)

        coordinator.reportScrollActive(false)
        #expect(coordinator.isCollapsed)

        try? await Task.sleep(for: .milliseconds(60))
        #expect(coordinator.isCollapsed)

        // Scrolling again resets the idle timer
        coordinator.reportScrollActive(true)
        coordinator.reportScrollActive(false)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(coordinator.isCollapsed)

        try? await Task.sleep(for: .milliseconds(100))
        #expect(!coordinator.isCollapsed)

        // Tab switch expands immediately
        coordinator.reportScrollActive(true)
        #expect(coordinator.isCollapsed)
        coordinator.selectTab(.duplicates)
        #expect(!coordinator.isCollapsed)
        #expect(coordinator.selectedTab == .duplicates)
    }

    @Test("DuplicateHashMath computes perceptual hashes, classifies exact vs similar, and picks best candidate")
    func duplicateHashAndBestPick() {
        func makeGradientImage(flipped: Bool) -> CGImage {
            let w = 32, h = 32
            var data = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let val = flipped ? (w - 1 - x) * 8 : x * 8
                    data[y * w + x] = UInt8(min(255, val))
                }
            }
            let provider = CGDataProvider(data: Data(data) as CFData)!
            return CGImage(
                width: w,
                height: h,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )!
        }

        let imgA = makeGradientImage(flipped: false)
        let imgB = makeGradientImage(flipped: true)
        let hashA = DuplicateHashMath.computeDHash64(from: imgA)
        let hashB = DuplicateHashMath.computeDHash64(from: imgB)

        #expect(hashA != nil)
        #expect(hashB != nil)
        #expect(DuplicateHashMath.hammingDistance(hashA!, hashA!) == 0)
        #expect(DuplicateHashMath.hammingDistance(hashA!, hashB!) > 20)

        #expect(
            DuplicateHashMath.classifyPair(
                pixelWidthA: 4032,
                pixelHeightA: 3024,
                pixelWidthB: 4032,
                pixelHeightB: 3024,
                dHashDistance: 1,
                featurePrintDistance: 0.04,
                sameBurst: false
            ) == .exact
        )

        #expect(
            DuplicateHashMath.classifyPair(
                pixelWidthA: 4032,
                pixelHeightA: 3024,
                pixelWidthB: 3024,
                pixelHeightB: 2268,
                dHashDistance: 5,
                featurePrintDistance: 0.24,
                sameBurst: false
            ) == .similar
        )

        #expect(
            DuplicateHashMath.classifyPair(
                pixelWidthA: 4032,
                pixelHeightA: 3024,
                pixelWidthB: 1080,
                pixelHeightB: 1920,
                dHashDistance: 2,
                featurePrintDistance: 0.1,
                sameBurst: false
            ) == nil
        )

        let lowRes = DuplicateCandidate(
            item: PhotoItem(testID: "low", date: .now),
            fileSize: 800_000,
            pixelWidth: 1200,
            pixelHeight: 900,
            qualityScore: 40
        )
        let highResSharp = DuplicateCandidate(
            item: PhotoItem(testID: "high", date: .now),
            fileSize: 3_600_000,
            pixelWidth: 4032,
            pixelHeight: 3024,
            qualityScore: 72
        )
        #expect(DuplicateHashMath.bestCandidateIndex(in: [lowRes, highResSharp]) == 1)
    }

    @Test("Duplicate LSH bands guarantee collision for <= 3-bit diffs and scan progress stages advance")
    func duplicateScanProgressAndLSHBands() {
        let baseHash: UInt64 = 0x9A8B7C6D5E4F3021
        let nearHash: UInt64 = baseHash ^ 0b1000_0000_0001_0000_0010 // 3 differing bits across 3 different bands
        #expect(DuplicateHashMath.hammingDistance(baseHash, nearHash) == 3)
        let bandsA = Set(DuplicateHashMath.lshBands(for: baseHash))
        let bandsB = Set(DuplicateHashMath.lshBands(for: nearHash))
        #expect(!bandsA.intersection(bandsB).isEmpty)

        let p0 = DuplicateScanProgress(stage: .fetching, processed: 0, total: 0, groupsFound: 0).fraction
        let p1 = DuplicateScanProgress(stage: .fingerprinting, processed: 50, total: 100, groupsFound: 0).fraction
        let p2 = DuplicateScanProgress(stage: .grouping, processed: 50, total: 100, groupsFound: 0).fraction
        let p3 = DuplicateScanProgress(stage: .scoring, processed: 10, total: 10, groupsFound: 4).fraction
        #expect(p0 < p1 && p1 < p2 && p2 < p3)
        #expect(p3 == 1.0)
    }

    @Test("WheelShelfOrder keeps current year first followed by curated albums and prior years with smooth 3D book tilt")
    func wheelShelfOrderAndPerspectiveMath() {
        let y2026 = YearSummary(year: 2026, months: [], coverID: nil)
        let y2025 = YearSummary(year: 2025, months: [], coverID: nil)
        let y2024 = YearSummary(year: 2024, months: [], coverID: nil)
        let onThisDay = AlbumSummary(
            id: PhotoLibraryService.onThisDayAlbumID,
            title: "On This Day",
            count: 5,
            coverID: nil,
            isStarred: true,
            accent: .onThisDay
        )
        let favorites = AlbumSummary(
            id: PhotoLibraryService.favoritesAlbumID,
            title: "Favorites",
            count: 12,
            coverID: nil,
            isStarred: true,
            accent: .favorites
        )

        let yearsOnly = WheelShelfOrder.build(
            years: [y2026, y2025, y2024],
            albums: [onThisDay, favorites],
            mode: .yearsOnly,
            currentYear: 2026
        )
        #expect(yearsOnly.map(\.id) == ["year-2026", "year-2025", "year-2024"])
        #expect(WheelShelfDefaultSelection.initialFocusID(in: yearsOnly, currentYear: 2026) == "year-2026")

        let albumsOnly = WheelShelfOrder.build(
            years: [y2026, y2025, y2024],
            albums: [onThisDay, favorites],
            mode: .albumsOnly,
            currentYear: 2026
        )
        #expect(albumsOnly.map(\.id) == [
            "album-\(PhotoLibraryService.onThisDayAlbumID)",
            "album-\(PhotoLibraryService.favoritesAlbumID)"
        ])

        let all = WheelShelfOrder.build(
            years: [y2026, y2025, y2024],
            albums: [onThisDay, favorites],
            mode: .all,
            currentYear: 2026
        )
        #expect(all.map(\.id) == [
            "year-2026",
            "album-\(PhotoLibraryService.onThisDayAlbumID)",
            "album-\(PhotoLibraryService.favoritesAlbumID)",
            "year-2025",
            "year-2024"
        ])
        #expect(WheelShelfDefaultSelection.initialFocusID(in: all, currentYear: 2026) == "year-2026")
        #expect(onThisDay.accent.eyebrow == "ON THIS DAY")
        #expect(favorites.accent.symbolName == "star.fill")

        #expect(WheelMetrics.centerProximity(deltaY: 0) == 1.0)
        #expect(WheelMetrics.centerProximity(deltaY: 222) == 0.0)
        #expect(WheelMetrics.bookSpineTiltYDegrees(deltaY: 0, radius: 740) == 0.0)
        #expect(WheelMetrics.bookSpineTiltYDegrees(deltaY: 222, radius: 740) < 0.0)
    }
}
