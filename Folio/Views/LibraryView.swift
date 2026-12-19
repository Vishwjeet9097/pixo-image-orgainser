import SwiftUI

// MARK: - Screen 1: Rotating Wheel Browser (Years & Albums)

struct LibraryView: View {
    var isTabActive: Bool = true
    var isSplashActive: Bool = false
    var onInitialShelfReady: (() -> Void)? = nil

    @Environment(PhotoLibraryService.self) private var library
    @Environment(CleanupStore.self) private var store
    @Environment(BottomMenuCoordinator.self) private var bottomMenu: BottomMenuCoordinator?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    @Namespace private var bookZoomNamespace
    @Namespace private var filterSwitchNamespace
    @State private var focusedID: String?
    @State private var filterMode: WheelShelfFilterMode = .all
    @State private var isWheelPositioned = false
    @State private var openedBook: ShelfBookSelection?
    @State private var openCleanupScope: CleanupScopeItem?
    @State private var coverPickerYear: YearSummary?
    @State private var renameYear: YearSummary?
    @State private var renameDraft = ""

    private var currentCalendarYear: Int {
        Calendar.current.component(.year, from: .now)
    }

    private var shelfItems: [WheelShelfItem] {
        WheelShelfOrder.build(years: library.years, albums: library.albums, mode: filterMode)
    }

    private var focusedItem: WheelShelfItem? {
        if let focusedID, let match = shelfItems.first(where: { $0.id == focusedID }) {
            return match
        }
        return shelfItems.first
    }

    private var activeYearValue: Int {
        switch focusedItem {
        case .year(let y):
            return y.year
        case .album, .none:
            if let current = library.years.first(where: { $0.year == currentCalendarYear }) {
                return current.year
            }
            return library.years.first?.year ?? currentCalendarYear
        }
    }

