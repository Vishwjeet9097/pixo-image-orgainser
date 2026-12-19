import Photos
import SwiftUI

struct DuplicatesView: View {
    @Environment(PhotoLibraryService.self) private var library
    @Environment(DuplicateStore.self) private var duplicateStore
    @Environment(BottomMenuCoordinator.self) private var bottomMenu

    @State private var filterMode: DuplicateFilterMode = .all
    @State private var sortOrder: DuplicateSortOrder = .largestSpace
    @State private var inspectGroup: DuplicateGroup?
    @State private var showReviewSheet = false
    @State private var showDeletedBanner = false

    private var filteredGroups: [DuplicateGroup] {
        let base: [DuplicateGroup]
        switch filterMode {
        case .all:
            base = duplicateStore.groups
        case .exact:
            base = duplicateStore.groups.filter { $0.kind == .exact }
        case .similar:
            base = duplicateStore.groups.filter { $0.kind == .similar }
        }

        switch sortOrder {
        case .largestSpace:
            return base.sorted {
                if $0.reclaimableBytes != $1.reclaimableBytes {
                    return $0.reclaimableBytes > $1.reclaimableBytes
                }
                return $0.latestDate > $1.latestDate
            }
        case .newest:
            return base.sorted { $0.latestDate > $1.latestDate }
        case .mostCopies:
            return base.sorted {
                if $0.candidates.count != $1.candidates.count {
                    return $0.candidates.count > $1.candidates.count
                }
                return $0.reclaimableBytes > $1.reclaimableBytes
            }
        }
    }

    private var exactCount: Int {
        duplicateStore.groups.filter { $0.kind == .exact }.count
    }

    private var similarCount: Int {
        duplicateStore.groups.filter { $0.kind == .similar }.count
    }

    private var hasAllVisibleSelected: Bool {
        let visible = filteredGroups
        guard !visible.isEmpty else { return false }
        return visible.allSatisfy { group in
            group.candidates.filter { $0.id != group.bestID }.allSatisfy { duplicateStore.isSelected($0.id) }
        }
    }

