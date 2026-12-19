import Photos
import Observation

/// State for cleaning one month. Nothing is deleted until `commit()`, so every swipe is reversible.
@MainActor @Observable
final class CleanupSession {
    enum Decision { case delete, keep }

    struct DayStat { var total = 0; var kept = 0 }
    struct Outcome {
        var freedBytes: Int64
        var deleted: Int
        var kept: Int
        var days: [Int: DayStat]
    }

    let scope: CleanupScope
    var month: MonthKey { scope.monthKey ?? MonthKey(year: Calendar.current.component(.year, from: .now), month: 1) }
    private let library: PhotoLibraryService
    @ObservationIgnored private let similarity = SimilarityService()
    @ObservationIgnored private var items: [PhotoItem] = []
    @ObservationIgnored private var sizeTask: Task<Void, Never>?
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    @ObservationIgnored private var undoStack: [String] = []

    private(set) var cards: [PhotoCard] = []
    private(set) var isAnalyzing = true
    private(set) var analysisProgress = SimilarityService.AnalysisProgress(
        stage: .fetching,
        processed: 0,
        total: 0,
        stacksFound: 0
    )
    private(set) var cursor = 0
    private(set) var decisions: [String: Decision] = [:]
    private(set) var keepChoice: [String: String] = [:]   // stack card id -> chosen photo id
    private(set) var stackDeleteIDs: [String: Set<String>] = [:] // explicit multi-select deletions from GroupDetailView
    private(set) var excluded: Set<String> = []           // restored from the review screen
    private(set) var markedBytes: Int64 = 0
    private(set) var itemBytes: [String: Int64] = [:]
    private(set) var sortOrder: CleanupSortOrder = .date
    private(set) var outcome: Outcome?
    var errorMessage: String?

    init(scope: CleanupScope, library: PhotoLibraryService) {
        self.scope = scope
        self.library = library
    }

    convenience init(month: MonthKey, library: PhotoLibraryService) {
        self.init(scope: .month(month), library: library)
    }

    // MARK: Derived

    /// Cards still visible in the curved arc slider (not yet removed to delete).
    var activeCards: [PhotoCard] {
        cards.filter { decisions[$0.id] != .delete }
    }

    var current: PhotoCard? { cursor < cards.count ? cards[cursor] : nil }
    var isFinished: Bool { !isAnalyzing && (cards.isEmpty || activeCards.isEmpty) }
    var canUndo: Bool { !undoStack.isEmpty || cursor > 0 }
    var progress: Double { cards.isEmpty ? 0 : Double(cursor) / Double(cards.count) }

    var markedItems: [PhotoItem] {
        var out: [PhotoItem] = []
        for card in cards where decisions[card.id] == .delete {
            if let explicit = stackDeleteIDs[card.id] {
                for item in card.items where explicit.contains(item.id) && !excluded.contains(item.id) {
                    out.append(item)
                }
            } else {
                let keepID: String? = card.isStack ? (keepChoice[card.id] ?? card.bestID) : nil
                for item in card.items where item.id != keepID && !excluded.contains(item.id) {
                    out.append(item)
                }
            }
        }
        return out
    }

    func cardSize(_ card: PhotoCard) -> Int64? {
        if card.isStack {
            let sizes = card.items.compactMap { itemBytes[$0.id] }
            guard sizes.count == card.items.count else { return nil }
            return sizes.reduce(0, +)
        } else {
            return itemBytes[card.best.id]
        }
    }

    func totalCardSize(_ card: PhotoCard) -> Int64? {
        let sizes = card.items.compactMap { itemBytes[$0.id] }
        guard sizes.count == card.items.count else { return nil }
        return sizes.reduce(0, +)
    }

    // MARK: Actions