    var body: some View {
        ZStack {
            DesignTokens.wheelBackdrop.ignoresSafeArea()

            // Subtle ambient focal spotlight anchored softly behind the centered book
            RadialGradient(
                colors: [
                    Color.white.opacity(focusedItem == nil ? 0.0 : 0.11),
                    DesignTokens.primaryAmber.opacity(focusedItem == nil ? 0.0 : 0.06),
                    .clear
                ],
                center: UnitPoint(x: 0.66, y: 0.50),
                startRadius: 16,
                endRadius: 270
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.55), value: focusedItem?.id)

            if shelfItems.isEmpty {
                emptyState
            } else {
                GeometryReader { geo in
                    let leftPadding: CGFloat = 46
                    let dateRailWidth = min(118, max(96, geo.size.width * 0.26))
                    let gap: CGFloat = 10
                    let rightPadding: CGFloat = 16
                    let columnWidth = max(164, geo.size.width - leftPadding - dateRailWidth - gap - rightPadding)
                    let bookWidth = round(columnWidth * 0.74)
                    let bookHeight = round(min(212, max(180, geo.size.height * 0.24)))
                    let rowSpacing: CGFloat = 20

                    WheelList(
                        items: shelfItems,
                        focusedID: $focusedID,
                        rowSpacing: rowSpacing,
                        estimatedRowHeight: bookHeight,
                        isAutoScrollEnabled: false,
                        isScreenActive: isTabActive && !isSplashActive && openedBook == nil && openCleanupScope == nil && coverPickerYear == nil && renameYear == nil,
                        onUserScrollActivity: { bottomMenu?.reportScrollActive($0) },
                        onInitialPositionReady: {
                            isWheelPositioned = true
                            notifyReadyIfPrepared()
                        }
                    ) { item, isFocused in
                        shelfRow(
                            item: item,
                            isFocused: isFocused,
                            viewportSize: geo.size,
                            leftPadding: leftPadding,
                            dateRailWidth: dateRailWidth,
                            gap: gap,
                            rightPadding: rightPadding,
                            columnWidth: columnWidth,
                            bookWidth: bookWidth,
                            bookHeight: bookHeight
                        )
                    }
                    .task(id: "\(shelfItems.map(\.id).joined(separator: ","))-coverWarm") {
                        await prepareAndWarmShelfCovers(coverSize: CGSize(width: bookWidth, height: bookHeight))
                        notifyReadyIfPrepared()
                    }
                }
                .ignoresSafeArea()
            }
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .top) {
            if !shelfItems.isEmpty {
                topHeaderBar
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !shelfItems.isEmpty {
                cleanUpFloatingPill
            }
        }
        .onAppear {
            if focusedID == nil {
                focusedID = WheelShelfDefaultSelection.initialFocusID(in: shelfItems)
            }
        }
        .onChange(of: shelfItems.map(\.id)) { _, newIDs in
            if let focusedID, newIDs.contains(focusedID) {
                return
            }
            focusedID = WheelShelfDefaultSelection.initialFocusID(in: shelfItems)
        }
        .fullScreenCover(item: $openedBook) { book in
            NavigationStack {
                CalendarBookView(book: book)
            }
            .navigationTransition(.zoom(sourceID: "shelf-\(book.id)", in: bookZoomNamespace))
        }
        .navigationDestination(item: $openCleanupScope) { item in
            MonthCleanupView(scope: item.scope)
        }
        .sheet(item: $coverPickerYear) { year in
            YearCoverPickerSheet(year: year)
        }
        .alert("Rename Yearbook", isPresented: Binding(
            get: { renameYear != nil },
            set: { if !$0 { renameYear = nil } }
        )) {
            TextField("Book title", text: $renameDraft)
            Button("Save") {
                if let renameYear { store.setTitle(renameDraft, for: renameYear.year) }
                renameYear = nil
            }
            Button("Cancel", role: .cancel) { renameYear = nil }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !library.hasLoadedIndex || library.isLoading {
            Color.clear
        } else {
            ContentUnavailableView(
                "No Photos Yet",
                systemImage: "photo.on.rectangle",
                description: Text("Photos you take will appear here as yearly calendar books.")
            )
            .foregroundStyle(.white)
        }
    }

    // MARK: - Wheel Row

    @ViewBuilder
    private func shelfRow(
        item: WheelShelfItem,
        isFocused: Bool,
        viewportSize: CGSize,
        leftPadding: CGFloat,
        dateRailWidth: CGFloat,
        gap: CGFloat,
        rightPadding: CGFloat,
        columnWidth: CGFloat,
        bookWidth: CGFloat,
        bookHeight: CGFloat
    ) -> some View {
        HStack(spacing: gap) {
            leftLabel(for: item, isFocused: isFocused)
                .frame(width: dateRailWidth, alignment: .center)
                .wheelElementVisualEffect(role: .label, viewportSize: viewportSize, reduceMotion: reduceMotion)

            zoomMatchedCard(for: item, isFocused: isFocused, coverWidth: bookWidth, cardHeight: bookHeight)
                .frame(width: columnWidth, alignment: .center)
                .wheelElementVisualEffect(role: .card, viewportSize: viewportSize, reduceMotion: reduceMotion)
        }
        .padding(.leading, leftPadding)
        .padding(.trailing, rightPadding)
        .contentShape(Rectangle())
        .onTapGesture {
            if isFocused {
                openShelfItem(item)
            } else {
                withAnimation(reduceMotion ? nil : .spring(response: 0.44, dampingFraction: 0.86)) {
                    focusedID = item.id
                }
                HapticsEngine.shared.selectionForce()
            }
        }
        .contextMenu {
            if case .year(let year) = item {
                Button("Open Calendar Book", systemImage: "book.pages") {
                    focusedID = item.id
                    openedBook = .year(year)
                }
                Button("Choose Cover", systemImage: "photo.on.rectangle.angled") {
                    coverPickerYear = year
                }
                Button("Rename", systemImage: "pencil") {
                    renameDraft = store.title(for: year.year)
                    renameYear = year
                }
            } else if case .album(let album) = item {
                Button("Open Album Book", systemImage: "book.pages") {
                    focusedID = item.id
                    openedBook = .album(album)
                }
                Button("Clean Up Album", systemImage: "sparkles") {
                    openCleanupScope = CleanupScopeItem(scope: .album(id: album.id, title: album.title))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(for: item))
        .accessibilityAddTraits(isFocused ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            openShelfItem(item)
        }
    }

    @ViewBuilder
    private func leftLabel(for item: WheelShelfItem, isFocused: Bool) -> some View {
        switch item {
        case .year(let year):
            let isCurrent = year.year == currentCalendarYear
            VStack(spacing: 4) {
                Text(String(year.year))
                    .font(DesignTokens.serifDisplay(40))
                    .tracking(-0.6)
                    .foregroundStyle(Color.white)
                    .shadow(color: .black.opacity(0.32), radius: 6, y: 2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                HStack(spacing: 4) {
                    if isCurrent {
                        Circle()
                            .fill(DesignTokens.primaryAmber)
                            .frame(width: 5, height: 5)
                    }
                    Text("^[\(year.total) photo](inflect: true)")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.78))
                }
                .frame(height: 14)
                .opacity(isFocused && year.total > 0 ? 1 : 0)
                .scaleEffect(isFocused && year.total > 0 ? 1.0 : 0.92)
            }
            .frame(height: 76)
        case .album(let album):
            let isSingleWord = !album.title.trimmingCharacters(in: .whitespacesAndNewlines).contains(" ")
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    if album.isStarred || album.accent != .custom {
                        Image(systemName: album.accent.symbolName)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(album.isStarred ? DesignTokens.primaryAmber : .white.opacity(0.90))
                    }
                    Text(album.title)
                        .font(.system(size: 18, weight: .bold, design: .serif))
                        .foregroundStyle(Color.white)
                        .shadow(color: .black.opacity(0.30), radius: 5, y: 1)
                        .lineLimit(isSingleWord ? 1 : 2)
                        .minimumScaleFactor(0.55)
                        .allowsTightening(true)
                        .multilineTextAlignment(.center)
                }

                Text("^[\(album.count) photo](inflect: true)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.76))
                    .frame(height: 14)
                    .opacity(isFocused && album.count > 0 ? 1 : 0)
                    .scaleEffect(isFocused && album.count > 0 ? 1.0 : 0.92)
            }
            .frame(height: 76)
        }
    }

    @ViewBuilder
    private func zoomMatchedCard(for item: WheelShelfItem, isFocused: Bool, coverWidth: CGFloat, cardHeight: CGFloat) -> some View {
        if isFocused {
            rightBookCard(for: item, isFocused: true, coverWidth: coverWidth, cardHeight: cardHeight)
                .matchedTransitionSource(id: "shelf-\(item.id)", in: bookZoomNamespace)
        } else {
            rightBookCard(for: item, isFocused: false, coverWidth: coverWidth, cardHeight: cardHeight)
        }
    }

    @ViewBuilder
    private func rightBookCard(for item: WheelShelfItem, isFocused: Bool, coverWidth: CGFloat, cardHeight: CGFloat) -> some View {
        switch item {
        case .year(let year):
            let effectiveChoice = effectiveYearCoverChoice(for: year)
            let clothColor = bookEdgeColor(for: year, choice: store.coverChoice(for: year))
            let isCurrent = year.year == currentCalendarYear
            let photoID: String? = {
                if case .photo(let id) = effectiveChoice { return id }
                return nil
            }()
            BookWheelCard(
                eyebrow: isCurrent ? String(localized: "CURRENT YEAR") : String(localized: "EDITION"),
                title: String(year.year),
                itemCount: year.total,
                isStarred: false,
                isCurrentHighlight: isCurrent,
                isFocused: isFocused,
                photoID: photoID,
                clothColor: clothColor,
                coverWidth: coverWidth,
                cardHeight: cardHeight
            )
        case .album(let album):
            let rgb = album.accent.clothRGB
            let clothColor = Color(red: rgb.0, green: rgb.1, blue: rgb.2)
            BookWheelCard(
                eyebrow: album.accent.eyebrow,
                title: album.title,
                itemCount: album.count,
                isStarred: album.isStarred,
                isCurrentHighlight: false,
                isFocused: isFocused,
                photoID: album.coverID,
                clothColor: clothColor,
                coverWidth: coverWidth,
                cardHeight: cardHeight
            )
        }
    }

    private func effectiveYearCoverChoice(for year: YearSummary) -> BookCoverChoice {
        if let saved = store.yearCovers[year.year] {
            if let style = BookCoverStyle(rawValue: saved) {
                return .color(style)
            }
            return .photo(saved)
        }
        if let coverID = year.coverID {
            return .photo(coverID)
        }
        return .color(BookCoverStyle.defaultStyle(for: year.year))
    }

    private func bookEdgeColor(for year: YearSummary, choice: BookCoverChoice) -> Color {
        if store.yearCovers[year.year] != nil, case .color(let style) = choice {
            let rgb = style.accentRGB
            return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
        }
        // Refined deep bookcloth endpaper accents (muted forest, burgundy-terracotta, burnished ochre)
        switch abs(year.year) % 3 {
        case 1: return Color(red: 0.14, green: 0.38, blue: 0.26)
        case 0: return Color(red: 0.50, green: 0.20, blue: 0.18)
        default: return Color(red: 0.48, green: 0.38, blue: 0.14)
        }
    }

    // MARK: - Top Header Bar (Scoped Switcher + Single-Line Year Jump Pill)

    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            if !library.albums.isEmpty {
                scopeSegmentedPill
            } else {
                Text("Pixo")
                    .font(.system(size: 20, weight: .black, design: .serif))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.22), radius: 6, y: 1)
                    .padding(.leading, 4)
            }

            Spacer(minLength: 6)

            if !library.years.isEmpty {
                yearQuickJumpPill
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private var scopeSegmentedPill: some View {
        HStack(spacing: 2) {
            ForEach(WheelShelfFilterMode.allCases) { mode in
                let isSelected = filterMode == mode
                Button {
                    guard filterMode != mode else { return }
                    HapticsEngine.shared.sortToggle()
                    withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.36, dampingFraction: 0.84)) {
                        filterMode = mode
                    }
                } label: {
                    Text(mode.shortTitle)
                        .font(.system(size: 12.5, weight: isSelected ? .bold : .semibold, design: .rounded))
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.72))
                        .padding(.horizontal, 11)
                        .frame(height: 32)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(.white.opacity(0.22))
                                    .overlay {
                                        Capsule().strokeBorder(.white.opacity(0.30), lineWidth: 0.7)
                                    }
                                    .matchedGeometryEffect(id: "libraryFilterSegment", in: filterSwitchNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .folioGlassPill()
        .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Shelf filter"))
    }

    private var yearQuickJumpPill: some View {
        Menu {
            ForEach(library.years) { year in
                Button {
                    let targetID = WheelShelfItem.year(year).id
                    if filterMode == .albumsOnly {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.84)) {
                            filterMode = .yearsOnly
                        }
                    }
                    withAnimation(reduceMotion ? nil : .spring(response: 0.44, dampingFraction: 0.86)) {
                        focusedID = targetID
                    }
                    HapticsEngine.shared.selectionForce()
                } label: {
                    Label {
                        Text("\(String(year.year)) · ^[\(year.total) photo](inflect: true)")
                    } icon: {
                        Image(systemName: focusedID == WheelShelfItem.year(year).id ? "checkmark" : "calendar")
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "calendar")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(DesignTokens.primaryAmber)
                Text(String(activeYearValue))
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.70))
            }
            .padding(.horizontal, 13)
            .frame(height: 38)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .folioGlassPill()
        .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
        .accessibilityLabel(Text("Jump to year, currently \(String(activeYearValue))"))
    }

    // MARK: - Bottom-Right Clean Up Pill

    private var cleanUpLabelTitle: String {
        switch focusedItem {
        case .year(let year):
            return String(localized: "Clean Up \(String(year.year))")
        case .album(let album):
            if album.title.count <= 14 {
                return String(localized: "Clean Up \(album.title)")
            }
            return String(localized: "Clean Up Album")
        case .none:
            return String(localized: "Clean Up")
        }
    }

    private var cleanUpFloatingPill: some View {
        Button {
            HapticsEngine.shared.tapOpen()
            switch focusedItem {
            case .year(let year):
                openCleanupScope = CleanupScopeItem(scope: .year(year.year))
            case .album(let album):
                openCleanupScope = CleanupScopeItem(scope: .album(id: album.id, title: album.title))
            case .none:
                break
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryAmber)
                Text(cleanUpLabelTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 18)
            .frame(height: 46)
        }
        .buttonStyle(FolioTactileButtonStyle())
        .folioGlassPill()
        .shadow(color: .black.opacity(0.26), radius: 14, y: 6)
        .padding(.trailing, 16)
        .padding(.bottom, (bottomMenu?.isCollapsed ?? false) ? 18 : 82)
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: bottomMenu?.isCollapsed ?? false)
        // Focus updates follow the user's scroll without an extra spring animation.
        .accessibilityLabel(Text("Clean Up focused collection"))
    }

    private func openShelfItem(_ item: WheelShelfItem) {
        HapticsEngine.shared.prepare()
        switch item {
        case .year(let year):
            openedBook = .year(year)
        case .album(let album):
            openedBook = .album(album)
        }
    }

    private func accessibilityLabel(for item: WheelShelfItem) -> Text {
        switch item {
        case .year(let year):
            return Text("\(String(year.year)), ^[\(year.total) photo](inflect: true)")
        case .album(let album):
            return Text("\(album.title), ^[\(album.count) photo](inflect: true)")
        }
    }

    private func prepareAndWarmShelfCovers(coverSize: CGSize) async {
        let coverIDs: [String] = shelfItems.compactMap { item in
            switch item {
            case .year(let year):
                if case .photo(let id) = store.coverChoice(for: year) { return id }
                return year.coverID
            case .album(let album):
                return album.coverID
            }
        }
        guard !coverIDs.isEmpty else {
            await library.prepareInitialShelfCovers(for: [], pixelSize: coverSize)
            return
        }
        let px = CGSize(width: coverSize.width * displayScale, height: coverSize.height * displayScale)
        let priorityIDs = Array(coverIDs.prefix(4) + coverIDs.suffix(3))
        await library.prepareInitialShelfCovers(for: priorityIDs, pixelSize: px)
        library.warmWheelThumbnails(for: coverIDs, pixelSize: px)
    }

    private func notifyReadyIfPrepared() {
        if library.hasLoadedIndex && library.hasWarmedInitialCovers && isWheelPositioned {
            onInitialShelfReady?()
        }
    }
}