    var body: some View {
        ZStack {
            DesignTokens.themeStageBackground()

            switch duplicateStore.scanPhase {
            case .idle, .scanning:
                scanningView
            case .ready:
                if duplicateStore.groups.isEmpty {
                    emptyCleanState
                } else {
                    groupsScrollView
                }
            }
        }
        .preferredColorScheme(.dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle("Find Duplicates")
        .toolbar {
            if duplicateStore.scanPhase == .ready {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !duplicateStore.groups.isEmpty {
                        Menu {
                            ForEach(DuplicateSortOrder.allCases) { order in
                                Button {
                                    HapticsEngine.shared.sortToggle()
                                    withAnimation(.snappy) {
                                        sortOrder = order
                                    }
                                } label: {
                                    Label(order.title, systemImage: sortOrder == order ? "checkmark" : order.systemImage)
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.body.weight(.semibold))
                        }
                        .accessibilityLabel(Text("Sort duplicates, currently \(sortOrder.title)"))
                    }

                    Button {
                        HapticsEngine.shared.tapOpen()
                        duplicateStore.rescan(using: library)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("Rescan photo library for duplicates")
                }
            }
        }
        .overlay(alignment: .bottom) {
            if duplicateStore.scanPhase == .ready && duplicateStore.selectedCount > 0 {
                deleteSelectedFloatingButton
                    .padding(.bottom, bottomMenu.isCollapsed ? 18 : 82)
                    .animation(.spring(response: 0.40, dampingFraction: 0.86), value: bottomMenu.isCollapsed)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(item: $inspectGroup) { group in
            DuplicateCompareSheet(group: group)
        }
        .sheet(isPresented: $showReviewSheet) {
            DuplicateReviewSheet(
                selectedCandidates: duplicateStore.selectedItems,
                totalBytes: duplicateStore.selectedBytes,
                onKeepInstead: { id in
                    withAnimation(.snappy) {
                        duplicateStore.toggleSelection(id)
                        if duplicateStore.selectedCount == 0 {
                            showReviewSheet = false
                        }
                    }
                },
                onConfirmDelete: {
                    let deleted = await duplicateStore.deleteSelected(using: library)
                    if deleted {
                        HapticsEngine.shared.settleThud()
                        showReviewSheet = false
                        withAnimation(.smooth) {
                            showDeletedBanner = true
                        }
                    }
                }
            )
        }
        .alert("Couldn’t Delete", isPresented: Binding(
            get: { duplicateStore.errorMessage != nil },
            set: { if !$0 { duplicateStore.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(duplicateStore.errorMessage ?? "")
        }
        .task(id: "\(bottomMenu.selectedTab.rawValue)-\(String(describing: library.access))") {
            if bottomMenu.selectedTab == .duplicates {
                duplicateStore.startScanIfNeeded(using: library)
            }
        }
        .onChange(of: library.stats) { _, _ in
            duplicateStore.reconcileMissingAssets()
        }
    }

    // MARK: - Scanning View

    private var scanningView: some View {
        let progress: DuplicateScanProgress? = {
            if case .scanning(let p) = duplicateStore.scanPhase { return p }
            return nil
        }()

        let pct = progress.map { Int(($0.fraction * 100).rounded()) } ?? 0
        let message: String = {
            guard let progress else {
                return String(localized: "Preparing duplicate scan…")
            }
            switch progress.stage {
            case .fetching:
                return String(localized: "Indexing your photo library…")
            case .fingerprinting:
                if progress.total > 0 {
                    return String(localized: "Scanning \(progress.processed) of \(progress.total) photos · \(pct)%")
                }
                return String(localized: "Scanning images on device…")
            case .grouping:
                return String(localized: "Comparing visual matches · \(pct)%")
            case .scoring:
                return String(localized: "Selecting sharpest shots · \(pct)%")
            }
        }()

        return WheelLoadingStageView(
            title: String(localized: "Finding Duplicates"),
            message: message,
            accentColor: DesignTokens.primaryMagenta,
            progress: progress?.fraction
        )
    }

    // MARK: - Empty Clean State

    private var emptyCleanState: some View {
        VStack(spacing: 22) {
            Spacer()

            if showDeletedBanner, let summary = duplicateStore.lastDeletedSummary {
                deletedSuccessBanner(summary)
                    .padding(.horizontal, 20)
            }

            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [DesignTokens.primaryCobalt.opacity(0.75), DesignTokens.primaryMagenta.opacity(0.75)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 82, height: 82)
                    .overlay {
                        Circle().strokeBorder(.white.opacity(0.32), lineWidth: 1)
                    }

                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)

            VStack(spacing: 8) {
                Text("No Duplicates Found")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)

                Text("Every duplicate and burst copy in your photo library is already tidy.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
            }

            Button {
                HapticsEngine.shared.tapOpen()
                duplicateStore.rescan(using: library)
            } label: {
                Label("Scan Library Again", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.onboardingDeepIndigo)
                    .padding(.horizontal, 22)
                    .frame(height: 46)
                    .background(.white, in: Capsule())
                    .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
            }
            .buttonStyle(FolioTactileButtonStyle())

            Spacer()
        }
        .padding(.bottom, 76)
    }

    // MARK: - Main Groups ScrollView

    private var groupsScrollView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if showDeletedBanner, let summary = duplicateStore.lastDeletedSummary {
                    deletedSuccessBanner(summary)
                }

                summaryBanner

                filterAndBulkRow

                if filteredGroups.isEmpty {
                    ContentUnavailableView(
                        "No \(filterMode.title) Matches",
                        systemImage: "square.on.square",
                        description: Text("Switch filters above to view other duplicate groups.")
                    )
                    .foregroundStyle(.white)
                    .padding(.top, 44)
                } else {
                    ForEach(filteredGroups) { group in
                        DuplicateGroupCard(
                            group: group,
                            selectedIDs: duplicateStore.selectedDeleteIDs,
                            onToggleCandidate: { id in
                                HapticsEngine.shared.selectionTick()
                                withAnimation(.snappy) {
                                    duplicateStore.toggleSelection(id)
                                }
                            },
                            onKeepBest: {
                                HapticsEngine.shared.selectionForce()
                                withAnimation(.snappy) {
                                    duplicateStore.keepOnlyBest(in: group)
                                }
                            },
                            onClearGroup: {
                                HapticsEngine.shared.selectionTick()
                                withAnimation(.snappy) {
                                    duplicateStore.clearSelection(in: group)
                                }
                            },
                            onInspect: {
                                HapticsEngine.shared.tapOpen()
                                inspectGroup = group
                            }
                        )
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, duplicateStore.selectedCount > 0 ? 156 : 96)
        }
        .trackBottomMenuScroll(bottomMenu)
    }

    private func deletedSuccessBanner(_ summary: DuplicateStore.DeletedSummary) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color(red: 0.34, green: 0.90, blue: 0.56))

            VStack(alignment: .leading, spacing: 2) {
                Text("Moved ^[\(summary.count) duplicate](inflect: true) to Recently Deleted")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text("Freed \(Bytes.string(summary.freedBytes)) · Recoverable for 30 days")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.76))
            }

            Spacer()

            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    showDeletedBanner = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.76))
                    .padding(6)
            }
        }
        .padding(14)
        .background(Color(red: 0.14, green: 0.44, blue: 0.28).opacity(0.45), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color(red: 0.34, green: 0.90, blue: 0.56).opacity(0.45), lineWidth: 0.8)
        }
    }

    private var summaryBanner: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [DesignTokens.primaryCobalt.opacity(0.88), DesignTokens.primaryMagenta.opacity(0.88)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Circle()
                    .strokeBorder(.white.opacity(0.32), lineWidth: 0.9)
                Image(systemName: "square.filled.on.square")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 48, height: 48)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("^[\(duplicateStore.groups.count) duplicate group](inflect: true)")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)

                Text("^[\(duplicateStore.totalExtraCopies) extra copy](inflect: true) · \(Bytes.string(duplicateStore.totalReclaimableBytes)) reclaimable")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.78))
            }

            Spacer()

            if duplicateStore.totalReclaimableBytes > 0 {
                Text(Bytes.string(duplicateStore.totalReclaimableBytes))
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.16), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 0.75)
                    }
            }
        }
        .padding(14)
        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(.white.opacity(0.24), lineWidth: 0.75)
        }
    }

    private var filterAndBulkRow: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    filterChip(mode: .all, count: duplicateStore.groups.count)
                    filterChip(mode: .exact, count: exactCount)
                    filterChip(mode: .similar, count: similarCount)
                }
            }

            Spacer(minLength: 4)

            if !filteredGroups.isEmpty {
                Button {
                    HapticsEngine.shared.selectionForce()
                    withAnimation(.snappy) {
                        if hasAllVisibleSelected {
                            for g in filteredGroups { duplicateStore.clearSelection(in: g) }
                        } else {
                            duplicateStore.selectAllDuplicates(in: filteredGroups)
                        }
                    }
                } label: {
                    Text(hasAllVisibleSelected ? "Clear All" : "Smart Select")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            hasAllVisibleSelected
                                ? AnyShapeStyle(.white.opacity(0.14))
                                : AnyShapeStyle(DesignTokens.primaryMagenta.opacity(0.65)),
                            in: Capsule()
                        )
                        .overlay {
                            Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.75)
                        }
                }
                .buttonStyle(FolioTactileButtonStyle(pressedScale: 0.94))
            }
        }
    }

    private func filterChip(mode: DuplicateFilterMode, count: Int) -> some View {
        let active = filterMode == mode
        return Button {
            HapticsEngine.shared.selectionTick()
            withAnimation(.snappy) {
                filterMode = mode
            }
        } label: {
            HStack(spacing: 5) {
                Text(mode.title)
                if count > 0 {
                    Text("\(count)")
                        .monospacedDigit()
                        .opacity(active ? 0.9 : 0.68)
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(active ? DesignTokens.onboardingDeepIndigo : .white.opacity(0.88))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(active ? Color.white : Color.white.opacity(0.12), in: Capsule())
            .overlay {
                Capsule().strokeBorder(.white.opacity(active ? 0 : 0.22), lineWidth: 0.75)
            }
        }
        .buttonStyle(.plain)
    }

    private var deleteSelectedFloatingButton: some View {
        Button {
            HapticsEngine.shared.tapOpen()
            showReviewSheet = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "trash.fill")
                    .font(.subheadline.weight(.semibold))
                Text("Review & Delete \(duplicateStore.selectedCount)")
                    .font(.headline.weight(.semibold))
                if duplicateStore.selectedBytes > 0 {
                    Text("· \(Bytes.string(duplicateStore.selectedBytes))")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .opacity(0.88)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .frame(height: 50)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.88, green: 0.20, blue: 0.26), Color(red: 0.74, green: 0.14, blue: 0.22)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(.white.opacity(0.32), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.36), radius: 16, y: 8)
        }
        .buttonStyle(FolioTactileButtonStyle())
        .padding(.horizontal, 20)
    }
}

