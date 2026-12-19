import Photos
import Foundation

struct MonthKey: Hashable, Codable, Comparable, Identifiable {
    let year: Int
    let month: Int

    var id: String { "\(year)-\(month)" }

    init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    init(date: Date) {
        let c = Calendar.current.dateComponents([.year, .month], from: date)
        self.init(year: c.year ?? 1970, month: c.month ?? 1)
    }

    static func < (lhs: MonthKey, rhs: MonthKey) -> Bool {
        (lhs.year, lhs.month) < (rhs.year, rhs.month)
    }

    var startDate: Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: 1)) ?? .distantPast
    }

    var endDate: Date {
        Calendar.current.date(byAdding: .month, value: 1, to: startDate) ?? .distantFuture
    }

    var monthName: String { startDate.formatted(.dateTime.month(.wide)) }
    var shortMonthName: String { startDate.formatted(.dateTime.month(.abbreviated)).uppercased() }
    var monthNumberString: String { String(format: "%02d", month) }
    var title: String { startDate.formatted(.dateTime.month(.wide).year()) }

    var daysInMonth: Int {
        Calendar.current.range(of: .day, in: .month, for: startDate)?.count ?? 30
    }
}

struct MonthSummary: Identifiable, Hashable {
    let key: MonthKey
    let count: Int
    let coverID: String?
    let dayCovers: [Int: String]

    var id: MonthKey { key }

    init(key: MonthKey, count: Int, coverID: String?, dayCovers: [Int: String] = [:]) {
        self.key = key
        self.count = count
        self.coverID = coverID
        self.dayCovers = dayCovers
    }
}

struct YearSummary: Identifiable, Hashable {
    let year: Int
    let months: [MonthSummary]
    let coverID: String?
    var id: Int { year }
    var total: Int { months.reduce(0) { $0 + $1.count } }

    /// Full 12-month chronological spread list (Jan -> Dec) so the calendar book flips smoothly all year.
    var calendarMonths: [MonthSummary] {
        let byMonth = Dictionary(uniqueKeysWithValues: months.map { ($0.key.month, $0) })
        return (1...12).map { m in
            byMonth[m] ?? MonthSummary(key: MonthKey(year: year, month: m), count: 0, coverID: nil, dayCovers: [:])
        }
    }
}

enum BookCoverStyle: String, CaseIterable, Identifiable, Hashable {
    case yellow = "color:yellow"
    case forest = "color:forest"
    case terracotta = "color:terracotta"
    case cobalt = "color:cobalt"
    case plum = "color:plum"
    case obsidian = "color:obsidian"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .yellow: String(localized: "Sunlit Yellow")
        case .forest: String(localized: "Forest Green")
        case .terracotta: String(localized: "Terracotta")
        case .cobalt: String(localized: "Cobalt Blue")
        case .plum: String(localized: "Deep Plum")
        case .obsidian: String(localized: "Obsidian")
        }
    }

    var rgb: (Double, Double, Double) {
        switch self {
        case .yellow: (0.96, 0.78, 0.12)
        case .forest: (0.18, 0.78, 0.37)
        case .terracotta: (0.93, 0.29, 0.21)
        case .cobalt: (0.20, 0.41, 0.78)
        case .plum: (0.43, 0.25, 0.62)
        case .obsidian: (0.14, 0.14, 0.16)
        }
    }

    var accentRGB: (Double, Double, Double) {
        switch self {
        case .yellow: (0.36, 0.34, 0.10)
        case .forest: (0.09, 0.36, 0.18)
        case .terracotta: (0.44, 0.14, 0.11)
        case .cobalt: (0.12, 0.22, 0.45)
        case .plum: (0.24, 0.14, 0.36)
        case .obsidian: (0.12, 0.12, 0.14)
        }
    }

    static func defaultStyle(for year: Int) -> BookCoverStyle {
        switch abs(year) % 3 {
        case 1: return .forest
        case 0: return .terracotta
        default: return .yellow
        }
    }
}

