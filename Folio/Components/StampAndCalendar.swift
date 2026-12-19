import SwiftUI

struct StampView: View {
    let text: String
    var color: Color = DesignTokens.primaryMagenta

    var body: some View {
        Text(text.uppercased())
            .font(.title.weight(.black))
            .tracking(2)
            .foregroundStyle(color)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(color, lineWidth: 4)
            }
            .accessibilityElement(children: .combine)
    }
}

/// Month calendar: days you cleared completely get a star, others show the date.
struct MonthCalendar: View {
    let month: MonthKey
    let days: [Int: CleanupSession.DayStat]

    private var summaryLabel: String {
        let cleared = days.values.filter { $0.total > 0 && $0.kept == 0 }.count
        let keptDays = days.values.filter { $0.total > 0 && $0.kept > 0 }.count
        let localized = AttributedString(localized: "Calendar for \(month.title). ^[\(cleared) day](inflect: true) completely cleared, ^[\(keptDays) day](inflect: true) with kept photos.")
        return String(localized.characters)
    }

    var body: some View {
        let cal = Calendar.current
        let lead = (cal.component(.weekday, from: month.startDate) - cal.firstWeekday + 7) % 7
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)

        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(0..<lead, id: \.self) { _ in Color.clear.frame(height: 40) }
            ForEach(1...month.daysInMonth, id: \.self) { day in
                cell(day)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summaryLabel)
    }

    @ViewBuilder
    private func cell(_ day: Int) -> some View {
        if let stat = days[day], stat.total > 0 {
            if stat.kept == 0 {
                Image(systemName: "star.fill")
                    .foregroundStyle(.yellow)
                    .frame(height: 40)
            } else {
                Text("\(day)")
                    .font(.callout.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(.tint.opacity(0.18), in: Circle())
            }
        } else {
            Text("\(day)")
                .font(.callout)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, minHeight: 40)
        }
    }
}