// MARK: - Duplicate Group Card

private struct DuplicateGroupCard: View {
    let group: DuplicateGroup
    let selectedIDs: Set<String>
    let onToggleCandidate: (String) -> Void
    let onKeepBest: () -> Void
    let onClearGroup: () -> Void
    let onInspect: () -> Void

    private var selectedCountInGroup: Int {
        group.candidates.filter { selectedIDs.contains($0.id) }.count
    }

    private var isBestPresetActive: Bool {
        group.candidates.allSatisfy { candidate in
            if candidate.id == group.bestID {
                return !selectedIDs.contains(candidate.id)
            } else {
                return selectedIDs.contains(candidate.id)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(group.kind.badgeTitle)
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        group.kind == .exact
                            ? DesignTokens.primaryCobalt.opacity(0.75)
                            : DesignTokens.primaryMagenta.opacity(0.72),
                        in: Capsule()
                    )

                Text(group.latestDate.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.74))
                    .lineLimit(1)

                Spacer()

                if group.reclaimableBytes > 0 {
                    Text("+\(Bytes.string(group.reclaimableBytes))")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(Color(red: 0.98, green: 0.80, blue: 0.34))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(group.candidates) { candidate in
                        candidateTile(candidate)
                    }
                }
                .padding(.vertical, 2)
            }