enum BookCoverChoice: Hashable {
    case color(BookCoverStyle)
    case photo(String)
}

enum AlbumBookAccent: String, Hashable, Sendable {
    case onThisDay
    case favorites
    case recentHighlights
    case portraits
    case selfies
    case livePhotos
    case videos
    case panoramas
    case bursts
    case screenshots
    case custom

    var eyebrow: String {
        switch self {
        case .onThisDay: String(localized: "ON THIS DAY")
        case .favorites: String(localized: "FAVORITES")
        case .recentHighlights: String(localized: "RECENT")
        case .portraits: String(localized: "PORTRAITS")
        case .selfies: String(localized: "SELFIES")
        case .livePhotos: String(localized: "LIVE PHOTOS")
        case .videos: String(localized: "VIDEOS")
        case .panoramas: String(localized: "PANORAMAS")
        case .bursts: String(localized: "BURSTS")
        case .screenshots: String(localized: "SCREENSHOTS")
        case .custom: String(localized: "ALBUM")
        }
    }

    var symbolName: String {
        switch self {
        case .onThisDay: "calendar.badge.clock"
        case .favorites: "star.fill"
        case .recentHighlights: "clock.arrow.circlepath"
        case .portraits: "person.crop.rectangle"
        case .selfies: "face.smiling"
        case .livePhotos: "livephoto"
        case .videos: "video.fill"
        case .panoramas: "pano"
        case .bursts: "square.stack.3d.forward.dottedline"
        case .screenshots: "camera.viewfinder"
        case .custom: "photo.on.rectangle.angled"
        }
    }

    var clothRGB: (Double, Double, Double) {
        switch self {
        case .onThisDay: (0.60, 0.20, 0.40)
        case .favorites: (0.56, 0.41, 0.14)
        case .recentHighlights: (0.20, 0.34, 0.64)
        case .portraits: (0.22, 0.30, 0.58)
        case .selfies: (0.58, 0.26, 0.22)
        case .livePhotos: (0.14, 0.44, 0.34)
        case .videos: (0.36, 0.20, 0.54)
        case .panoramas: (0.15, 0.38, 0.48)
        case .bursts: (0.48, 0.34, 0.16)
        case .screenshots: (0.26, 0.29, 0.36)
        case .custom: (0.28, 0.29, 0.34)
        }
    }
}

struct AlbumSummary: Identifiable, Hashable {
    let id: String
    let title: String
    let count: Int
    let coverID: String?
    let isStarred: Bool
    let accent: AlbumBookAccent
    let months: [MonthSummary]

    init(
        id: String,
        title: String,
        count: Int,
        coverID: String?,
        isStarred: Bool,
        accent: AlbumBookAccent = .custom,
        months: [MonthSummary] = []
    ) {
        self.id = id
        self.title = title
        self.count = count
        self.coverID = coverID
        self.isStarred = isStarred
        self.accent = accent
        self.months = months
    }
}

enum WheelShelfItem: Identifiable, Hashable {
    case year(YearSummary)
    case album(AlbumSummary)

    var id: String {
        switch self {
        case .year(let y): "year-\(y.year)"
        case .album(let a): "album-\(a.id)"
        }
    }

    var count: Int {
        switch self {
        case .year(let y): y.total
        case .album(let a): a.count
        }
    }
}

enum CleanupScope: Hashable {
    case month(MonthKey)
    case year(Int)
    case album(id: String, title: String)
    case screenshots

    var backLabel: String {
        switch self {
        case .month(let m): String(m.year)
        case .year(let y): String(y)
        case .album(_, let title): title
        case .screenshots: String(localized: "Screenshots")
        }
    }

    var completionTitle: String {
        switch self {
        case .month(let m): String(localized: "\(m.monthName) Cleaned")
        case .year(let y): String(localized: "\(String(y)) Cleaned")
        case .album(_, let title): String(localized: "\(title) Cleaned")
        case .screenshots: String(localized: "Screenshots Cleaned")
        }
    }