    func load() async {
        analysisProgress = .init(stage: .fetching, processed: 0, total: 0, stacksFound: 0)
        items = await library.items(in: scope)
        analysisProgress = .init(stage: .grouping, processed: 0, total: items.count, stacksFound: 0)
        let lib = library
        cards = await similarity.buildCards(from: items, loader: { item in
            await lib.analysisImage(for: item)
        }, onProgress: { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.analysisProgress = snapshot
            }
        })
        analysisProgress = .init(
            stage: .finishing,
            processed: items.count,
            total: items.count,
            stacksFound: cards.filter(\.isStack).count
        )
        isAnalyzing = false
        prefetchSizes()
    }

    func loadForTesting(items: [PhotoItem], cards: [PhotoCard], itemBytes: [String: Int64] = [:]) {
        self.items = items
        self.cards = cards
        self.itemBytes = itemBytes
        self.isAnalyzing = false
    }

    private func prefetchSizes() {
        prefetchTask?.cancel()
        let allItems = items
        let lib = library
        prefetchTask = Task {
            for item in allItems {
                if Task.isCancelled { return }
                let size = await lib.cachedOrComputeSize(of: item)
                if !Task.isCancelled {
                    itemBytes[item.id] = size
                }
            }
            if sortOrder == .largest {
                applySortOrder()
            }
        }
    }

    func setSortOrder(_ order: CleanupSortOrder) {
        sortOrder = order
        applySortOrder()
    }

    private func applySortOrder() {
        guard cursor < cards.count else { return }
        let decidedPrefix = Array(cards[..<cursor])
        var remaining = Array(cards[cursor...])
        switch sortOrder {
        case .date:
            remaining.sort { $0.date < $1.date }
        case .largest:
            remaining.sort { (cardSize($0) ?? 0) > (cardSize($1) ?? 0) }
        case .suggested:
            remaining.sort { suggestionRank($0) > suggestionRank($1) }
        }
        cards = decidedPrefix + remaining
    }

    private func suggestionRank(_ card: PhotoCard) -> Int64 {
        let bonus: Int64 = card.isStack ? 500_000_000
            : (card.best.isScreenshot || card.best.isScreenRecording ? 250_000_000 : 0)
        return bonus + (cardSize(card) ?? 0)
    }

    /// Removes any card from the arc slider when dragged right, marking it for deletion.
    func markForDeletion(_ card: PhotoCard) {
        decisions[card.id] = .delete
        undoStack.removeAll { $0 == card.id }
        undoStack.append(card.id)
        refreshBytes()
    }

    /// For stacks in the arc slider: keep `itemID`, mark the rest of the stack for deletion.
    func resolveStack(_ card: PhotoCard, keeping itemID: String) {
        stackDeleteIDs[card.id] = nil
        keepChoice[card.id] = itemID
        markForDeletion(card)
    }

    /// For GroupDetailView: mark an explicit subset of item IDs inside a stack for deletion.
    func markStackSubset(_ card: PhotoCard, deleteIDs: Set<String>) {
        keepChoice[card.id] = nil
        stackDeleteIDs[card.id] = deleteIDs
        markForDeletion(card)
    }

    /// Direct deletion from GroupDetailView using system PHAssetChangeRequest confirmation.
    func deleteDirectly(_ itemsToDelete: [PhotoItem]) async -> Bool {
        guard !itemsToDelete.isEmpty else { return true }
        do {
            try await library.delete(itemsToDelete)
            let deletedIDs = Set(itemsToDelete.map(\.id))
            cards = cards.compactMap { card in
                let remaining = card.items.filter { !deletedIDs.contains($0.id) }
                guard !remaining.isEmpty else { return nil }
                let nextBest = remaining.contains(where: { $0.id == card.bestID }) ? card.bestID : remaining[0].id
                return PhotoCard(id: card.id, items: remaining, bestID: nextBest)
            }
            items.removeAll { deletedIDs.contains($0.id) }
            refreshBytes()
            return true
        } catch {
            if (error as? PHPhotosError)?.code != .userCancelled {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    /// Restores the most recently removed card back into the arc slider.
    @discardableResult
    func undoLastDeletion() -> String? {
        guard let lastID = undoStack.popLast() else {
            if cursor > 0 {
                undo()
                return current?.id
            }
            return nil
        }
        decisions[lastID] = nil
        keepChoice[lastID] = nil
        stackDeleteIDs[lastID] = nil
        if let card = cards.first(where: { $0.id == lastID }) {
            for item in card.items {
                excluded.remove(item.id)
            }
        }
        refreshBytes()
        return lastID
    }

    func decide(_ decision: Decision) {
        guard let card = current else { return }
        decisions[card.id] = decision
        if decision == .delete {
            undoStack.removeAll { $0 == card.id }
            undoStack.append(card.id)
        }
        cursor += 1
        refreshBytes()
    }

    /// For stacks: delete every shot except `itemID`.
    func resolveStack(keeping itemID: String) {
        guard let card = current else { return }
        keepChoice[card.id] = itemID
        decide(.delete)
    }

    func undo() {
        guard cursor > 0 else {
            _ = undoLastDeletion()
            return
        }
        cursor -= 1
        let card = cards[cursor]
        decisions[card.id] = nil
        keepChoice[card.id] = nil
        undoStack.removeAll { $0 == card.id }
        for item in card.items {
            excluded.remove(item.id)
        }
        refreshBytes()
    }

    func restore(_ itemID: String) {
        excluded.insert(itemID)
        refreshBytes()
    }

    private func refreshBytes() {
        sizeTask?.cancel()
        let marked = markedItems
        let known = marked.reduce(Int64(0)) { $0 + (itemBytes[$1.id] ?? 0) }
        if marked.allSatisfy({ itemBytes[$0.id] != nil }) {
            markedBytes = known
            return
        }
        sizeTask = Task {
            let total = await library.totalSize(of: marked)
            if !Task.isCancelled { markedBytes = total }
        }
    }

    /// Deletes marked items (iOS asks the person to confirm) and records the outcome.
    func commit() async -> Bool {
        let toDelete = markedItems
        let bytes = await library.totalSize(of: toDelete)
        do {
            if !toDelete.isEmpty { try await library.delete(toDelete) }
        } catch {
            if (error as? PHPhotosError)?.code != .userCancelled {
                errorMessage = error.localizedDescription
            }
            return false
        }

        let deletedIDs = Set(toDelete.map(\.id))
        var days: [Int: DayStat] = [:]
        let cal = Calendar.current
        for item in items {
            let d = cal.component(.day, from: item.date)
            days[d, default: DayStat()].total += 1
            if !deletedIDs.contains(item.id) { days[d, default: DayStat()].kept += 1 }
        }
        outcome = Outcome(freedBytes: bytes, deleted: toDelete.count,
                          kept: items.count - toDelete.count, days: days)
        return true
    }
}
