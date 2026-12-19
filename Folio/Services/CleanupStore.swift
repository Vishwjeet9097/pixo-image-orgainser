import Foundation
import Observation

/// Persists cleaned month records and yearbook customizations. Stores only identifiers and numbers, never photos.
@MainActor @Observable
final class CleanupStore {
    private struct StoreData: Codable {
        var records: [CleanedMonth] = []
        var yearCovers: [Int: String] = [:]
        var yearTitles: [Int: String] = [:]
    }

    private(set) var records: [CleanedMonth] = []
    private(set) var yearCovers: [Int: String] = [:]
    private(set) var yearTitles: [Int: String] = [:]
    @ObservationIgnored private let url: URL

    init(url: URL? = nil) {
        if let url {
            self.url = url
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.url = base.appending(path: "cleanup-history.json")
        }
        load()
    }

    var cleanedKeys: Set<MonthKey> { Set(records.map(\.key)) }
    var totalFreed: Int64 { records.reduce(0) { $0 + $1.freedBytes } }

    func isCleaned(_ key: MonthKey) -> Bool { records.contains { $0.key == key } }

    func markCleaned(_ key: MonthKey, freed: Int64, deleted: Int, kept: Int) {
        if let index = records.firstIndex(where: { $0.key == key }) {
            let previous = records[index]
            records[index] = CleanedMonth(
                key: key,
                date: .now,
                freedBytes: previous.freedBytes + freed,
                deleted: previous.deleted + deleted,
                kept: kept
            )
        } else {
            records.append(CleanedMonth(key: key, date: .now, freedBytes: freed, deleted: deleted, kept: kept))
        }
        save()
    }

    func coverID(for year: YearSummary) -> String? {
        yearCovers[year.year] ?? year.coverID
    }

    func coverChoice(for year: YearSummary) -> BookCoverChoice {
        if let saved = yearCovers[year.year] {
            if let style = BookCoverStyle(rawValue: saved) {
                return .color(style)
            }
            return .photo(saved)
        }
        return .color(BookCoverStyle.defaultStyle(for: year.year))
    }

    func setCover(_ assetID: String?, for year: Int) {
        if let assetID {
            yearCovers[year] = assetID
        } else {
            yearCovers.removeValue(forKey: year)
        }
        save()
    }

    func title(for year: Int) -> String {
        if let custom = yearTitles[year]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return String(localized: "My \(String(year))")
    }

    func setTitle(_ title: String, for year: Int) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            yearTitles.removeValue(forKey: year)
        } else {
            yearTitles[year] = trimmed
        }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: url) else { return }
        if let decoded = try? JSONDecoder().decode(StoreData.self, from: data) {
            records = decoded.records
            yearCovers = decoded.yearCovers
            yearTitles = decoded.yearTitles
        } else if let legacy = try? JSONDecoder().decode([CleanedMonth].self, from: data) {
            records = legacy
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = StoreData(records: records, yearCovers: yearCovers, yearTitles: yearTitles)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