    var shareSubtitle: String {
        switch self {
        case .month(let m): m.title
        case .year(let y): String(y)
        case .album(_, let title): title
        case .screenshots: String(localized: "Screenshots")
        }
    }

    var monthKey: MonthKey? {
        if case .month(let m) = self { return m }
        return nil
    }
}

enum MonthTheme {
    /// Per-month editorial ink RGB palette: Jan brick red, Feb gold, Mar sage green, Apr-Dec curated.
    static func rgb(for month: Int) -> (Double, Double, Double) {
        switch month {
        case 1: (0.68, 0.29, 0.27)  // Jan brick red
        case 2: (0.72, 0.56, 0.22)  // Feb gold
        case 3: (0.22, 0.50, 0.41)  // Mar sage green
        case 4: (0.66, 0.36, 0.42)  // Apr dusty rose
        case 5: (0.26, 0.46, 0.68)  // May cobalt
        case 6: (0.46, 0.38, 0.68)  // Jun iris
        case 7: (0.78, 0.38, 0.18)  // Jul burnt orange
        case 8: (0.18, 0.54, 0.58)  // Aug ocean teal
        case 9: (0.56, 0.38, 0.26)  // Sep walnut
        case 10: (0.74, 0.30, 0.36) // Oct crimson
        case 11: (0.36, 0.44, 0.30) // Nov olive
        case 12: (0.22, 0.38, 0.56) // Dec slate blue
        default: (0.22, 0.50, 0.41)
        }
    }
}

/// Pure, locale-configurable calendar grid calculator (unit-testable).
struct CalendarGridModel: Equatable {
    struct WeekdayHeader: Equatable {
        let label: String
        let isWeekend: Bool
    }

    let leadingBlanks: Int
    let daysInMonth: Int
    let rowCount: Int
    let trailingBlanks: Int
    let headers: [WeekdayHeader]

    static func build(for month: MonthKey, calendar: Calendar = .current) -> CalendarGridModel {
        let weekdayOfFirst = calendar.component(.weekday, from: month.startDate)
        let lead = (weekdayOfFirst - calendar.firstWeekday + 7) % 7
        let days = month.daysInMonth
        let total = lead + days
        let rows = max(5, Int(ceil(Double(total) / 7.0)))
        let trail = rows * 7 - total

        let symbols = calendar.shortWeekdaySymbols
        let start = max(0, calendar.firstWeekday - 1)
        let headers = (0..<7).map { offset in
            let index = (start + offset) % 7
            let weekdayNumber = index + 1
            let raw = symbols[index]
            let isMonWedFri = weekdayNumber == 2 || weekdayNumber == 4 || weekdayNumber == 6
            let label: String
            if isMonWedFri, let first = raw.first, first.isASCII {
                label = String(first)
            } else {
                label = String(raw.prefix(2))
            }
            return WeekdayHeader(label: label, isWeekend: weekdayNumber == 1 || weekdayNumber == 7)
        }

        return CalendarGridModel(
            leadingBlanks: lead,
            daysInMonth: days,
            rowCount: rows,
            trailingBlanks: trail,
            headers: headers
        )
    }
}

struct LibraryStats: Hashable, Sendable {
    var totalItems = 0
    var yearCount = 0
    var videoCount = 0
    var screenshotCount = 0
    var burstCount = 0
    var estimatedFreeableBytes: Int64 = 0

    static let empty = LibraryStats()
}

struct OnThisDayGroup: Identifiable {
    let year: Int
    let items: [PhotoItem]
    var id: Int { year }
}

/// Lightweight wrapper around PHAsset. Identity is the asset's localIdentifier.
struct PhotoItem: Identifiable, Hashable, @unchecked Sendable {
    let asset: PHAsset
    let id: String
    private let overrideDate: Date?
    private let overrideDuration: TimeInterval?
    private let overrideIsVideo: Bool?
    private let overrideIsScreenshot: Bool?
    private let overrideIsFavorite: Bool?