enum ShelfBookSelection: Identifiable, Hashable {
    case year(YearSummary)
    case album(AlbumSummary)

    var id: String {
        switch self {
        case .year(let y): "year-\(y.year)"
        case .album(let a): "album-\(a.id)"
        }
    }
}

private struct CleanupScopeItem: Identifiable, Hashable {
    let scope: CleanupScope
    var id: String {
        switch scope {
        case .month(let m): "month-\(m.id)"
        case .year(let y): "year-\(y)"
        case .album(let id, _): "album-\(id)"
        case .screenshots: "screenshots"
        }
    }
}

/// Luxury tactile photo album hardcover book on Screen 1 with French-groove left spine,
/// striated ivory paper fore-edge, muted cloth back board, specular rim sheen, and editorial nameplate.
private struct BookWheelCard: View {
    let eyebrow: String
    let title: String
    let itemCount: Int
    let isStarred: Bool
    var isCurrentHighlight: Bool = false
    let isFocused: Bool
    let photoID: String?
    let clothColor: Color
    var coverWidth: CGFloat = 176
    var cardHeight: CGFloat = 208

    private let pageEdgePeek: CGFloat = 6.0
    private let backBoardPeek: CGFloat = 10.5

    var body: some View {
        let foreEdgeRadius: CGFloat = 18
        let spineRadius: CGFloat = 7
        let coverShape = UnevenRoundedRectangle(
            topLeadingRadius: spineRadius,
            bottomLeadingRadius: spineRadius,
            bottomTrailingRadius: foreEdgeRadius,
            topTrailingRadius: foreEdgeRadius,
            style: .continuous
        )
        let boardShape = UnevenRoundedRectangle(
            topLeadingRadius: spineRadius,
            bottomLeadingRadius: spineRadius,
            bottomTrailingRadius: foreEdgeRadius + 1,
            topTrailingRadius: foreEdgeRadius + 1,
            style: .continuous
        )
        let pagesShape = UnevenRoundedRectangle(
            topLeadingRadius: spineRadius,
            bottomLeadingRadius: spineRadius,
            bottomTrailingRadius: foreEdgeRadius - 1,
            topTrailingRadius: foreEdgeRadius - 1,
            style: .continuous
        )

        ZStack(alignment: .leading) {
            // Back hardcover cloth board lip (+10.5pt right)
            boardShape
                .fill(
                    LinearGradient(
                        colors: [clothColor, clothColor.opacity(0.82)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay {
                    boardShape.strokeBorder(.white.opacity(0.18), lineWidth: 0.55)
                }
                .frame(width: coverWidth, height: cardHeight - 4)
                .offset(x: backBoardPeek)
                .shadow(color: .black.opacity(0.34), radius: 5, x: 2, y: 1)

            // Middle layer: archival ivory page block (+6pt right) with delicate paper-edge striations
            pagesShape
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.985, green: 0.974, blue: 0.949),
                            Color(red: 0.892, green: 0.870, blue: 0.828)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .overlay(alignment: .trailing) {
                    HStack(spacing: 1.2) {
                        ForEach(0..<4, id: \.self) { _ in
                            Rectangle()
                                .fill(Color.black.opacity(0.085))
                                .frame(width: 0.5)
                        }
                    }
                    .padding(.vertical, 11)
                    .padding(.trailing, 2)
                }
                .overlay {
                    pagesShape.strokeBorder(Color.black.opacity(0.13), lineWidth: 0.5)
                }
                .frame(width: coverWidth, height: cardHeight - 9)
                .offset(x: pageEdgePeek)

            // Front hardcover board: edge-to-edge photography + French-groove spine + specular sheen + bottom nameplate
            ZStack(alignment: .bottomLeading) {
                if let photoID {
                    AssetImageView(localID: photoID, size: CGSize(width: coverWidth, height: cardHeight))
                        .frame(width: coverWidth, height: cardHeight)
                        .overlay {
                            LinearGradient(
                                stops: [
                                    .init(color: .black.opacity(0.08), location: 0.0),
                                    .init(color: .clear, location: 0.36),
                                    .init(color: .black.opacity(0.20), location: 0.58),
                                    .init(color: .black.opacity(0.78), location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                } else {
                    LinearGradient(
                        colors: [clothColor, clothColor.opacity(0.80)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(width: coverWidth, height: cardHeight)
                    .overlay {
                        coverShape
                            .strokeBorder(.white.opacity(0.16), lineWidth: 0.6)
                            .padding(8)
                    }
                }

                // Subtle specular glass sheen sweep on focused front cover
                LinearGradient(
                    colors: [
                        .white.opacity(isFocused ? 0.16 : 0.05),
                        .white.opacity(0.02),
                        .clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .center
                )
                .allowsHitTesting(false)

                // Editorial bottom nameplate (clean separation from portraits & top faces)
                HStack(alignment: .bottom, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 4) {
                            if isStarred {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 7.5, weight: .bold))
                                    .foregroundStyle(DesignTokens.primaryAmber)
                            } else if isCurrentHighlight {
                                Circle()
                                    .fill(DesignTokens.primaryAmber)
                                    .frame(width: 5, height: 5)
                            }
                            Text(eyebrow)
                                .font(.system(size: 7.5, weight: .bold, design: .rounded))
                                .tracking(1.3)
                                .foregroundStyle(
                                    isCurrentHighlight
                                        ? DesignTokens.primaryAmber.opacity(0.95)
                                        : Color(red: 1.0, green: 0.98, blue: 0.92).opacity(0.78)
                                )
                                .lineLimit(1)
                        }

                        Text(title)
                            .font(.system(size: 20, weight: .black, design: .serif))
                            .tracking(-0.5)
                            .foregroundStyle(Color(red: 1.0, green: 0.99, blue: 0.95))
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                    }

                    Spacer(minLength: 4)

                    if itemCount > 0 {
                        Text("\(itemCount)")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.94))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.18), in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(.white.opacity(0.30), lineWidth: 0.5)
                            }
                    }
                }
                .padding(.leading, 18)
                .padding(.trailing, 11)
                .padding(.bottom, 11)
            }
            .overlay(alignment: .leading) {
                BookSpineHingeOverlay(width: 13)
            }
            .overlay {
                coverShape.strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(isFocused ? 0.44 : 0.20),
                            .white.opacity(isFocused ? 0.14 : 0.06)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: isFocused ? 0.95 : 0.6
                )
            }
            .frame(width: coverWidth, height: cardHeight)
            .clipShape(coverShape)
            .shadow(color: .black.opacity(0.36), radius: 6, x: 3, y: 1)
        }
        .frame(width: coverWidth + backBoardPeek, height: cardHeight, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: foreEdgeRadius + 4, style: .continuous)
                .fill(
                    RadialGradient(
                        colors: [
                            (isCurrentHighlight ? DesignTokens.primaryAmber : .white).opacity(isFocused ? 0.22 : 0.0),
                            .clear
                        ],
                        center: .center,
                        startRadius: 20,
                        endRadius: coverWidth * 0.85
                    )
                )
                .frame(width: coverWidth + 14, height: cardHeight + 12)
                .blur(radius: 12)
                .allowsHitTesting(false)
        }
        .folioTouchFeedback(cornerRadius: foreEdgeRadius)
        .shadow(
            color: .black.opacity(isFocused ? 0.56 : 0.34),
            radius: isFocused ? 22 : 12,
            y: isFocused ? 12 : 6
        )
    }
}