/// Open-book silhouette with rounded outer corners and a subtle spine dip at top & bottom center.
struct BookSpreadShape: Shape {
    var cornerRadius: CGFloat = 22
    var spineDip: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, min(rect.width, rect.height) * 0.25)
        let dip = min(spineDip, rect.height * 0.08)
        let midX = rect.midX

        var p = Path()
        p.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        // Top-left page to center spine dip
        p.addQuadCurve(
            to: CGPoint(x: midX, y: rect.minY + dip),
            control: CGPoint(x: midX - rect.width * 0.14, y: rect.minY)
        )
        // Center spine dip to top-right page
        p.addQuadCurve(
            to: CGPoint(x: rect.maxX - r, y: rect.minY),
            control: CGPoint(x: midX + rect.width * 0.14, y: rect.minY)
        )
        // Top-right corner
        p.addArc(
            center: CGPoint(x: rect.maxX - r, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )
        // Right edge
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        // Bottom-right corner
        p.addArc(
            center: CGPoint(x: rect.maxX - r, y: rect.maxY - r),
            radius: r,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )
        // Bottom-right page to center spine dip
        p.addQuadCurve(
            to: CGPoint(x: midX, y: rect.maxY - dip),
            control: CGPoint(x: midX + rect.width * 0.14, y: rect.maxY)
        )
        // Center spine dip to bottom-left page
        p.addQuadCurve(
            to: CGPoint(x: rect.minX + r, y: rect.maxY),
            control: CGPoint(x: midX - rect.width * 0.14, y: rect.maxY)
        )
        // Bottom-left corner
        p.addArc(
            center: CGPoint(x: rect.minX + r, y: rect.maxY - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        // Left edge
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        // Top-left corner
        p.addArc(
            center: CGPoint(x: rect.minX + r, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )
        p.closeSubpath()
        return p
    }
}

/// Reusable physical French-groove book spine hinge overlay along the left edge of book covers.
struct BookSpineHingeOverlay: View {
    var width: CGFloat = 14

    var body: some View {
        HStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(0.30), .black.opacity(0.08), .white.opacity(0.22)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: width * 0.45)

            // Recessed hinge groove + crisp catchlight ridge
            Rectangle()
                .fill(Color.black.opacity(0.26))
                .frame(width: 1.5)

            LinearGradient(
                colors: [.white.opacity(0.22), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: max(4, width * 0.55 - 1.5))
        }
        .frame(width: width)
        .allowsHitTesting(false)
    }
}

/// Editorial front cover page (Page 0 inside an open Year Book matching the shelf hardcover).
struct YearCoverSpreadCard: View {
    let year: Int
    let title: String
    let itemCount: Int
    let choice: BookCoverChoice
    var compact = false
    var showsShadow = true

    init(
        year: Int,
        title: String = "",
        itemCount: Int = 0,
        choice: BookCoverChoice,
        compact: Bool = false,
        showsShadow: Bool = true
    ) {
        self.year = year
        self.title = title.isEmpty ? String(year) : title
        self.itemCount = itemCount
        self.choice = choice
        self.compact = compact
        self.showsShadow = showsShadow
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            switch choice {
            case .color(let style):
                let rgb = style.rgb
                ZStack {
                    LinearGradient(
                        colors: [
                            Color(red: min(1, rgb.0 * 1.06), green: min(1, rgb.1 * 1.05), blue: min(1, rgb.2 * 1.05)),
                            Color(red: rgb.0 * 0.86, green: rgb.1 * 0.86, blue: rgb.2 * 0.86)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    // Subtle debossed hairline border for linen cloth editions
                    BookSpreadShape(cornerRadius: compact ? 12 : 16, spineDip: compact ? 3 : 5)
                        .stroke(Color.white.opacity(0.18), lineWidth: 0.75)
                        .padding(compact ? 8 : 14)

                    Text(String(year))
                        .font(.system(size: compact ? 48 : 84, weight: .black, design: .serif))
                        .tracking(-1.5)
                        .foregroundStyle(coverTextColor)
                        .shadow(color: .black.opacity(0.12), radius: compact ? 3 : 6, y: 2)
                        .minimumScaleFactor(0.75)
                        .lineLimit(1)
                }
            case .photo(let assetID):
                AssetImageView(localID: assetID, size: CGSize(width: 560, height: 440))
                    .overlay {
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(0.12), location: 0.0),
                                .init(color: .clear, location: 0.36),
                                .init(color: .black.opacity(0.16), location: 0.58),
                                .init(color: .black.opacity(0.70), location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }

                // Editorial bottom nameplate (kept off subjects' faces)
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "EDITION · ARCHIVE"))
                            .font(.system(size: compact ? 7.5 : 9.5, weight: .semibold, design: .default))
                            .tracking(1.6)
                            .foregroundStyle(Color(red: 1.0, green: 0.98, blue: 0.92).opacity(0.78))

                        Text(title)
                            .font(.system(size: compact ? 22 : 34, weight: .black, design: .serif))
                            .tracking(-0.7)
                            .foregroundStyle(Color(red: 1.0, green: 0.99, blue: 0.95))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }

                    Spacer(minLength: 8)

                    if itemCount > 0 {
                        Text("\(itemCount)")
                            .font(.system(size: compact ? 9.5 : 11.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, compact ? 8 : 11)
                            .padding(.vertical, compact ? 4 : 5)
                            .background(.white.opacity(0.16), in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.6)
                            }
                    }
                }
                .padding(.leading, compact ? 18 : 26)
                .padding(.trailing, compact ? 14 : 20)
                .padding(.bottom, compact ? 14 : 20)
            }
        }
        .overlay(alignment: .leading) {
            BookSpineHingeOverlay(width: compact ? 11 : 16)
        }
        .aspectRatio(1.26, contentMode: .fit)
        .clipShape(BookSpreadShape(cornerRadius: compact ? 16 : 20, spineDip: compact ? 4 : 6))
        .overlay {
            BookSpreadShape(cornerRadius: compact ? 16 : 20, spineDip: compact ? 4 : 6)
                .stroke(Color.white.opacity(0.18), lineWidth: 0.7)
        }
        .shadow(
            color: showsShadow ? .black.opacity(0.28) : .clear,
            radius: showsShadow ? (compact ? 10 : 18) : 0,
            y: showsShadow ? (compact ? 5 : 10) : 0
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(String(year)) calendar cover"))
    }

    private var coverTextColor: Color {
        switch choice {
        case .color(.forest):
            return Color(red: 0.90, green: 0.99, blue: 0.93).opacity(0.95)
        case .color:
            return Color(red: 1.0, green: 0.98, blue: 0.92).opacity(0.94)
        case .photo:
            return Color(red: 1.0, green: 0.98, blue: 0.94).opacity(0.96)
        }
    }
}