    init(asset: PHAsset) {
        self.asset = asset
        self.id = asset.localIdentifier
        self.overrideDate = nil
        self.overrideDuration = nil
        self.overrideIsVideo = nil
        self.overrideIsScreenshot = nil
        self.overrideIsFavorite = nil
    }

    init(
        testID: String,
        date: Date = .now,
        duration: TimeInterval = 0,
        isVideo: Bool = false,
        isScreenshot: Bool = false,
        isFavorite: Bool = false
    ) {
        self.asset = PHAsset()
        self.id = testID
        self.overrideDate = date
        self.overrideDuration = duration
        self.overrideIsVideo = isVideo
        self.overrideIsScreenshot = isScreenshot
        self.overrideIsFavorite = isFavorite
    }

    var date: Date { overrideDate ?? asset.creationDate ?? .distantPast }
    var isVideo: Bool { overrideIsVideo ?? (asset.mediaType == .video) }
    var isLivePhoto: Bool { asset.mediaSubtypes.contains(.photoLive) }
    var isScreenshot: Bool { overrideIsScreenshot ?? asset.mediaSubtypes.contains(.photoScreenshot) }
    var isScreenRecording: Bool { asset.mediaSubtypes.contains(.videoScreenRecording) }
    var isBurst: Bool { asset.burstIdentifier != nil }
    var isFavorite: Bool { overrideIsFavorite ?? asset.isFavorite }
    var duration: TimeInterval { overrideDuration ?? asset.duration }

    var durationText: String? {
        guard isVideo, duration > 0 else { return nil }
        let totalSeconds = Int(duration.rounded())
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    var shortMediaLabel: String {
        if isScreenRecording { return String(localized: "Screen recording") }
        if isVideo { return String(localized: "Video") }
        if isScreenshot { return String(localized: "Screenshot") }
        if isLivePhoto { return String(localized: "Live Photo") }
        if isBurst { return String(localized: "Burst photo") }
        return String(localized: "Photo")
    }

    static func == (l: PhotoItem, r: PhotoItem) -> Bool { l.id == r.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// One swipeable unit: a single photo/video, or a stack of similar shots.
struct PhotoCard: Identifiable, Hashable {
    let id: String
    let items: [PhotoItem]
    let bestID: String

    var isStack: Bool { items.count > 1 }
    var best: PhotoItem { items.first { $0.id == bestID } ?? items[0] }
    var date: Date { items[0].date }
}

enum CleanupSortOrder: String, CaseIterable, Identifiable {
    case date
    case largest
    case suggested

    var id: String { rawValue }

    var title: String {
        switch self {
        case .date: String(localized: "Date")
        case .largest: String(localized: "Largest First")
        case .suggested: String(localized: "Suggested")
        }
    }

    var systemImage: String {
        switch self {
        case .date: "calendar"
        case .largest: "internaldrive"
        case .suggested: "sparkles"
        }
    }
}

struct CleanedMonth: Codable, Identifiable, Equatable {
    let key: MonthKey
    var date: Date
    var freedBytes: Int64
    var deleted: Int
    var kept: Int
    var id: MonthKey { key }
}

enum Bytes {
    static func string(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}

enum SettingsKey {
    static let reminderEnabled = "reminderEnabled"
    static let reminderMinutes = "reminderMinutes"
    static let hasCompletedOnboarding = "hasCompletedOnboarding"
}

enum Suggestion {
    /// The not-yet-cleaned month with the most photos.
    static func nextMonth(years: [YearSummary], cleaned: Set<MonthKey>) -> MonthSummary? {
        years.flatMap(\.months)
            .filter { !cleaned.contains($0.key) }
            .max { $0.count < $1.count }
    }
}