// MARK: - Screen 4: Full-Screen Calendar & Album Book

struct CalendarBookView: View {
    let book: ShelfBookSelection

    init(book: ShelfBookSelection) {
        self.book = book
    }

    init(year: YearSummary) {
        self.book = .year(year)
    }

    @Environment(PhotoLibraryService.self) private var library
    @Environment(CleanupStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale

    private struct DaySelection: Identifiable {
        let month: MonthKey
        let day: Int
        let albumID: String?
        var id: String { "\(albumID ?? "lib")-\(month.id)-\(day)" }
    }

    private struct SlideshowSelection: Identifiable {
        let title: String
        let scope: CleanupScope
        var id: String { "\(title)-\(scope.backLabel)" }
    }

    @State private var isCoverOpen = false
    @State private var isOnInternalCover = false
    @State private var currentMonthIndex = 0
    @State private var jumpTargetIndex: Int?
    @State private var closeBookTrigger = false
    @State private var isClosingBook = false
    @State private var chromeVisible = false
    @State private var openCleanupScope: CleanupScopeItem?
    @State private var slideshowTarget: SlideshowSelection?
    @State private var selectedDay: DaySelection?
    @State private var showCoverPicker = false
    @State private var showRenameAlert = false
    @State private var renameDraft = ""
    @State private var showEmptyMonthAlert = false
    @State private var emptyMonthName = ""
    @State private var prewarmedIDs: [String] = []

    private var liveYear: YearSummary? {
        guard case .year(let y) = book else { return nil }
        return library.years.first { $0.year == y.year } ?? y
    }

    private var liveAlbum: AlbumSummary? {
        guard case .album(let a) = book else { return nil }
        return library.albums.first { $0.id == a.id } ?? a
    }

    private var calendarMonths: [MonthSummary] {
        if let liveYear {
            return liveYear.calendarMonths
        }
        if let liveAlbum {
            if !liveAlbum.months.isEmpty {
                return liveAlbum.months
            }
            let nowKey = MonthKey(date: .now)
            return [MonthSummary(key: nowKey, count: liveAlbum.count, coverID: liveAlbum.coverID)]
        }
        return []
    }

    private var activeMonthSummary: MonthSummary? {
        guard isCoverOpen,
              !isOnInternalCover,
              currentMonthIndex >= 0,
              currentMonthIndex < calendarMonths.count else {
            return nil
        }
        return calendarMonths[currentMonthIndex]
    }

    private var actionTargetMonth: MonthSummary? {
        if let active = activeMonthSummary, active.count > 0 {
            return active
        }
        if let liveYear {
            let uncleaned = liveYear.months
                .filter { !store.isCleaned($0.key) }
                .max { $0.count < $1.count }
            return uncleaned ?? liveYear.months.max { $0.count < $1.count }
        }
        return calendarMonths.max { $0.count < $1.count }
    }

    private var populatedMonthsSet: Set<Int> {
        Set(calendarMonths.filter { $0.count > 0 }.map { $0.key.month })
    }

    private var cleanedMonthsSet: Set<Int> {
        guard let liveYear else { return [] }
        return Set(
            calendarMonths
                .filter { $0.key.year == liveYear.year && store.isCleaned($0.key) }
                .map { $0.key.month }
        )
    }

    private var bookTitle: String {
        if let liveYear {
            return store.title(for: liveYear.year)
        }
        if let liveAlbum {
            return liveAlbum.title
        }
        return ""
    }

    private var totalItemCount: Int {
        liveYear?.total ?? liveAlbum?.count ?? 0
    }

    private var effectiveCoverChoice: BookCoverChoice? {
        if let liveYear {
            if let saved = store.yearCovers[liveYear.year] {
                if let style = BookCoverStyle(rawValue: saved) {
                    return .color(style)
                }
                return .photo(saved)
            }
            if let coverID = liveYear.coverID {
                return .photo(coverID)
            }
            return .color(BookCoverStyle.defaultStyle(for: liveYear.year))
        }
        return nil
    }

    private var effectiveCoverPhotoID: String? {
        if case .photo(let id) = effectiveCoverChoice {
            return id
        }
        return liveAlbum?.coverID
    }

    private var cleanUpCTALabel: String {
        if let liveAlbum {
            return String(localized: "Clean Up \(liveAlbum.title)")
        }
        if let active = activeMonthSummary {
            return String(localized: "Clean Up \(active.key.monthName)")
        }
        if let liveYear {
            return String(localized: "Clean Up \(String(liveYear.year))")
        }
        return String(localized: "Clean Up Photos")
    }

    var body: some View {
        ZStack {
            ambientBackground

            // Dead-center book & calendar spread stage (Cover -> Internal Cover -> Months)
            PageFlipContainer(
                pageCount: calendarMonths.count,
                isCoverOpen: $isCoverOpen,
                isOnInternalCover: $isOnInternalCover,
                currentIndex: $currentMonthIndex,
                jumpTargetIndex: $jumpTargetIndex,
                closeBookTrigger: $closeBookTrigger,
                autoFlipFirstPageDelay: 0.16,
                onBookClosed: {
                    isClosingBook = false
                    dismiss()
                }
            ) {
                coverSpreadCard
            } internalCoverContent: {
                internalCoverSpreadCard
            } pageContent: { index in
                let summary = calendarMonths[index]
                CalendarSpreadCard(
                    summary: summary,
                    isCleaned: store.isCleaned(summary.key),
                    accentColor: bookAccentColor,
                    activeMonthSet: populatedMonthsSet,
                    showsShadow: false,
                    onSelectDay: { day in
                        selectedDay = DaySelection(month: summary.key, day: day, albumID: liveAlbum?.id)
                    },
                    onSelectMonthIndex: { monthNumber in
                        if let targetIdx = calendarMonths.firstIndex(where: { $0.key.month == monthNumber }) {
                            jumpTargetIndex = targetIdx
                        }
                    }
                )
                .equatable()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Symmetric header title floating in upper headroom + anchored top/bottom glass chrome
            VStack(spacing: 0) {
                topChrome

                Spacer()
                    .frame(height: 74)

                if let liveYear {
                    Button {
                        renameDraft = store.title(for: liveYear.year)
                        showRenameAlert = true
                    } label: {
                        Text(bookTitle)
                            .font(.system(size: 26, weight: .bold, design: .default))
                            .tracking(-0.3)
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Rename \(bookTitle)"))
                } else {
                    Text(bookTitle)
                        .font(.system(size: 26, weight: .bold, design: .default))
                        .tracking(-0.3)
                        .foregroundStyle(.white)
                }

                Spacer()

                bottomActions
                    .padding(.bottom, 16)
            }
            .opacity(chromeVisible && !isClosingBook ? 1.0 : 0.0)
            .animation(.easeOut(duration: 0.24), value: chromeVisible)
            .animation(.easeInOut(duration: 0.18), value: isClosingBook)
        }
        .preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: $openCleanupScope) { item in
            MonthCleanupView(scope: item.scope)
        }
        .sheet(isPresented: $showCoverPicker) {
            if let liveYear {
                YearCoverPickerSheet(year: liveYear)
            }
        }
        .sheet(item: $slideshowTarget) { target in
            MonthSlideshowSheet(title: target.title, scope: target.scope)
        }
        .sheet(item: $selectedDay) { selection in
            DayPhotosSheet(month: selection.month, day: selection.day, albumID: selection.albumID)
        }
        .alert("Rename Yearbook", isPresented: $showRenameAlert) {
            TextField("Book title", text: $renameDraft)
            Button("Save") {
                if let liveYear { store.setTitle(renameDraft, for: liveYear.year) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("No Photos in \(emptyMonthName)", isPresented: $showEmptyMonthAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Flip to another month with photos to browse and clean up.")
        }
        .onAppear {
            HapticsEngine.shared.prepare()
            updatePrewarmCache(for: currentMonthIndex)
            chromeVisible = true
        }
        .onChange(of: currentMonthIndex) { _, newIndex in
            updatePrewarmCache(for: newIndex)
        }
        .onDisappear {
            if !prewarmedIDs.isEmpty {
                let px = CGSize(width: 96 * displayScale, height: 74 * displayScale)
                library.stopPrewarmingThumbnails(for: prewarmedIDs, pixelSize: px)
                prewarmedIDs = []
            }
        }
    }

    @ViewBuilder
    private var coverSpreadCard: some View {
        if let liveYear {
            YearCoverSpreadCard(
                year: liveYear.year,
                title: bookTitle,
                itemCount: totalItemCount,
                choice: effectiveCoverChoice ?? store.coverChoice(for: liveYear),
                compact: false,
                showsShadow: false
            )
        } else if let liveAlbum {
            AlbumCoverSpreadCard(album: liveAlbum, showsShadow: false)
        }
    }

    @ViewBuilder
    private var internalCoverSpreadCard: some View {
        let subtitle: String = {
            if let liveYear {
                return String(localized: "EDITION · \(String(liveYear.year))")
            }
            if let liveAlbum {
                return liveAlbum.isStarred ? String(localized: "FAVORITES COLLECTION") : String(localized: "CURATED ALBUM")
            }
            return ""
        }()
        let firstPopulatedIndex = calendarMonths.firstIndex(where: { $0.count > 0 }) ?? 0
        let firstLabel = calendarMonths.indices.contains(firstPopulatedIndex)
            ? calendarMonths[firstPopulatedIndex].key.monthName
            : String(localized: "January")

        InternalCoverSpreadCard(
            title: bookTitle,
            subtitle: subtitle,
            totalItems: totalItemCount,
            coverPhotoID: effectiveCoverPhotoID,
            accentColor: bookAccentColor,
            activeMonthSet: populatedMonthsSet,
            cleanedMonthSet: cleanedMonthsSet,
            firstMonthLabel: firstLabel,
            hasMonths: !calendarMonths.isEmpty,
            isStarred: liveAlbum?.isStarred ?? false,
            onSelectMonthIndex: { monthNumber in
                if let targetIdx = calendarMonths.firstIndex(where: { $0.key.month == monthNumber }) {
                    jumpTargetIndex = targetIdx
                }
            },
            onOpenFirstMonth: {
                jumpTargetIndex = firstPopulatedIndex
            }
        )
    }

    // MARK: Pre-warm All Months in RAM (Prioritized Outward From Current Page)

    private func updatePrewarmCache(for index: Int) {
        let count = calendarMonths.count
        guard count > 0 else { return }

        var order: [Int] = []
        order.reserveCapacity(count)
        let clamped = max(0, min(count - 1, index))
        order.append(clamped)
        for offset in 1..<count {
            if clamped + offset < count { order.append(clamped + offset) }
            if clamped - offset >= 0 { order.append(clamped - offset) }
        }

        let px = CGSize(width: 96 * displayScale, height: 74 * displayScale)
        var requests: [PhotoLibraryService.WheelWarmRequest] = []
        if let liveYear, case .photo(let coverID) = store.coverChoice(for: liveYear) {
            let coverPX = CGSize(width: 480 * displayScale, height: 380 * displayScale)
            requests.append(.init(id: coverID, pixelSize: coverPX))
        }
        var dayIDs: [String] = []
        for idx in order {
            let ids = calendarMonths[idx].dayCovers.keys.sorted().compactMap { calendarMonths[idx].dayCovers[$0] }
            dayIDs.append(contentsOf: ids)
            for id in ids {
                requests.append(.init(id: id, pixelSize: px))
            }
        }
        library.warmWheelThumbnails(for: requests)
        prewarmedIDs = dayIDs
    }

    // MARK: Studio Stage Background (Responds dynamically to cover + active month ink)

    @ViewBuilder
    private var ambientBackground: some View {
        let coverAccent = bookAccentColor
        let monthAccent: Color = {
            if let active = activeMonthSummary {
                let rgb = MonthTheme.rgb(for: active.key.month)
                return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
            }
            return coverAccent
        }()

        ZStack {
            DesignTokens.bookStageBackground(primary: coverAccent, secondary: monthAccent)
                .animation(.easeInOut(duration: 0.45), value: activeMonthSummary?.key.month ?? 0)

            if let photoID = activeMonthSummary?.coverID ?? {
                if let liveYear {
                    if case .photo(let id) = store.coverChoice(for: liveYear) { return id }
                    return liveYear.coverID
                }
                return liveAlbum?.coverID
            }() {
                AssetImageView(localID: photoID, size: CGSize(width: 120, height: 120))
                    .blur(radius: 100)
                    .opacity(0.14)
                    .animation(.easeInOut(duration: 0.45), value: photoID)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    // MARK: Top Controls

    private var topChrome: some View {
        HStack {
            Button {
                guard !isClosingBook else { return }
                HapticsEngine.shared.tapOpen()
                isClosingBook = true
                closeBookTrigger = true
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: DesignTokens.minTapTarget, height: DesignTokens.minTapTarget)
            }
            .buttonStyle(FolioTactileButtonStyle())
            .folioGlassCircle()
            .disabled(isClosingBook)
            .accessibilityLabel("Back to Calendar Books")

            Spacer()

            if liveYear != nil {
                Button {
                    showCoverPicker = true
                } label: {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: DesignTokens.minTapTarget, height: DesignTokens.minTapTarget)
                }
                .buttonStyle(FolioTactileButtonStyle())
                .folioGlassCircle()
                .disabled(isClosingBook)
                .accessibilityLabel("Choose Cover")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    // MARK: Bottom Actions

    private var bottomActions: some View {
        HStack(spacing: 12) {
            Button {
                HapticsEngine.shared.tapOpen()
                if let liveAlbum {
                    slideshowTarget = SlideshowSelection(
                        title: liveAlbum.title,
                        scope: .album(id: liveAlbum.id, title: liveAlbum.title)
                    )
                } else if let target = actionTargetMonth {
                    slideshowTarget = SlideshowSelection(
                        title: target.key.title,
                        scope: .month(target.key)
                    )
                }
            } label: {
                Image(systemName: "play.rectangle")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 50)
            }
            .buttonStyle(FolioTactileButtonStyle())
            .folioGlassPill()
            .disabled(isClosingBook || (liveAlbum == nil && actionTargetMonth == nil))
            .accessibilityLabel("Play slideshow")

            Button {
                HapticsEngine.shared.tapOpen()
                if let liveAlbum {
                    openCleanupScope = CleanupScopeItem(scope: .album(id: liveAlbum.id, title: liveAlbum.title))
                } else if let active = activeMonthSummary {
                    if active.count > 0 {
                        openCleanupScope = CleanupScopeItem(scope: .month(active.key))
                    } else {
                        emptyMonthName = active.key.monthName
                        showEmptyMonthAlert = true
                    }
                } else if let liveYear {
                    openCleanupScope = CleanupScopeItem(scope: .year(liveYear.year))
                }
            } label: {
                Label(cleanUpCTALabel, systemImage: "sparkles")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .frame(height: 50)
            }
            .buttonStyle(FolioTactileButtonStyle())
            .folioGlassPill()
            .disabled(isClosingBook || totalItemCount == 0)
        }
    }

    private var bookAccentColor: Color {
        if let liveYear {
            return yearAccentColor(liveYear.year, for: liveYear)
        }
        if let liveAlbum {
            return liveAlbum.isStarred
                ? Color(red: 0.78, green: 0.64, blue: 0.24)
                : Color(red: 0.72, green: 0.63, blue: 0.50)
        }
        return Color(red: 0.18, green: 0.78, blue: 0.37)
    }

    private func yearAccentColor(_ year: Int, for summary: YearSummary) -> Color {
        if case .color(let chosen) = store.coverChoice(for: summary) {
            let rgb = chosen.rgb
            return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
        }
        let style = BookCoverStyle.defaultStyle(for: year)
        let rgb = style.rgb
        return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
    }
}

// MARK: - Day Photos Sheet (Tapped Day Cell from CalendarSpreadCard)

struct DayPhotosSheet: View {
    let month: MonthKey
    let day: Int
    var albumID: String? = nil

    @Environment(PhotoLibraryService.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var items: [PhotoItem] = []
    @State private var isLoading = true
    @State private var selectedItem: PhotoItem?

    private let columns = [GridItem(.adaptive(minimum: 108), spacing: 6)]

    private var dateTitle: String {
        let date = Calendar.current.date(from: DateComponents(year: month.year, month: month.month, day: day))
            ?? month.startDate
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DesignTokens.themeStageBackground()

                if isLoading {
                    WheelLoadingStageView(
                        title: String(localized: "Loading Photos"),
                        message: String(localized: "Syncing this day…"),
                        progress: nil
                    )
                } else if items.isEmpty {
                    ContentUnavailableView("No Photos", systemImage: "photo")
                        .foregroundStyle(.white)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(items) { item in
                                Button {
                                    HapticsEngine.shared.tapOpen()
                                    selectedItem = item
                                } label: {
                                    AssetImageView(asset: item.asset, size: CGSize(width: 220, height: 220))
                                        .aspectRatio(1, contentMode: .fit)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(item.shortMediaLabel))
                            }
                        }
                        .padding(12)
                    }
                }
            }
            .navigationTitle(dateTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
            .sheet(item: $selectedItem) { item in
                if item.isVideo {
                    VideoPlayerSheet(item: item)
                } else {
                    QuickPreviewSheet(item: item)
                }
            }
            .task {
                items = await library.items(onDay: day, in: month, albumID: albumID)
                isLoading = false
            }
        }
    }
}

// MARK: - Cover Picker (Color Covers + Photo Covers)

struct YearCoverPickerSheet: View {
    let year: YearSummary

    @Environment(PhotoLibraryService.self) private var library
    @Environment(CleanupStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var candidates: [PhotoItem] = []
    @State private var selectedID: String = ""
    @State private var isLoading = true

    private let photoColumns = [GridItem(.adaptive(minimum: 145), spacing: 12)]

    var body: some View {
        NavigationStack {
            ZStack {
                DesignTokens.themeStageBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        colorCoversSection
                        photoCoversSection
                    }
                    .padding(.vertical)
                }
            }
            .preferredColorScheme(.dark)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationTitle("Choose a Cover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.setCover(selectedID, for: year.year)
                        dismiss()
                    }
                    .disabled(selectedID.isEmpty)
                }
            }
            .task {
                switch store.coverChoice(for: year) {
                case .color(let style): selectedID = style.rawValue
                case .photo(let id): selectedID = id
                }
                candidates = await library.coverCandidates(for: year.year)
                isLoading = false
            }
        }
    }

    private var colorCoversSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Color Covers")
                .font(.headline)
                .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(BookCoverStyle.allCases) { style in
                        colorTile(style)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private func colorTile(_ style: BookCoverStyle) -> some View {
        let isSelected = selectedID == style.rawValue
        let tileShape = UnevenRoundedRectangle(
            topLeadingRadius: 8,
            bottomLeadingRadius: 8,
            bottomTrailingRadius: 18,
            topTrailingRadius: 18,
            style: .continuous
        )
        let rgb = style.rgb
        return Button {
            HapticsEngine.shared.selectionForce()
            selectedID = style.rawValue
        } label: {
            ZStack(alignment: .top) {
                LinearGradient(
                    colors: [
                        Color(red: min(1, rgb.0 * 1.05), green: min(1, rgb.1 * 1.05), blue: min(1, rgb.2 * 1.05)),
                        Color(red: rgb.0 * 0.92, green: rgb.1 * 0.92, blue: rgb.2 * 0.92)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Text(String(year.year))
                    .font(.system(size: 28, weight: .black, design: .serif))
                    .tracking(-0.8)
                    .foregroundStyle(.white.opacity(0.86))
                    .padding(.top, 10)
            }
            .aspectRatio(0.78, contentMode: .fit)
            .frame(width: 96)
            .clipShape(tileShape)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(
                        isSelected ? Color.black : Color.white,
                        isSelected ? Color.yellow : Color.black.opacity(0.35)
                    )
                    .padding(8)
            }
            .overlay {
                if isSelected {
                    tileShape.stroke(Color.accentColor, lineWidth: 3)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(style.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var photoCoversSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Photo Covers")
                .font(.headline)
                .padding(.horizontal)

            if isLoading {
                ProgressView("Finding cover photos…")
                    .tint(.white)
                    .foregroundStyle(.white.opacity(0.84))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            } else if candidates.isEmpty {
                ContentUnavailableView(
                    "No Photos Found",
                    systemImage: "photo",
                    description: Text("No photos were found for \(String(year.year)).")
                )
                .padding(.top, 20)
            } else {
                LazyVGrid(columns: photoColumns, spacing: 12) {
                    ForEach(candidates) { item in
                        photoTile(item)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private func photoTile(_ item: PhotoItem) -> some View {
        let isSelected = selectedID == item.id
        let tileShape = UnevenRoundedRectangle(
            topLeadingRadius: 8,
            bottomLeadingRadius: 8,
            bottomTrailingRadius: 20,
            topTrailingRadius: 20,
            style: .continuous
        )
        return Button {
            HapticsEngine.shared.selectionForce()
            selectedID = item.id
        } label: {
            AssetImageView(asset: item.asset, size: CGSize(width: 240, height: 300))
                .aspectRatio(0.78, contentMode: .fit)
                .overlay(alignment: .top) {
                    LinearGradient(
                        colors: [.black.opacity(0.28), .clear],
                        startPoint: .top,
                        endPoint: .center
                    )
                }
                .overlay(alignment: .top) {
                    Text(String(year.year))
                        .font(.system(size: 36, weight: .black, design: .serif))
                        .tracking(-1)
                        .foregroundStyle(.white.opacity(0.84))
                        .padding(.top, 8)
                }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(
                            isSelected ? Color.black : Color.white,
                            isSelected ? Color.yellow : Color.black.opacity(0.4)
                        )
                        .padding(8)
                }
                .clipShape(tileShape)
                .overlay {
                    if isSelected {
                        tileShape.stroke(Color.accentColor, lineWidth: 3)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Cover photo from \(item.date.formatted(date: .abbreviated, time: .omitted))"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Month & Album Slideshow

struct MonthSlideshowSheet: View {
    let title: String
    let scope: CleanupScope

    @Environment(PhotoLibraryService.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var items: [PhotoItem] = []
    @State private var index = 0
    @State private var isPlaying = true
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            ZStack {
                DesignTokens.themeStageBackground()

                if isLoading {
                    WheelLoadingStageView(
                        title: String(localized: "Loading Slideshow"),
                        message: String(localized: "Syncing your photos…"),
                        progress: nil
                    )
                } else if items.isEmpty {
                    ContentUnavailableView("No Photos", systemImage: "photo")
                        .foregroundStyle(.white)
                } else {
                    let current = items[index]
                    AssetImageView(asset: current.asset, size: CGSize(width: 600, height: 800), fit: true)
                        .id(current.id)
                        .transition(.opacity)
                        .ignoresSafeArea()

                    VStack {
                        Spacer()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(current.date, format: .dateTime.day().month(.wide).year())
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Text("\(index + 1) of \(items.count)")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.75))
                            }
                            Spacer()
                            Button {
                                isPlaying.toggle()
                            } label: {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white)
                                    .padding(12)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            .accessibilityLabel(isPlaying ? "Pause slideshow" : "Play slideshow")
                        }
                        .padding(20)
                        .background(
                            LinearGradient(
                                colors: [.clear, .black.opacity(0.7)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
            .task {
                items = await library.items(in: scope).filter { !$0.isVideo }
                isLoading = false
            }
            .task(id: "\(isPlaying)-\(items.count)") {
                guard isPlaying, items.count > 1 else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2.2))
                    if Task.isCancelled { break }
                    withAnimation(.easeInOut(duration: 0.45)) {
                        index = (index + 1) % items.count
                    }
                }
            }
        }
    }
}

#Preview("Screen 1 - Wheel Browser") {
    NavigationStack {
        LibraryView()
    }
    .environment(PhotoLibraryService())
    .environment(CleanupStore())
}
