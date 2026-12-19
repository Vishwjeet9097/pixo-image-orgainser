import AVFoundation
import Observation
import Photos
import UIKit

final class LibraryObserver: NSObject, PHPhotoLibraryChangeObserver {
    var onChange: (@Sendable () -> Void)?
    func photoLibraryDidChange(_ changeInstance: PHChange) { onChange?() }
}

private final class RequestGate<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?
    private var requestID: PHImageRequestID = PHInvalidImageRequestID
    private var finished = false
    private var cancelled = false

    func attach(_ cont: CheckedContinuation<T?, Never>) {
        let shouldResumeImmediately: Bool
        lock.lock()
        if cancelled || finished {
            shouldResumeImmediately = !finished
            finished = true
        } else {
            continuation = cont
            shouldResumeImmediately = false
        }
        lock.unlock()
        if shouldResumeImmediately {
            cont.resume(returning: nil)
        }
    }

    func setRequestID(_ id: PHImageRequestID) -> PHImageRequestID? {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { return id }
        requestID = id
        return nil
    }

    func resume(with value: T?) {
        let cont: CheckedContinuation<T?, Never>?
        lock.lock()
        if finished {
            cont = nil
        } else {
            finished = true
            cont = continuation
            continuation = nil
        }
        lock.unlock()
        cont?.resume(returning: value)
    }

    func cancel() -> PHImageRequestID? {
        let cont: CheckedContinuation<T?, Never>?
        let idToCancel: PHImageRequestID?
        lock.lock()
        cancelled = true
        idToCancel = requestID != PHInvalidImageRequestID ? requestID : nil
        if finished {
            cont = nil
        } else {
            finished = true
            cont = continuation
            continuation = nil
        }
        lock.unlock()
        cont?.resume(returning: nil)
        return idToCancel
    }
}

@MainActor @Observable
final class PhotoLibraryService {
    enum Access { case notDetermined, denied, authorized, limited }

    private(set) var access: Access = .notDetermined
    private(set) var years: [YearSummary] = []
    private(set) var albums: [AlbumSummary] = []
    private(set) var stats: LibraryStats = .empty
    private(set) var isLoading = false
    private(set) var hasLoadedIndex = false
    private(set) var hasWarmedInitialCovers = false