/// Editorial front cover spread for User & Favorites Albums matching BookWheelCard's luxury cover photo & spine.
struct AlbumCoverSpreadCard: View {
    let album: AlbumSummary
    var showsShadow = true

    private var baseColor: Color {
        album.isStarred
            ? Color(red: 0.56, green: 0.43, blue: 0.20)
            : Color(red: 0.34, green: 0.32, blue: 0.36)
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let coverID = album.coverID {
                AssetImageView(localID: coverID, size: CGSize(width: 560, height: 440))
                    .overlay {
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(0.12), location: 0.0),
                                .init(color: .clear, location: 0.36),
                                .init(color: .black.opacity(0.18), location: 0.56),
                                .init(color: .black.opacity(0.72), location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
            } else {
                LinearGradient(
                    colors: [baseColor, baseColor.opacity(0.84)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }

            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        if album.isStarred {
                            Image(systemName: "star.fill")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Color(red: 1.0, green: 0.84, blue: 0.32))
                        }
                        Text(album.isStarred ? String(localized: "FAVORITES COLLECTION") : String(localized: "CURATED ALBUM"))
                            .font(.system(size: 9, weight: .semibold, design: .default))
                            .tracking(1.5)
                            .foregroundStyle(Color(red: 1.0, green: 0.98, blue: 0.92).opacity(0.82))
                    }

                    Text(album.title)
                        .font(.system(size: 32, weight: .black, design: .serif))
                        .tracking(-0.6)
                        .foregroundStyle(Color(red: 1.0, green: 0.99, blue: 0.95))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }

                Spacer(minLength: 8)

                if album.count > 0 {
                    Text("\(album.count)")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.16), in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.6)
                        }
                }
            }
            .padding(.leading, 26)
            .padding(.trailing, 20)
            .padding(.bottom, 20)
        }
        .overlay(alignment: .leading) {
            BookSpineHingeOverlay(width: 16)
        }
        .aspectRatio(1.26, contentMode: .fit)
        .clipShape(BookSpreadShape(cornerRadius: 20, spineDip: 6))
        .overlay {
            BookSpreadShape(cornerRadius: 20, spineDip: 6)
                .stroke(Color.white.opacity(0.18), lineWidth: 0.7)
        }
        .shadow(
            color: showsShadow ? .black.opacity(0.28) : .clear,
            radius: showsShadow ? 18 : 0,
            y: showsShadow ? 10 : 0
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(album.title) album cover"))
    }
}

/// Editorial inside cover / flyleaf spread (Spread 1): revealed immediately when the front cover hinges open.
/// Displays the book's colophon, photo count summary, 12-month chapter index, and a gallery-mounted cover print.
struct InternalCoverSpreadCard: View {
    let title: String
    let subtitle: String
    let totalItems: Int
    let coverPhotoID: String?
    let accentColor: Color
    let activeMonthSet: Set<Int>
    let cleanedMonthSet: Set<Int>
    let firstMonthLabel: String
    let hasMonths: Bool
    var isStarred: Bool = false
    var onSelectMonthIndex: ((Int) -> Void)? = nil
    var onOpenFirstMonth: (() -> Void)? = nil