            HStack(spacing: 8) {
                let keptCount = group.candidates.count - selectedCountInGroup
                Text(selectedCountInGroup > 0
                     ? String(localized: "\(keptCount) kept · \(selectedCountInGroup) to delete")
                     : String(localized: "Tap copies to mark for deletion"))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.72))

                Spacer()

                Button("Compare", systemImage: "rectangle.split.2x1", action: onInspect)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.14), in: Capsule())

                Button {
                    if isBestPresetActive {
                        onClearGroup()
                    } else {
                        onKeepBest()
                    }
                } label: {
                    Text(isBestPresetActive ? "Unselect" : "Keep Best")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isBestPresetActive ? .white.opacity(0.9) : DesignTokens.onboardingDeepIndigo)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(isBestPresetActive ? Color.white.opacity(0.16) : Color.white, in: Capsule())
                }
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
        }
    }

    private func candidateTile(_ candidate: DuplicateCandidate) -> some View {
        let isBest = candidate.id == group.bestID
        let isSelected = selectedIDs.contains(candidate.id)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return Button {
            onToggleCandidate(candidate.id)
        } label: {
            ZStack {
                AssetImageView(asset: candidate.item.asset, size: CGSize(width: 220, height: 280))
                    .frame(width: 126, height: 158)
                    .clipped()

                if isSelected {
                    Color.red.opacity(0.24)
                }

                VStack {
                    HStack {
                        if isBest {
                            HStack(spacing: 3) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 9, weight: .bold))
                                Text("BEST")
                                    .font(.system(size: 9, weight: .heavy))
                                    .tracking(0.5)
                            }
                            .foregroundStyle(DesignTokens.onboardingDeepIndigo)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3.5)
                            .background(DesignTokens.primaryAmber, in: Capsule())
                            .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                        } else if candidate.item.isFavorite {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.pink)
                                .padding(5)
                                .background(.ultraThinMaterial, in: Circle())
                        }

                        Spacer()

                        ZStack {
                            Circle()
                                .fill(isSelected ? Color.red : Color.black.opacity(0.42))
                                .frame(width: 24, height: 24)
                            Circle()
                                .strokeBorder(.white.opacity(isSelected ? 0.95 : 0.75), lineWidth: 1.5)
                                .frame(width: 24, height: 24)
                            if isSelected {
                                Image(systemName: "trash.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                    .padding(7)

                    Spacer()

                    HStack(spacing: 4) {
                        if candidate.fileSize > 0 {
                            Text(Bytes.string(candidate.fileSize))
                                .font(.system(size: 10, weight: .bold))
                                .monospacedDigit()
                        }
                        if candidate.megapixelCount >= 0.5 {
                            Text("· \(Int(candidate.megapixelCount.rounded()))MP")
                                .font(.system(size: 9.5, weight: .semibold))
                                .opacity(0.84)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(.black.opacity(0.58), in: Capsule())
                    .padding(.bottom, 7)
                }
            }
            .frame(width: 126, height: 158)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    isSelected
                        ? Color.red.opacity(0.92)
                        : (isBest ? DesignTokens.primaryAmber.opacity(0.85) : .white.opacity(0.22)),
                    lineWidth: isSelected || isBest ? 2 : 0.75
                )
            }
        }
        .buttonStyle(FolioTactileButtonStyle(pressedScale: 0.95))
        .accessibilityLabel(
            Text("\(isBest ? "Best shot, " : "")\(Bytes.string(candidate.fileSize)), \(isSelected ? "marked to delete" : "kept")")
        )
    }
}

// MARK: - Side-by-Side / Swipe Duplicate Inspector

private struct DuplicateCompareSheet: View {
    let group: DuplicateGroup

    @Environment(DuplicateStore.self) private var duplicateStore
    @Environment(\.dismiss) private var dismiss
    @State private var activeID: String?