    @ObservationIgnored private let imageManager = PHCachingImageManager()
    @ObservationIgnored private let observer = LibraryObserver()
    @ObservationIgnored private var sizeCache: [String: Int64] = [:]
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var activeIndexTask: Task<Void, Never>?
    @ObservationIgnored private var warmTask: Task<Void, Never>?
    @ObservationIgnored private let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 900
        cache.totalCostLimit = 180 * 1024 * 1024
        return cache
    }()

    init() {
        refreshAccess()
        observer.onChange = { [weak self] in
            Task { @MainActor in self?.scheduleReload() }
        }
        PHPhotoLibrary.shared().register(observer)
    }

    // MARK: Authorization

    @discardableResult
    func refreshAccess() -> Access {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: access = .authorized
        case .limited: access = .limited
        case .notDetermined: access = .notDetermined
        default: access = .denied
        }
        return access
    }

    func requestAccess() async {
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        refreshAccess()
    }

    // MARK: Index

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { await loadIndex() }
        }
    }

    func loadIndex() async {
        guard access == .authorized || access == .limited else { return }
        if let activeIndexTask {
            await activeIndexTask.value
            return
        }
        let task = Task { @MainActor in
            isLoading = true
            let result = await Task.detached(priority: .userInitiated) {
                PhotoLibraryService.buildIndex()
            }.value
            years = result.years
            albums = result.albums
            stats = result.stats
            hasLoadedIndex = true
            if years.isEmpty && albums.isEmpty {
                hasWarmedInitialCovers = true
            }
            isLoading = false
        }
        activeIndexTask = task
        await task.value
        activeIndexTask = nil
    }

    nonisolated static let onThisDayAlbumID = "pixo:on-this-day"
    nonisolated static let favoritesAlbumID = "pixo:favorites"
    nonisolated static let recentHighlightsAlbumID = "pixo:last-30-days"
    nonisolated static let portraitsAlbumID = "pixo:portraits"
    nonisolated static let livePhotosAlbumID = "pixo:live-photos"
    nonisolated static let videosAlbumID = "pixo:videos"
    nonisolated static let panoramasAlbumID = "pixo:panoramas"
    nonisolated static let burstsAlbumID = "pixo:bursts"
    nonisolated static let screenshotsAlbumID = "pixo:screenshots"

    private final class CuratedBucket {
        let id: String
        let title: String
        let isStarred: Bool
        let accent: AlbumBookAccent

        var count = 0
        var monthCounts: [MonthKey: Int] = [:]
        var monthCovers: [MonthKey: (id: String, fav: Bool)] = [:]
        var dayCovers: [MonthKey: [Int: (id: String, fav: Bool)]] = [:]
        var bestCover: (id: String, fav: Bool, isImage: Bool)?

        init(id: String, title: String, isStarred: Bool, accent: AlbumBookAccent) {
            self.id = id
            self.title = title
            self.isStarred = isStarred
            self.accent = accent
        }

        func record(asset: PHAsset, key: MonthKey, day: Int) {
            count += 1
            monthCounts[key, default: 0] += 1

            let isImage = asset.mediaType == .image
            let isFav = asset.isFavorite
            let localID = asset.localIdentifier

            if let cur = bestCover {
                let beatsCurrent = (!cur.fav && isFav && (isImage || !cur.isImage))
                    || (cur.fav == isFav && !cur.isImage && isImage)
                    || (cur.fav == isFav && cur.isImage == isImage)
                if beatsCurrent {
                    bestCover = (localID, isFav, isImage)
                }
            } else {
                bestCover = (localID, isFav, isImage)
            }

            if isImage || monthCovers[key] == nil {
                if let cur = monthCovers[key] {
                    if (!cur.fav && isFav) || (cur.fav == isFav && isImage) {
                        monthCovers[key] = (localID, isFav)
                    }
                } else {
                    monthCovers[key] = (localID, isFav)
                }

                if let curDay = dayCovers[key]?[day] {
                    if (!curDay.fav && isFav) || (curDay.fav == isFav && isImage) {
                        dayCovers[key, default: [:]][day] = (localID, isFav)
                    }
                } else {
                    dayCovers[key, default: [:]][day] = (localID, isFav)
                }
            }
        }

        func buildSummary() -> AlbumSummary? {
            guard count > 0 else { return nil }
            let months = monthCounts.keys.sorted().map { key in
                MonthSummary(
                    key: key,
                    count: monthCounts[key] ?? 0,
                    coverID: monthCovers[key]?.id,
                    dayCovers: (dayCovers[key] ?? [:]).mapValues(\.id)
                )
            }
            return AlbumSummary(
                id: id,
                title: title,
                count: count,
                coverID: bestCover?.id ?? months.last?.coverID ?? months.first?.coverID,
                isStarred: isStarred,
                accent: accent,
                months: months
            )
        }
    }

    nonisolated static func buildIndex() -> (years: [YearSummary], albums: [AlbumSummary], stats: LibraryStats) {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        opts.predicate = NSPredicate(format: "mediaType == %ld OR mediaType == %ld",
                                     PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        let fetch = PHAsset.fetchAssets(with: opts)
        let cal = Calendar.current
        let now = Date.now
        let todayComps = cal.dateComponents([.year, .month, .day], from: now)
        let todayYear = todayComps.year ?? 2026
        let todayMonth = todayComps.month ?? 1
        let todayDay = todayComps.day ?? 1
        let thirtyDaysAgo = cal.date(byAdding: .day, value: -30, to: now) ?? .distantPast

        var counts: [MonthKey: Int] = [:]
        var covers: [MonthKey: (id: String, fav: Bool)] = [:]
        var dayCovers: [MonthKey: [Int: (id: String, fav: Bool)]] = [:]

        let onThisDayPastBucket = CuratedBucket(
            id: onThisDayAlbumID,
            title: String(localized: "On This Day"),
            isStarred: true,
            accent: .onThisDay
        )
        let onThisDayAllBucket = CuratedBucket(
            id: onThisDayAlbumID,
            title: String(localized: "On This Day"),
            isStarred: true,
            accent: .onThisDay
        )
        let favoritesBucket = CuratedBucket(
            id: favoritesAlbumID,
            title: String(localized: "Favorites"),
            isStarred: true,
            accent: .favorites
        )
        let recentBucket = CuratedBucket(
            id: recentHighlightsAlbumID,
            title: String(localized: "Last 30 Days"),
            isStarred: false,
            accent: .recentHighlights
        )
        let portraitsBucket = CuratedBucket(
            id: portraitsAlbumID,
            title: String(localized: "Portraits"),
            isStarred: false,
            accent: .portraits
        )
        let liveBucket = CuratedBucket(
            id: livePhotosAlbumID,
            title: String(localized: "Live Photos"),
            isStarred: false,
            accent: .livePhotos
        )
        let videosBucket = CuratedBucket(
            id: videosAlbumID,
            title: String(localized: "Videos"),
            isStarred: false,
            accent: .videos
        )
        let panoramasBucket = CuratedBucket(
            id: panoramasAlbumID,
            title: String(localized: "Panoramas"),
            isStarred: false,
            accent: .panoramas
        )
        let burstsBucket = CuratedBucket(
            id: burstsAlbumID,
            title: String(localized: "Bursts"),
            isStarred: false,
            accent: .bursts
        )
        let screenshotsBucket = CuratedBucket(
            id: screenshotsAlbumID,
            title: String(localized: "Screenshots"),
            isStarred: false,
            accent: .screenshots
        )

        var totalItems = 0
        var videoCount = 0
        var screenshotCount = 0
        var burstCount = 0
        var candidateAssets: [PHAsset] = []
        var prevDate: Date?
        var prevWasImage = false

        fetch.enumerateObjects { asset, _, _ in
            guard let date = asset.creationDate else { return }
            totalItems += 1

            let c = cal.dateComponents([.year, .month, .day], from: date)
            let year = c.year ?? 1970
            let month = c.month ?? 1
            let day = c.day ?? 1
            let key = MonthKey(year: year, month: month)

            counts[key, default: 0] += 1

            if month == todayMonth && day == todayDay {
                onThisDayAllBucket.record(asset: asset, key: key, day: day)
                if year < todayYear {
                    onThisDayPastBucket.record(asset: asset, key: key, day: day)
                }
            }
            if asset.isFavorite {
                favoritesBucket.record(asset: asset, key: key, day: day)
            }
            if date >= thirtyDaysAgo {
                recentBucket.record(asset: asset, key: key, day: day)
            }

            if asset.mediaType == .video {
                videoCount += 1
                videosBucket.record(asset: asset, key: key, day: day)
                if asset.duration >= 10 { candidateAssets.append(asset) }
                prevWasImage = false
            } else if asset.mediaType == .image {
                if asset.mediaSubtypes.contains(.photoDepthEffect) {
                    portraitsBucket.record(asset: asset, key: key, day: day)
                }
                if asset.mediaSubtypes.contains(.photoLive) {
                    liveBucket.record(asset: asset, key: key, day: day)
                }
                if asset.mediaSubtypes.contains(.photoPanorama) {
                    panoramasBucket.record(asset: asset, key: key, day: day)
                }
                if asset.mediaSubtypes.contains(.photoScreenshot) {
                    screenshotCount += 1
                    screenshotsBucket.record(asset: asset, key: key, day: day)
                    candidateAssets.append(asset)
                }
                if asset.burstIdentifier != nil {
                    burstsBucket.record(asset: asset, key: key, day: day)
                }

                let isRapid = asset.burstIdentifier != nil
                    || (prevWasImage && prevDate.map { date.timeIntervalSince($0) <= 5 } ?? false)
                if isRapid {
                    burstCount += 1
                    candidateAssets.append(asset)
                }
                prevWasImage = true

                if let cur = covers[key] {
                    if !cur.fav && asset.isFavorite { covers[key] = (asset.localIdentifier, true) }
                } else {
                    covers[key] = (asset.localIdentifier, asset.isFavorite)
                }

                if let curDay = dayCovers[key]?[day] {
                    if !curDay.fav && asset.isFavorite {
                        dayCovers[key, default: [:]][day] = (asset.localIdentifier, true)
                    }
                } else {
                    dayCovers[key, default: [:]][day] = (asset.localIdentifier, asset.isFavorite)
                }
            }
            prevDate = date
        }

        // Fast sample-based estimate of reclaimable bytes without blocking startup.
        var estimatedBytes: Int64 = 0
        if !candidateAssets.isEmpty {
            let maxSamples = 180
            let step = max(1, candidateAssets.count / maxSamples)
            var sampledBytes: Int64 = 0
            var sampledCount = 0
            for idx in stride(from: 0, to: candidateAssets.count, by: step) {
                sampledBytes += fileSize(of: candidateAssets[idx])
                sampledCount += 1
            }
            if sampledCount > 0 {
                estimatedBytes = Int64(Double(sampledBytes) / Double(sampledCount) * Double(candidateAssets.count))
            }
        }

        let byYear = Dictionary(grouping: counts.keys, by: \.year)
        let years = byYear.keys.sorted(by: >).map { year in
            let months = (byYear[year] ?? []).sorted().map { key in
                let mappedDays = (dayCovers[key] ?? [:]).mapValues(\.id)
                return MonthSummary(
                    key: key,
                    count: counts[key] ?? 0,
                    coverID: covers[key]?.id,
                    dayCovers: mappedDays
                )
            }
            return YearSummary(year: year, months: months, coverID: months.compactMap(\.coverID).first)
        }

        let stats = LibraryStats(
            totalItems: totalItems,
            yearCount: years.count,
            videoCount: videoCount,
            screenshotCount: screenshotCount,
            burstCount: burstCount,
            estimatedFreeableBytes: estimatedBytes
        )

        let effectiveOnThisDay = onThisDayPastBucket.count > 0 ? onThisDayPastBucket : onThisDayAllBucket
        let curatedSummaries: [AlbumSummary] = [
            effectiveOnThisDay.buildSummary(),
            favoritesBucket.buildSummary(),
            recentBucket.count >= 2 ? recentBucket.buildSummary() : nil,
            portraitsBucket.buildSummary(),
            liveBucket.buildSummary(),
            videosBucket.buildSummary(),
            panoramasBucket.buildSummary(),
            burstsBucket.buildSummary(),
            screenshotsBucket.buildSummary()
        ].compactMap { $0 }

        let albums = buildAlbumIndex(curated: curatedSummaries)
        return (years, albums, stats)
    }

    nonisolated private static func buildAlbumIndex(curated: [AlbumSummary]) -> [AlbumSummary] {
        var summaries: [AlbumSummary] = []
        let cal = Calendar.current

        func appendCollections(
            _ fetch: PHFetchResult<PHAssetCollection>,
            starred: Bool,
            accent: AlbumBookAccent,
            insertAtStart: Bool = false
        ) {
            fetch.enumerateObjects { collection, _, _ in
                let opts = PHFetchOptions()
                opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                opts.predicate = NSPredicate(
                    format: "mediaType == %ld OR mediaType == %ld",
                    PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue
                )
                let assets = PHAsset.fetchAssets(in: collection, options: opts)
                guard assets.count > 0 else { return }

                var counts: [MonthKey: Int] = [:]
                var covers: [MonthKey: (id: String, fav: Bool)] = [:]
                var dayCovers: [MonthKey: [Int: (id: String, fav: Bool)]] = [:]

                assets.enumerateObjects { asset, _, _ in
                    let date = asset.creationDate ?? .now
                    let c = cal.dateComponents([.year, .month, .day], from: date)
                    let key = MonthKey(year: c.year ?? 1970, month: c.month ?? 1)
                    let day = c.day ?? 1

                    counts[key, default: 0] += 1

                    if asset.mediaType == .image {
                        if let cur = covers[key] {
                            if !cur.fav && asset.isFavorite { covers[key] = (asset.localIdentifier, true) }
                        } else {
                            covers[key] = (asset.localIdentifier, asset.isFavorite)
                        }

                        if let curDay = dayCovers[key]?[day] {
                            if !curDay.fav && asset.isFavorite {
                                dayCovers[key, default: [:]][day] = (asset.localIdentifier, true)
                            }
                        } else {
                            dayCovers[key, default: [:]][day] = (asset.localIdentifier, asset.isFavorite)
                        }
                    }
                }

                let months = counts.keys.sorted().map { key in
                    MonthSummary(
                        key: key,
                        count: counts[key] ?? 0,
                        coverID: covers[key]?.id,
                        dayCovers: (dayCovers[key] ?? [:]).mapValues(\.id)
                    )
                }

                let summary = AlbumSummary(
                    id: collection.localIdentifier,
                    title: collection.localizedTitle ?? String(localized: "Album"),
                    count: assets.count,
                    coverID: assets.firstObject?.localIdentifier,
                    isStarred: starred,
                    accent: accent,
                    months: months
                )
                if insertAtStart {
                    summaries.insert(summary, at: 0)
                } else {
                    summaries.append(summary)
                }
            }
        }

        // Order: On This Day, Favorites, Last 30 Days, Portraits, Selfies, Live Photos, Videos, Panoramas, Bursts, Screenshots, User Albums
        summaries.append(contentsOf: curated)

        var selfieAlbums: [AlbumSummary] = []
        let selfiesFetch = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumSelfPortraits, options: nil)
        let beforeCount = summaries.count
        appendCollections(selfiesFetch, starred: false, accent: .selfies)
        if summaries.count > beforeCount {
            selfieAlbums = Array(summaries.dropFirst(beforeCount))
            summaries.removeSubrange(beforeCount..<summaries.count)
        }
        if !selfieAlbums.isEmpty {
            let insertIdx = min(summaries.count, 4)
            summaries.insert(contentsOf: selfieAlbums, at: insertIdx)
        }

        appendCollections(
            PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil),
            starred: false,
            accent: .custom
        )

        return summaries
    }

    // MARK: Fetching

    func items(in scope: CleanupScope) async -> [PhotoItem] {
        switch scope {
        case .month(let key):
            return await items(in: key)
        case .year(let year):
            let cal = Calendar.current
            guard let start = cal.date(from: DateComponents(year: year, month: 1, day: 1)),
                  let end = cal.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else { return [] }
            return await Task.detached(priority: .userInitiated) {
                PhotoLibraryService.fetchItems(from: start, to: end)
            }.value
        case .album(let id, _):
            return await Task.detached(priority: .userInitiated) {
                PhotoLibraryService.fetchItems(inAlbumID: id)
            }.value
        case .screenshots:
            return await Task.detached(priority: .userInitiated) {
                PhotoLibraryService.fetchScreenshots(ascending: true)
            }.value
        }
    }

    func screenshotItems() async -> [PhotoItem] {
        guard access == .authorized || access == .limited else { return [] }
        return await Task.detached(priority: .userInitiated) {
            PhotoLibraryService.fetchScreenshots(ascending: false)
        }.value
    }

    nonisolated private static func fetchScreenshots(ascending: Bool) -> [PhotoItem] {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: ascending)]
        opts.predicate = NSPredicate(format: "mediaType == %ld", PHAssetMediaType.image.rawValue)

        if let smartAlbum = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum,
            subtype: .smartAlbumScreenshots,
            options: nil
        ).firstObject {
            let result = PHAsset.fetchAssets(in: smartAlbum, options: opts)
            var out: [PhotoItem] = []
            out.reserveCapacity(result.count)
            result.enumerateObjects { asset, _, _ in
                out.append(PhotoItem(asset: asset))
            }
            return out
        }

        let allImages = PHAsset.fetchAssets(with: opts)
        var out: [PhotoItem] = []
        allImages.enumerateObjects { asset, _, _ in
            if asset.mediaSubtypes.contains(.photoScreenshot) {
                out.append(PhotoItem(asset: asset))
            }
        }
        return out
    }

    func items(onDay day: Int, in month: MonthKey, albumID: String? = nil) async -> [PhotoItem] {
        let cal = Calendar.current
        guard let start = cal.date(from: DateComponents(year: month.year, month: month.month, day: day)),
              let end = cal.date(byAdding: .day, value: 1, to: start) else { return [] }
        return await Task.detached(priority: .userInitiated) {
            if let albumID {
                return PhotoLibraryService.fetchItems(inAlbumID: albumID, from: start, to: end)
            }
            return PhotoLibraryService.fetchItems(from: start, to: end)
        }.value
    }

    func prewarmThumbnails(for assetIDs: [String], pixelSize: CGSize) {
        guard !assetIDs.isEmpty else { return }
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: assetIDs, options: nil)
        var assets: [PHAsset] = []
        assets.reserveCapacity(fetch.count)
        fetch.enumerateObjects { asset, _, _ in assets.append(asset) }
        guard !assets.isEmpty else { return }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = true
        imageManager.startCachingImages(for: assets, targetSize: pixelSize, contentMode: .aspectFill, options: opts)
    }

    struct WheelWarmRequest: Sendable, Hashable {
        let id: String
        let pixelSize: CGSize

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
            hasher.combine(Int(pixelSize.width.rounded()))
            hasher.combine(Int(pixelSize.height.rounded()))
        }

        static func == (lhs: WheelWarmRequest, rhs: WheelWarmRequest) -> Bool {
            lhs.id == rhs.id
                && Int(lhs.pixelSize.width.rounded()) == Int(rhs.pixelSize.width.rounded())
                && Int(lhs.pixelSize.height.rounded()) == Int(rhs.pixelSize.height.rounded())
        }
    }

    /// Pre-warms `PHCachingImageManager` AND pre-hydrates `thumbnailCache` in memory so wheel rotation never stalls.
    func warmWheelThumbnails(for assetIDs: [String], pixelSize: CGSize) {
        warmWheelThumbnails(for: assetIDs.map { WheelWarmRequest(id: $0, pixelSize: pixelSize) })
    }

    /// Awaits initial wheel cover warming (capped at `maxWaitSeconds`) so splash/onboarding drops straight into crisp artwork.
    func prepareInitialShelfCovers(
        for assetIDs: [String],
        pixelSize: CGSize,
        maxWaitSeconds: TimeInterval = 1.4
    ) async {
        let priorityIDs = Array(assetIDs.prefix(8))
        guard !priorityIDs.isEmpty else {
            hasWarmedInitialCovers = true
            return
        }

        let uncached = priorityIDs.filter {
            cachedThumbnail(forID: $0, size: pixelSize, contentMode: .aspectFill) == nil
        }
        if uncached.isEmpty {
            hasWarmedInitialCovers = true
            return
        }

        prewarmThumbnails(for: uncached, pixelSize: pixelSize)

        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: uncached, options: nil)
        var byID: [String: PHAsset] = [:]
        fetch.enumerateObjects { asset, _, _ in byID[asset.localIdentifier] = asset }
        let assets = uncached.compactMap { byID[$0] }

        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor [weak self] in
                guard let self else { return }
                await withTaskGroup(of: Void.self) { inner in
                    for asset in assets {
                        inner.addTask { [weak self] in
                            guard let self else { return }
                            _ = await self.image(for: asset, size: pixelSize, contentMode: .aspectFill)
                        }
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(maxWaitSeconds))
            }
            _ = await group.next()
            group.cancelAll()
        }

        hasWarmedInitialCovers = true
    }

    /// Pre-warms exact per-card sizes in priority order so wheel rotation keeps every visible and wrapped card crisp.
    func warmWheelThumbnails(for requests: [WheelWarmRequest]) {
        guard !requests.isEmpty else { return }

        let uncached = requests.filter {
            cachedThumbnail(forID: $0.id, size: $0.pixelSize, contentMode: .aspectFill) == nil
        }
        guard !uncached.isEmpty else { return }

        if let firstSize = uncached.first?.pixelSize {
            prewarmThumbnails(for: uncached.map(\.id), pixelSize: firstSize)
        }

        warmTask?.cancel()
        warmTask = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let uniqueIDs = Array(Set(uncached.map(\.id)))
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: uniqueIDs, options: nil)
            var byID: [String: PHAsset] = [:]
            fetch.enumerateObjects { asset, _, _ in byID[asset.localIdentifier] = asset }

            await withTaskGroup(of: Void.self) { group in
                var active = 0
                for request in uncached {
                    if Task.isCancelled { break }
                    guard let asset = byID[request.id] else { continue }
                    if active >= 6 {
                        await group.next()
                        active -= 1
                    }
                    active += 1
                    let px = request.pixelSize
                    group.addTask { [weak self] in
                        guard let self else { return }
                        _ = await self.image(for: asset, size: px, contentMode: .aspectFill)
                    }
                }
            }
        }
    }

    func stopPrewarmingThumbnails(for assetIDs: [String], pixelSize: CGSize) {
        guard !assetIDs.isEmpty else { return }
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: assetIDs, options: nil)
        var assets: [PHAsset] = []
        assets.reserveCapacity(fetch.count)
        fetch.enumerateObjects { asset, _, _ in assets.append(asset) }
        guard !assets.isEmpty else { return }
        imageManager.stopCachingImages(for: assets, targetSize: pixelSize, contentMode: .aspectFill, options: nil)
    }

    nonisolated private static func fetchItems(inAlbumID id: String, from start: Date? = nil, to end: Date? = nil) -> [PhotoItem] {
        if id.hasPrefix("pixo:") {
            return fetchCuratedItems(albumID: id, from: start, to: end)
        }
        guard let collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject else {
            return []
        }
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        if let start, let end {
            opts.predicate = NSPredicate(
                format: "(mediaType == %ld OR mediaType == %ld) AND creationDate >= %@ AND creationDate < %@",
                PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue,
                start as NSDate, end as NSDate
            )
        } else {
            opts.predicate = NSPredicate(
                format: "(mediaType == %ld OR mediaType == %ld)",
                PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue
            )
        }
        let result = PHAsset.fetchAssets(in: collection, options: opts)
        var out: [PhotoItem] = []
        out.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in out.append(PhotoItem(asset: asset)) }
        return out
    }

    nonisolated private static func fetchCuratedItems(albumID: String, from start: Date?, to end: Date?) -> [PhotoItem] {
        let cal = Calendar.current
        let now = Date.now
        let todayComps = cal.dateComponents([.year, .month, .day], from: now)
        let todayYear = todayComps.year ?? 2026
        let todayMonth = todayComps.month ?? 1
        let todayDay = todayComps.day ?? 1
        let thirtyDaysAgo = cal.date(byAdding: .day, value: -30, to: now) ?? .distantPast

        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]

        if albumID == recentHighlightsAlbumID {
            let effectiveStart = max(thirtyDaysAgo, start ?? .distantPast)
            if let end {
                opts.predicate = NSPredicate(
                    format: "(mediaType == %ld OR mediaType == %ld) AND creationDate >= %@ AND creationDate < %@",
                    PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue,
                    effectiveStart as NSDate, end as NSDate
                )
            } else {
                opts.predicate = NSPredicate(
                    format: "(mediaType == %ld OR mediaType == %ld) AND creationDate >= %@",
                    PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue,
                    effectiveStart as NSDate
                )
            }
        } else if let start, let end {
            opts.predicate = NSPredicate(
                format: "(mediaType == %ld OR mediaType == %ld) AND creationDate >= %@ AND creationDate < %@",
                PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue,
                start as NSDate, end as NSDate
            )
        } else {
            opts.predicate = NSPredicate(
                format: "(mediaType == %ld OR mediaType == %ld)",
                PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue
            )
        }

        let result = PHAsset.fetchAssets(with: opts)
        var out: [PhotoItem] = []
        var onThisDayFallback: [PhotoItem] = []

        result.enumerateObjects { asset, _, _ in
            switch albumID {
            case onThisDayAlbumID:
                guard let d = asset.creationDate else { return }
                let c = cal.dateComponents([.year, .month, .day], from: d)
                if c.month == todayMonth && c.day == todayDay {
                    let item = PhotoItem(asset: asset)
                    onThisDayFallback.append(item)
                    if (c.year ?? todayYear) < todayYear {
                        out.append(item)
                    }
                }
            case favoritesAlbumID:
                if asset.isFavorite { out.append(PhotoItem(asset: asset)) }
            case recentHighlightsAlbumID:
                out.append(PhotoItem(asset: asset))
            case portraitsAlbumID:
                if asset.mediaType == .image && asset.mediaSubtypes.contains(.photoDepthEffect) {
                    out.append(PhotoItem(asset: asset))
                }
            case livePhotosAlbumID:
                if asset.mediaType == .image && asset.mediaSubtypes.contains(.photoLive) {
                    out.append(PhotoItem(asset: asset))
                }
            case videosAlbumID:
                if asset.mediaType == .video {
                    out.append(PhotoItem(asset: asset))
                }
            case panoramasAlbumID:
                if asset.mediaType == .image && asset.mediaSubtypes.contains(.photoPanorama) {
                    out.append(PhotoItem(asset: asset))
                }
            case burstsAlbumID:
                if asset.mediaType == .image && asset.burstIdentifier != nil {
                    out.append(PhotoItem(asset: asset))
                }
            case screenshotsAlbumID:
                if asset.mediaType == .image && asset.mediaSubtypes.contains(.photoScreenshot) {
                    out.append(PhotoItem(asset: asset))
                }
            default:
                break
            }
        }

        if albumID == onThisDayAlbumID && out.isEmpty {
            return onThisDayFallback
        }
        return out
    }

    func items(in key: MonthKey) async -> [PhotoItem] {
        let start = key.startDate
        let end = key.endDate
        return await Task.detached(priority: .userInitiated) {
            PhotoLibraryService.fetchItems(from: start, to: end)
        }.value
    }

    func itemsOnThisDay() async -> [OnThisDayGroup] {
        let oldestYear = years.last?.year
        return await Task.detached(priority: .userInitiated) {
            let cal = Calendar.current
            let c = cal.dateComponents([.year, .month, .day], from: .now)
            guard let thisYear = c.year, let oldest = oldestYear, oldest < thisYear else { return [] }
            var out: [OnThisDayGroup] = []
            for y in stride(from: thisYear - 1, through: oldest, by: -1) {
                guard let start = cal.date(from: DateComponents(year: y, month: c.month, day: c.day)),
                      let end = cal.date(byAdding: .day, value: 1, to: start) else { continue }
                let items = PhotoLibraryService.fetchItems(from: start, to: end)
                if !items.isEmpty { out.append(OnThisDayGroup(year: y, items: items)) }
            }
            return out
        }.value
    }

    func coverCandidates(for year: Int, limit: Int = 24) async -> [PhotoItem] {
        await Task.detached(priority: .userInitiated) {
            let cal = Calendar.current
            guard let start = cal.date(from: DateComponents(year: year, month: 1, day: 1)),
                  let end = cal.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else { return [] }
            let opts = PHFetchOptions()
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            opts.predicate = NSPredicate(
                format: "mediaType == %ld AND creationDate >= %@ AND creationDate < %@",
                PHAssetMediaType.image.rawValue,
                start as NSDate, end as NSDate
            )
            let result = PHAsset.fetchAssets(with: opts)
            var favorites: [PhotoItem] = []
            var allImages: [PHAsset] = []
            allImages.reserveCapacity(result.count)
            result.enumerateObjects { asset, _, _ in
                if asset.isFavorite {
                    favorites.append(PhotoItem(asset: asset))
                } else {
                    allImages.append(asset)
                }
            }

            var picks = Array(favorites.prefix(limit))
            if picks.count < limit, !allImages.isEmpty {
                let remaining = limit - picks.count
                let step = max(1, allImages.count / remaining)
                for idx in stride(from: 0, to: allImages.count, by: step) where picks.count < limit {
                    picks.append(PhotoItem(asset: allImages[idx]))
                }
            }
            return picks
        }.value
    }

    nonisolated private static func fetchItems(from start: Date, to end: Date) -> [PhotoItem] {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        opts.predicate = NSPredicate(
            format: "(mediaType == %ld OR mediaType == %ld) AND creationDate >= %@ AND creationDate < %@",
            PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue,
            start as NSDate, end as NSDate)
        let result = PHAsset.fetchAssets(with: opts)
        var out: [PhotoItem] = []
        out.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in out.append(PhotoItem(asset: asset)) }
        return out
    }

    static func asset(withID id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    // MARK: Images & Video

    private func cacheKey(id: String, size: CGSize, contentMode: PHImageContentMode) -> NSString {
        let bw = max(64, Int((size.width / 32.0).rounded()) * 32)
        let bh = max(64, Int((size.height / 32.0).rounded()) * 32)
        return "\(id)#\(contentMode.rawValue)#\(bw)x\(bh)" as NSString
    }

    func cachedThumbnail(forID id: String?, size: CGSize, contentMode: PHImageContentMode = .aspectFill) -> UIImage? {
        guard let id else { return nil }
        return thumbnailCache.object(forKey: cacheKey(id: id, size: size, contentMode: contentMode))
    }

    private func storeThumbnail(_ image: UIImage, forID id: String, size: CGSize, contentMode: PHImageContentMode) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        thumbnailCache.setObject(image, forKey: cacheKey(id: id, size: size, contentMode: contentMode), cost: max(1, cost))
    }

    /// Streams fast thumbnail immediately (when cached or degraded) and upgrades seamlessly to high quality.
    func streamImage(
        for asset: PHAsset,
        size: CGSize,
        contentMode: PHImageContentMode = .aspectFill,
        onImage: @escaping @MainActor (UIImage) -> Void
    ) async {
        if let cached = cachedThumbnail(forID: asset.localIdentifier, size: size, contentMode: contentMode) {
            onImage(cached)
            return
        }

        let gate = RequestGate<UIImage>()
        let manager = imageManager
        let assetID = asset.localIdentifier
        let finalImage: UIImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                gate.attach(cont)
                let o = PHImageRequestOptions()
                o.deliveryMode = .opportunistic
                o.resizeMode = .fast
                o.isNetworkAccessAllowed = true
                let id = manager.requestImage(for: asset, targetSize: size, contentMode: contentMode, options: o) { [weak self] image, info in
                    let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) == true
                    if let image {
                        Task { @MainActor [weak self] in
                            self?.storeThumbnail(image, forID: assetID, size: size, contentMode: contentMode)
                            onImage(image)
                        }
                    }
                    if !isDegraded {
                        gate.resume(with: image)
                    }
                }
                if let cancelID = gate.setRequestID(id) {
                    manager.cancelImageRequest(cancelID)
                }
            }
        } onCancel: {
            if let id = gate.cancel() {
                manager.cancelImageRequest(id)
            }
        }

        if let finalImage {
            storeThumbnail(finalImage, forID: assetID, size: size, contentMode: contentMode)
            onImage(finalImage)
        }
    }

    /// `size` is in pixels. Cancellation-safe and single-resume guarded.
    func image(for asset: PHAsset, size: CGSize, contentMode: PHImageContentMode = .aspectFill) async -> UIImage? {
        if let cached = cachedThumbnail(forID: asset.localIdentifier, size: size, contentMode: contentMode) {
            return cached
        }
        let gate = RequestGate<UIImage>()
        let manager = imageManager
        let loaded = await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                gate.attach(cont)
                let o = PHImageRequestOptions()
                o.deliveryMode = .highQualityFormat
                o.resizeMode = .fast
                o.isNetworkAccessAllowed = true
                let id = manager.requestImage(for: asset, targetSize: size, contentMode: contentMode, options: o) { image, info in
                    if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                    gate.resume(with: image)
                }
                if let cancelID = gate.setRequestID(id) {
                    manager.cancelImageRequest(cancelID)
                }
            }
        } onCancel: {
            if let id = gate.cancel() {
                manager.cancelImageRequest(id)
            }
        }
        if let loaded {
            storeThumbnail(loaded, forID: asset.localIdentifier, size: size, contentMode: contentMode)
        }
        return loaded
    }

    /// Fast local thumbnail fetch for similarity scoring so initial album loading never stalls on network downloads.
    func analysisImage(for item: PhotoItem) async -> CGImage? {
        let gate = RequestGate<UIImage>()
        let manager = imageManager
        let target = CGSize(width: 224, height: 224)
        let img = await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                gate.attach(cont)
                let o = PHImageRequestOptions()
                o.deliveryMode = .fastFormat
                o.resizeMode = .fast
                o.isNetworkAccessAllowed = false
                let id = manager.requestImage(for: item.asset, targetSize: target, contentMode: .aspectFit, options: o) { image, _ in
                    gate.resume(with: image)
                }
                if let cancelID = gate.setRequestID(id) {
                    manager.cancelImageRequest(cancelID)
                }
            }
        } onCancel: {
            if let id = gate.cancel() {
                manager.cancelImageRequest(id)
            }
        }
        return img?.cgImage
    }

    func playerItem(for asset: PHAsset) async -> AVPlayerItem? {
        let gate = RequestGate<AVPlayerItem>()
        let manager = imageManager
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                gate.attach(cont)
                let o = PHVideoRequestOptions()
                o.deliveryMode = .automatic
                o.isNetworkAccessAllowed = true
                let id = manager.requestPlayerItem(forVideo: asset, options: o) { item, _ in
                    gate.resume(with: item)
                }
                if let cancelID = gate.setRequestID(id) {
                    manager.cancelImageRequest(cancelID)
                }
            }
        } onCancel: {
            if let id = gate.cancel() {
                manager.cancelImageRequest(id)
            }
        }
    }

    // MARK: Sizes

    nonisolated static func fileSize(of asset: PHAsset) -> Int64 {
        PHAssetResource.assetResources(for: asset).reduce(Int64(0)) { total, res in
            // "fileSize" is not public API but is the standard way to read asset byte sizes without reading full data.
            let size = (res.value(forKey: "fileSize") as? CLong).map(Int64.init) ?? 0
            return total + size
        }
    }

    func cachedOrComputeSize(of item: PhotoItem) async -> Int64 {
        if let cached = sizeCache[item.id] { return cached }
        let computed = await Task.detached(priority: .utility) {
            PhotoLibraryService.fileSize(of: item.asset)
        }.value
        sizeCache[item.id] = computed
        return computed
    }

    func totalSize(of items: [PhotoItem]) async -> Int64 {
        let missing = items.filter { sizeCache[$0.id] == nil }
        if !missing.isEmpty {
            let computed: [(String, Int64)] = await Task.detached(priority: .utility) {
                missing.map { ($0.id, PhotoLibraryService.fileSize(of: $0.asset)) }
            }.value
            for (id, size) in computed { sizeCache[id] = size }
        }
        return items.reduce(Int64(0)) { $0 + (sizeCache[$1.id] ?? 0) }
    }

    // MARK: Deletion

    /// iOS shows its own confirmation. Deleted items land in Recently Deleted (30 days).
    func delete(_ items: [PhotoItem]) async throws {
        let assets = items.map(\.asset) as NSArray
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }
}