    private let indexColumns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)

    var body: some View {
        HStack(spacing: 0) {
            leftColophonPage
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            rightFrontispiecePage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .aspectRatio(1.26, contentMode: .fit)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.992, green: 0.986, blue: 0.969),
                    Color(red: 0.962, green: 0.949, blue: 0.922)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .overlay(alignment: .top) {
            // Subtle colored endpaper rule along the top inner border
            accentColor.opacity(0.52)
                .frame(height: 2.5)
                .padding(.horizontal, 16)
                .padding(.top, 5)
                .allowsHitTesting(false)
        }
        .overlay {
            // Soft center spine gutter crease matching CalendarSpreadCard
            ZStack {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.055), .black.opacity(0.095), .white.opacity(0.24), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 22)

                Rectangle()
                    .fill(Color.black.opacity(0.06))
                    .frame(width: 0.5)
            }
            .allowsHitTesting(false)
        }
        .clipShape(BookSpreadShape(cornerRadius: 20, spineDip: 6))
        .overlay {
            BookSpreadShape(cornerRadius: 20, spineDip: 6)
                .stroke(Color.black.opacity(0.08), lineWidth: 0.6)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
    }

    private var leftColophonPage: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                if isStarred {
                    Image(systemName: "star.fill")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(Color(red: 0.80, green: 0.58, blue: 0.14))
                }
                Text(subtitle.uppercased())
                    .font(.system(size: 7, weight: .semibold, design: .default))
                    .tracking(1.3)
                    .foregroundStyle(accentColor.opacity(0.88))
                    .lineLimit(1)
            }
            .padding(.top, 4)

            Text(title)
                .font(.system(size: 19, weight: .black, design: .serif))
                .tracking(-0.4)
                .foregroundStyle(Color(red: 0.11, green: 0.10, blue: 0.09))
                .lineLimit(2)
                .minimumScaleFactor(0.75)

            HStack(spacing: 5) {
                if totalItems > 0 {
                    statBadge(text: "\(totalItems) items")
                }
                if !activeMonthSet.isEmpty {
                    let cleanedCount = activeMonthSet.intersection(cleanedMonthSet).count
                    if cleanedCount > 0 {
                        statBadge(
                            text: "\(cleanedCount)/\(activeMonthSet.count) clean",
                            tint: Color(red: 0.16, green: 0.62, blue: 0.34)
                        )
                    } else {
                        statBadge(text: "\(activeMonthSet.count) mo")
                    }
                }
            }

            Spacer(minLength: 4)

            if hasMonths {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "CHAPTERS"))
                        .font(.system(size: 6.5, weight: .bold, design: .default))
                        .tracking(1.2)
                        .foregroundStyle(Color(white: 0.48))

                    LazyVGrid(columns: indexColumns, spacing: 4) {
                        ForEach(1...12, id: \.self) { m in
                            chapterTile(monthNumber: m)
                        }
                    }
                }
            }

            Spacer(minLength: 2)
        }
        .padding(.leading, 4)
        .padding(.trailing, 12)
        .padding(.vertical, 4)
    }

    private var rightFrontispiecePage: some View {
        VStack(spacing: 7) {
            Spacer(minLength: 4)

            // Gallery-mounted cover print framed in warm rag mat
            ZStack {
                if let coverPhotoID {
                    AssetImageView(localID: coverPhotoID, size: CGSize(width: 260, height: 300))
                } else {
                    LinearGradient(
                        colors: [accentColor.opacity(0.85), accentColor.opacity(0.62)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .overlay {
                        Text(title)
                            .font(.system(size: 20, weight: .black, design: .serif))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 8)
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 146)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .padding(5)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.11), radius: 7, y: 3)

            Spacer(minLength: 2)

            if hasMonths {
                Button {
                    HapticsEngine.shared.selectionTick()
                    onOpenFirstMonth?()
                } label: {
                    HStack(spacing: 4) {
                        Text(String(localized: "Open \(firstMonthLabel)"))
                            .font(.system(size: 8.5, weight: .semibold, design: .default))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 7.5, weight: .bold))
                    }
                    .foregroundStyle(accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(accentColor.opacity(0.11), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(accentColor.opacity(0.24), lineWidth: 0.5)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
    }

    private func statBadge(text: String, tint: Color? = nil) -> some View {
        let color = tint ?? Color(white: 0.34)
        return Text(text)
            .font(.system(size: 7.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background((tint ?? Color.black).opacity(tint == nil ? 0.06 : 0.11), in: Capsule())
    }

    private func chapterTile(monthNumber m: Int) -> some View {
        let hasPhotos = activeMonthSet.contains(m)
        let isCleaned = cleanedMonthSet.contains(m)
        let label = MonthKey(year: 2026, month: m).shortMonthName

        return Button {
            HapticsEngine.shared.selectionTick()
            onSelectMonthIndex?(m)
        } label: {
            HStack(spacing: 2.5) {
                Text(label)
                    .font(.system(size: 7, weight: hasPhotos ? .bold : .medium, design: .default))
                    .foregroundStyle(
                        hasPhotos ? Color(red: 0.12, green: 0.11, blue: 0.10) : Color(white: 0.66)
                    )
                    .lineLimit(1)

                if isCleaned {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 6, weight: .bold))
                        .foregroundStyle(Color(red: 0.16, green: 0.66, blue: 0.34))
                } else if hasPhotos {
                    Circle()
                        .fill(accentColor)
                        .frame(width: 3, height: 3)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background(
                hasPhotos ? accentColor.opacity(0.09) : Color.black.opacity(0.025),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(
                        hasPhotos ? accentColor.opacity(0.22) : Color.black.opacity(0.04),
                        lineWidth: 0.45
                    )
            }
        }
        .buttonStyle(.plain)
        .disabled(onSelectMonthIndex == nil)
    }
}

/// 2-page open calendar spread for a month, matching Reference Image 4 fonts, grid lines, and proportions.
struct CalendarSpreadCard: View, Equatable {
    let summary: MonthSummary
    let isCleaned: Bool
    let accentColor: Color
    let activeMonthSet: Set<Int>
    let showsShadow: Bool
    let onSelectDay: ((Int) -> Void)?
    let onSelectMonthIndex: ((Int) -> Void)?

    private let grid: CalendarGridModel

    init(
        summary: MonthSummary,
        isCleaned: Bool,
        accentColor: Color,
        activeMonthSet: Set<Int> = [],
        showsShadow: Bool = true,
        onSelectDay: ((Int) -> Void)? = nil,
        onSelectMonthIndex: ((Int) -> Void)? = nil
    ) {
        self.summary = summary
        self.isCleaned = isCleaned
        self.accentColor = accentColor
        self.activeMonthSet = activeMonthSet
        self.showsShadow = showsShadow
        self.onSelectDay = onSelectDay
        self.onSelectMonthIndex = onSelectMonthIndex
        self.grid = CalendarGridModel.build(for: summary.key)
    }

    static func == (lhs: CalendarSpreadCard, rhs: CalendarSpreadCard) -> Bool {
        lhs.summary == rhs.summary
            && lhs.isCleaned == rhs.isCleaned
            && lhs.accentColor == rhs.accentColor
            && lhs.activeMonthSet == rhs.activeMonthSet
            && lhs.showsShadow == rhs.showsShadow
    }

    private var monthInkColor: Color {
        let rgb = MonthTheme.rgb(for: summary.key.month)
        return Color(red: rgb.0, green: rgb.1, blue: rgb.2)
    }

    var body: some View {
        VStack(spacing: 4) {
            header

            // Mixed-case weekday pill row (M Tu W Th F Sa Su)
            HStack(spacing: 1.5) {
                ForEach(Array(grid.headers.enumerated()), id: \.offset) { _, item in
                    Text(item.label)
                        .font(.system(size: 9.5, weight: .semibold, design: .default))
                        .foregroundStyle(monthInkColor.opacity(0.86))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 2.5)
                        .background(monthInkColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
            }
            .padding(.top, 2)

            // Crisp hairline spreadsheet calendar grid with flush square photo tiles
            GeometryReader { gridGeo in
                let rowH = max(18, gridGeo.size.height / CGFloat(grid.rowCount))
                let colW = max(18, gridGeo.size.width / 7.0)

                VStack(spacing: 0) {
                    ForEach(0..<grid.rowCount, id: \.self) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<7, id: \.self) { col in
                                let slotIndex = row * 7 + col
                                let day = slotIndex - grid.leadingBlanks + 1
                                let isWeekend = grid.headers[col].isWeekend
                                if day >= 1 && day <= grid.daysInMonth {
                                    dayCell(day: day, isWeekend: isWeekend)
                                        .frame(width: colW, height: rowH)
                                } else {
                                    emptyCell(day: nil, isWeekend: isWeekend)
                                        .frame(width: colW, height: rowH)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .aspectRatio(1.26, contentMode: .fit)
        .background(
            LinearGradient(
                colors: [
                    Color.white,
                    Color(white: 0.984)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .overlay {
            // Subtle center book spine gutter crease
            ZStack {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.055), .black.opacity(0.085), .white.opacity(0.22), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 20)

                Rectangle()
                    .fill(Color.black.opacity(0.05))
                    .frame(width: 0.5)
            }
            .allowsHitTesting(false)
        }
        .clipShape(BookSpreadShape(cornerRadius: 20, spineDip: 6))
        .overlay {
            BookSpreadShape(cornerRadius: 20, spineDip: 6)
                .stroke(Color.black.opacity(0.07), lineWidth: 0.6)
                .allowsHitTesting(false)
        }
        .shadow(
            color: showsShadow ? .black.opacity(0.28) : .clear,
            radius: showsShadow ? 16 : 0,
            y: showsShadow ? 9 : 0
        )
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(summary.key.shortMonthName)
                    .font(.system(size: 27, weight: .black, design: .serif))
                    .tracking(-0.5)
                    .foregroundStyle(monthInkColor)
                    .fixedSize()

                Text(String(summary.key.year))
                    .font(.system(size: 10.5, weight: .regular, design: .default))
                    .monospacedDigit()
                    .foregroundStyle(Color(white: 0.54))
                    .fixedSize()

                if isCleaned {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color(red: 0.16, green: 0.66, blue: 0.34))
                        .accessibilityLabel(Text("Cleaned"))
                }
            }

            Spacer(minLength: 2)

            // Single-line 12-month index strip matching Reference Image 4 (no indicator dot)
            HStack(spacing: 2.5) {
                ForEach(1...12, id: \.self) { m in
                    monthIndexButton(monthNumber: m)
                }
            }
            .minimumScaleFactor(0.75)

            Spacer(minLength: 2)

            Text(summary.key.monthNumberString)
                .font(.system(size: 23, weight: .black, design: .serif))
                .monospacedDigit()
                .foregroundStyle(monthInkColor)
                .fixedSize()
        }
        .padding(.top, 1)
    }

    private func monthIndexButton(monthNumber m: Int) -> some View {
        let active = m == summary.key.month
        let hasPhotos = activeMonthSet.contains(m)
        let label = MonthKey(year: summary.key.year, month: m).shortMonthName
        return Button {
            HapticsEngine.shared.selectionTick()
            onSelectMonthIndex?(m)
        } label: {
            Text(label)
                .font(.system(size: 5.2, weight: active ? .bold : .medium, design: .default))
                .lineLimit(1)
                .foregroundStyle(
                    active ? monthInkColor : (hasPhotos ? Color(white: 0.55) : Color(white: 0.78))
                )
                .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
        .disabled(onSelectMonthIndex == nil)
    }

    @ViewBuilder
    private func dayCell(day: Int, isWeekend: Bool) -> some View {
        if let coverID = summary.dayCovers[day] {
            Button {
                HapticsEngine.shared.tapOpen()
                onSelectDay?(day)
            } label: {
                ZStack(alignment: .topTrailing) {
                    AssetImageView(localID: coverID, size: CGSize(width: 96, height: 74))

                    LinearGradient(
                        colors: [.black.opacity(0.40), .black.opacity(0.06), .clear],
                        startPoint: .topTrailing,
                        endPoint: .bottomLeading
                    )

                    Text("\(day)")
                        .font(.system(size: 8.5, weight: .semibold, design: .default))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                        .padding(.trailing, 3.5)
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .overlay {
                    Rectangle()
                        .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.35)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(summary.key.monthName) \(day), photos"))
        } else {
            emptyCell(day: day, isWeekend: isWeekend)
        }
    }

    private func emptyCell(day: Int?, isWeekend: Bool) -> some View {
        ZStack(alignment: .topTrailing) {
            Color.white

            if let day {
                Text("\(day)")
                    .font(.system(size: 8.5, weight: .regular, design: .default))
                    .monospacedDigit()
                    .foregroundStyle(
                        isWeekend
                        ? Color(red: 0.79, green: 0.23, blue: 0.21)
                        : Color(white: 0.14)
                    )
                    .padding(.trailing, 3.5)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            Rectangle()
                .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.35)
        }
        .accessibilityLabel(day.map { Text("\(summary.key.monthName) \($0)") } ?? Text(""))
        .accessibilityHidden(day == nil)
    }
}