    private var activeCandidate: DuplicateCandidate {
        if let activeID, let match = group.candidates.first(where: { $0.id == activeID }) {
            return match
        }
        return group.candidates[0]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DesignTokens.themeStageBackground()

                VStack(spacing: 14) {
                    TabView(selection: Binding(
                        get: { activeID ?? group.candidates[0].id },
                        set: { activeID = $0 }
                    )) {
                        ForEach(Array(group.candidates.enumerated()), id: \.element.id) { index, candidate in
                            VStack(spacing: 12) {
                                AssetImageView(asset: candidate.item.asset, size: CGSize(width: 800, height: 1000), fit: true)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                                    .overlay(alignment: .topLeading) {
                                        HStack(spacing: 6) {
                                            Text("\(index + 1) / \(group.candidates.count)")
                                                .font(.caption.weight(.bold))
                                                .monospacedDigit()
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 5)
                                                .background(.ultraThinMaterial, in: Capsule())

                                            if candidate.id == group.bestID {
                                                Label("Best Shot", systemImage: "sparkles")
                                                    .font(.caption.weight(.bold))
                                                    .foregroundStyle(DesignTokens.onboardingDeepIndigo)
                                                    .padding(.horizontal, 9)
                                                    .padding(.vertical, 5)
                                                    .background(DesignTokens.primaryAmber, in: Capsule())
                                            }
                                        }
                                        .padding(12)
                                    }
                                    .padding(.horizontal, 16)
                            }
                            .tag(candidate.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .automatic))

                    inspectorControls
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }
            .preferredColorScheme(.dark)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationTitle(group.kind.badgeTitle.capitalized)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
        }
    }

    private var inspectorControls: some View {
        let candidate = activeCandidate
        let isSelected = duplicateStore.isSelected(candidate.id)

        return VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(candidate.item.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("\(candidate.resolutionLabel) · \(Bytes.string(candidate.fileSize))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.76))
                }
                Spacer()
                if candidate.item.isFavorite {
                    Label("Favorite", systemImage: "heart.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.pink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.12), in: Capsule())
                }
            }

            Button {
                HapticsEngine.shared.selectionForce()
                withAnimation(.snappy) {
                    duplicateStore.toggleSelection(candidate.id)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isSelected ? "arrow.uturn.backward.circle.fill" : "trash.circle.fill")
                    Text(isSelected ? "Keep This Photo Instead" : "Mark Duplicate for Deletion")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(isSelected ? DesignTokens.onboardingDeepIndigo : .white)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(isSelected ? Color.white : Color.red.opacity(0.88), in: Capsule())
            }
            .buttonStyle(FolioTactileButtonStyle())
        }
        .padding(14)
        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
        }
    }
}

// MARK: - Duplicate Deletion Review Sheet

private struct DuplicateReviewSheet: View {
    let selectedCandidates: [DuplicateCandidate]
    let totalBytes: Int64
    let onKeepInstead: (String) -> Void
    let onConfirmDelete: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 6)]

    var body: some View {
        NavigationStack {
            ZStack {
                DesignTokens.themeStageBackground()

                ScrollView {
                    Text("Tap a duplicate to keep it instead.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.76))
                        .padding(.top, 8)

                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(selectedCandidates) { candidate in
                            Button {
                                HapticsEngine.shared.selectionTick()
                                onKeepInstead(candidate.id)
                            } label: {
                                AssetImageView(asset: candidate.item.asset, size: CGSize(width: 120, height: 120))
                                    .aspectRatio(1, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(alignment: .bottomLeading) {
                                        if candidate.fileSize > 0 {
                                            Text(Bytes.string(candidate.fileSize))
                                                .font(.system(size: 10, weight: .semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(.ultraThinMaterial, in: Capsule())
                                                .padding(4)
                                        }
                                    }
                            }
                            .buttonStyle(FolioTactileButtonStyle(pressedScale: 0.94))
                            .accessibilityLabel(Text("Keep duplicate from \(candidate.item.date.formatted(date: .abbreviated, time: .shortened)) instead"))
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 96)
                }
            }
            .preferredColorScheme(.dark)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationTitle("Review Duplicates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
            .safeAreaBar(edge: .bottom) {
                Button {
                    busy = true
                    Task {
                        await onConfirmDelete()
                        busy = false
                    }
                } label: {
                    Text("Delete \(selectedCandidates.count) · \(Bytes.string(totalBytes))")
                        .frame(maxWidth: .infinity)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(busy || selectedCandidates.isEmpty)
                .padding(.horizontal, 24)
            }
        }
        .presentationDetents([.medium, .large])
    }
}
