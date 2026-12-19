import CoreGraphics
import Foundation
import Observation
import os
import Photos
@preconcurrency import Vision

private let duplicateLogger = Logger(subsystem: "com.pixo.app", category: "Duplicates")

enum DuplicateKind: String, Sendable, Hashable, CaseIterable {
    case exact
    case similar

    var badgeTitle: String {
        switch self {
        case .exact: String(localized: "EXACT MATCH")
        case .similar: String(localized: "SIMILAR")
        }
    }
}

enum DuplicateFilterMode: String, CaseIterable, Identifiable {
    case all
    case exact
    case similar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .exact: String(localized: "Exact")
        case .similar: String(localized: "Similar")
        }
    }
}

enum DuplicateSortOrder: String, CaseIterable, Identifiable {
    case largestSpace
    case newest
    case mostCopies

    var id: String { rawValue }

    var title: String {
        switch self {
        case .largestSpace: String(localized: "Most Space")
        case .newest: String(localized: "Newest First")
        case .mostCopies: String(localized: "Most Copies")
        }
    }

    var systemImage: String {
        switch self {
        case .largestSpace: "internaldrive"
        case .newest: "calendar"
        case .mostCopies: "square.stack.3d.up"
        }
    }
}

struct DuplicateCandidate: Identifiable, Hashable, Sendable {
    let item: PhotoItem
    let fileSize: Int64
    let pixelWidth: Int
    let pixelHeight: Int
    let qualityScore: Double

    var id: String { item.id }
    var megapixelCount: Double { Double(pixelWidth * pixelHeight) / 1_000_000.0 }

    var resolutionLabel: String {
        guard pixelWidth > 0 && pixelHeight > 0 else { return "" }
        return "\(pixelWidth)×\(pixelHeight)"
    }
}

struct DuplicateGroup: Identifiable, Hashable, Sendable {
    let id: String
    let kind: DuplicateKind
    let candidates: [DuplicateCandidate]
    let bestID: String
    let reclaimableBytes: Int64

    var bestCandidate: DuplicateCandidate {
        candidates.first(where: { $0.id == bestID }) ?? candidates[0]
    }

    var duplicateCount: Int {
        max(0, candidates.count - 1)
    }

    var latestDate: Date {
        candidates.map(\.item.date).max() ?? .distantPast
    }
}

struct DuplicateScanProgress: Equatable, Sendable {
    enum Stage: Equatable, Sendable {
        case fetching
        case fingerprinting
        case grouping
        case scoring
    }

    let stage: Stage
    let processed: Int
    let total: Int
    let groupsFound: Int

    var fraction: Double {
        guard total > 0 else {
            return stage == .fetching ? 0.05 : 0.10
        }
        let ratio = min(1.0, max(0.0, Double(processed) / Double(total)))
        switch stage {
        case .fetching:
            return 0.05
        case .fingerprinting:
            return 0.08 + ratio * 0.50
        case .grouping:
            return 0.58 + ratio * 0.28
        case .scoring:
            return 0.86 + ratio * 0.14
        }
    }
}

enum DuplicateHashMath {
    /// Computes a 64-bit perceptual difference hash (9x8 grayscale horizontal gradient comparison).
    static func computeDHash64(from image: CGImage) -> UInt64? {
        let width = 9
        let height = 8
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        var hash: UInt64 = 0
        var bitIndex = 0
        for y in 0..<height {
            let rowOffset = y * width
            for x in 0..<(width - 1) {
                if pixels[rowOffset + x] > pixels[rowOffset + x + 1] {
                    hash |= (UInt64(1) << bitIndex)
                }
                bitIndex += 1
            }
        }
        return hash
    }

    static func hammingDistance(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }

    /// Quantized aspect ratio bucket so wildly different shapes don't trigger O(N^2) work.
    static func aspectBucket(width: Int, height: Int) -> Int {
        let safeW = max(1, width)
        let safeH = max(1, height)
        return Int(((Double(safeW) / Double(safeH)) * 16.0).rounded())
    }

    /// Splits a 64-bit dHash into 4 x 16-bit LSH keys. By pigeonhole principle, any two hashes
    /// with Hamming distance <= 3 are guaranteed to collide on at least one band.
    static func lshBands(for hash: UInt64) -> [UInt32] {
        (0..<4).map { band in
            let chunk = UInt32((hash >> (band * 16)) & 0xFFFF)
            return (UInt32(band) << 16) | chunk
        }
    }

    static func classifyPair(
        pixelWidthA: Int,
        pixelHeightA: Int,
        pixelWidthB: Int,
        pixelHeightB: Int,
        dHashDistance: Int?,
        featurePrintDistance: Float?,
        sameBurst: Bool
    ) -> DuplicateKind? {
        let aspectA = aspectBucket(width: pixelWidthA, height: pixelHeightA)
        let aspectB = aspectBucket(width: pixelWidthB, height: pixelHeightB)
        guard abs(aspectA - aspectB) <= 1 || sameBurst else { return nil }

        let sameDimensions = pixelWidthA > 0
            && pixelWidthA == pixelWidthB
            && pixelHeightA == pixelHeightB

        if sameDimensions, let d = dHashDistance, d <= 4 {
            if featurePrintDistance == nil || (featurePrintDistance ?? 1) <= 0.17 {
                return .exact
            }
        }

        if let fp = featurePrintDistance, fp <= 0.125, let d = dHashDistance, d <= 6 {
            return .exact
        }

        if sameBurst {
            return .similar
        }

        if let fp = featurePrintDistance, fp <= 0.32 {
            return .similar
        }

        if let d = dHashDistance, d <= 6, (featurePrintDistance ?? 0.36) <= 0.40 {
            return .similar
        }

        return nil
    }

    static func bestCandidateIndex(in candidates: [DuplicateCandidate]) -> Int {
        guard !candidates.isEmpty else { return 0 }
        var bestIdx = 0
        for idx in 1..<candidates.count {
            if isBetter(candidates[idx], than: candidates[bestIdx]) {
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private static func isBetter(_ lhs: DuplicateCandidate, than rhs: DuplicateCandidate) -> Bool {
        if lhs.item.isFavorite != rhs.item.isFavorite {
            return lhs.item.isFavorite
        }
        let lhsPixels = Int64(lhs.pixelWidth) * Int64(lhs.pixelHeight)
        let rhsPixels = Int64(rhs.pixelWidth) * Int64(rhs.pixelHeight)
        if lhsPixels != rhsPixels && abs(lhsPixels - rhsPixels) > max(lhsPixels, rhsPixels) / 10 {
            return lhsPixels > rhsPixels
        }
        if abs(lhs.qualityScore - rhs.qualityScore) > 3.5 {
            return lhs.qualityScore > rhs.qualityScore
        }
        if lhs.fileSize != rhs.fileSize {
            return lhs.fileSize > rhs.fileSize
        }
        return lhs.item.date > rhs.item.date
    }
}

actor DuplicateService {
    private struct HashedAsset: Sendable {
        let index: Int
        let item: PhotoItem
        let dHash: UInt64?
        let pixelWidth: Int
        let pixelHeight: Int
    }

    typealias ProgressHandler = @Sendable (DuplicateScanProgress) -> Void

    private nonisolated static let workerQueue: DispatchQueue = DispatchQueue(
        label: "com.pixo.duplicates.worker",
        qos: .userInitiated,
        attributes: .concurrent
    )

    func scanLibrary(
        onProgress: ProgressHandler? = nil
    ) async -> [DuplicateGroup] {
        let startTime = Date()
        onProgress?(DuplicateScanProgress(stage: .fetching, processed: 0, total: 0, groupsFound: 0))

        let items = await Self.runOnWorker {
            Self.fetchAllImages()
        }

        let total = items.count
        duplicateLogger.info("Duplicate scan started: \(total) image assets")
        guard total >= 2 else { return [] }

        // PASS 1: Ultra-fast off-main-thread 64-bit dHash extraction (96x96 local thumbnails, synchronous PhotoKit reads)
        onProgress?(DuplicateScanProgress(stage: .fingerprinting, processed: 0, total: total, groupsFound: 0))

        var hashed = [HashedAsset?](repeating: nil, count: total)
        let chunkSize = 48
        let thumbTarget = CGSize(width: 96, height: 96)

        for start in stride(from: 0, to: total, by: chunkSize) {
            if Task.isCancelled { return [] }
            let end = min(total, start + chunkSize)
            let sliceItems = Array(items[start..<end])

            let batchResults: [HashedAsset] = await Self.runOnWorker {
                let lock = NSLock()
                var out = [HashedAsset?](repeating: nil, count: sliceItems.count)
                DispatchQueue.concurrentPerform(iterations: sliceItems.count) { localIdx in
                    let item = sliceItems[localIdx]
                    let img = Self.synchronousThumbnail(for: item.asset, targetSize: thumbTarget)
                    let dHash = img.flatMap { DuplicateHashMath.computeDHash64(from: $0) }
                    let rec = HashedAsset(
                        index: start + localIdx,
                        item: item,
                        dHash: dHash,
                        pixelWidth: item.asset.pixelWidth,
                        pixelHeight: item.asset.pixelHeight
                    )
                    lock.lock()
                    out[localIdx] = rec
                    lock.unlock()
                }
                return out.compactMap { $0 }
            }

            for rec in batchResults {
                hashed[rec.index] = rec
            }

            onProgress?(DuplicateScanProgress(stage: .fingerprinting, processed: end, total: total, groupsFound: 0))
        }

        if Task.isCancelled { return [] }
        let valid = hashed.compactMap { $0 }
        duplicateLogger.info("Pass 1 finished in \(Date().timeIntervalSince(startTime), format: .fixed(precision: 2))s: hashed \(valid.count) assets")
        guard valid.count >= 2 else { return [] }

        // PASS 2: Near-linear candidate pair discovery (LSH bands + exact dimensions + bursts + 20s retakes)
        onProgress?(DuplicateScanProgress(stage: .grouping, processed: 0, total: valid.count, groupsFound: 0))

        var bandBuckets: [UInt32: [Int]] = [:]
        var dimensionBuckets: [Int64: [Int]] = [:]
        var burstBuckets: [String: [Int]] = [:]

        for idx in valid.indices {
            let rec = valid[idx]
            if let h = rec.dHash {
                for band in DuplicateHashMath.lshBands(for: h) {
                    bandBuckets[band, default: []].append(idx)
                }
            }
            if rec.pixelWidth > 0 && rec.pixelHeight > 0 {
                let dimKey = (Int64(rec.pixelWidth) << 32) | Int64(rec.pixelHeight)
                dimensionBuckets[dimKey, default: []].append(idx)
            }
            if let burstID = rec.item.asset.burstIdentifier {
                burstBuckets[burstID, default: []].append(idx)
            }
        }

        var candidatePairs: [(Int, Int)] = []
        var pairSeen = Set<UInt64>()
        var candidateIndexSet = Set<Int>()

        func addCandidatePair(_ a: Int, _ b: Int) {
            guard a != b else { return }
            let lo = min(a, b)
            let hi = max(a, b)
            let key = (UInt64(lo) << 32) | UInt64(hi)
            guard pairSeen.insert(key).inserted else { return }

            let recA = valid[lo]
            let recB = valid[hi]

            let burstA = recA.item.asset.burstIdentifier
            let sameBurst = burstA != nil && burstA == recB.item.asset.burstIdentifier

            if !sameBurst {
                let aspectA = DuplicateHashMath.aspectBucket(width: recA.pixelWidth, height: recA.pixelHeight)
                let aspectB = DuplicateHashMath.aspectBucket(width: recB.pixelWidth, height: recB.pixelHeight)
                guard abs(aspectA - aspectB) <= 1 else { return }

                if let ha = recA.dHash, let hb = recB.dHash {
                    let dist = DuplicateHashMath.hammingDistance(ha, hb)
                    guard dist <= 14 else { return }
                } else {
                    return
                }
            }

            candidatePairs.append((lo, hi))
            candidateIndexSet.insert(lo)
            candidateIndexSet.insert(hi)
        }

        // 2a. Burst siblings
        for bucket in burstBuckets.values where bucket.count >= 2 {
            for i in 0..<(bucket.count - 1) {
                addCandidatePair(bucket[i], bucket[i + 1])
            }
        }

        // 2b. LSH bands (skip degenerate buckets with >80 uniform-color hits)
        for bucket in bandBuckets.values where bucket.count >= 2 && bucket.count <= 80 {
            for i in 0..<bucket.count {
                for j in (i + 1)..<bucket.count {
                    addCandidatePair(bucket[i], bucket[j])
                }
            }
        }

        // 2c. Exact pixel dimension matches (comparing adjacent hashes sorted by dHash or capped buckets)
        for bucket in dimensionBuckets.values where bucket.count >= 2 {
            let sortedByHash = bucket.sorted { ($0 < valid.count ? valid[$0].dHash ?? 0 : 0) < ($1 < valid.count ? valid[$1].dHash ?? 0 : 0) }
            let window = 18
            for i in 0..<sortedByHash.count {
                let limit = min(sortedByHash.count, i + window)
                for j in (i + 1)..<limit {
                    addCandidatePair(sortedByHash[i], sortedByHash[j])
                }
            }
        }

        // 2d. Time-window neighbors (20s burst / consecutive shots)
        for i in 0..<valid.count {
            let dateA = valid[i].item.date
            var j = i + 1
            while j < valid.count {
                if abs(dateA.timeIntervalSince(valid[j].item.date)) > 20 { break }
                addCandidatePair(i, j)
                j += 1
            }
        }

        let candidatesCount = candidateIndexSet.count
        duplicateLogger.info("Pass 2 candidates: \(candidatePairs.count) pairs across \(candidatesCount) photos")
        guard !candidatePairs.isEmpty else { return [] }

        // PASS 3: Compute Vision FeaturePrints ONLY on candidate photos (in bounded batches off-main-thread)
        let candidateIndices = Array(candidateIndexSet).sorted()
        var featurePrints: [Int: VNFeaturePrintObservation] = [:]
        featurePrints.reserveCapacity(candidateIndices.count)

        let fpChunkSize = 24
        let fpTarget = CGSize(width: 224, height: 224)

        for start in stride(from: 0, to: candidateIndices.count, by: fpChunkSize) {
            if Task.isCancelled { return [] }
            let end = min(candidateIndices.count, start + fpChunkSize)
            let batch = Array(candidateIndices[start..<end])

            let batchPrints: [(Int, VNFeaturePrintObservation)] = await Self.runOnWorker {
                let lock = NSLock()
                var out: [(Int, VNFeaturePrintObservation)] = []
                out.reserveCapacity(batch.count)
                DispatchQueue.concurrentPerform(iterations: batch.count) { localIdx in
                    let validIdx = batch[localIdx]
                    let asset = valid[validIdx].item.asset
                    guard let img = Self.synchronousThumbnail(for: asset, targetSize: fpTarget),
                          let fp = Self.featurePrint(img) else { return }
                    lock.lock()
                    out.append((validIdx, fp))
                    lock.unlock()
                }
                return out
            }

            for (idx, fp) in batchPrints {
                featurePrints[idx] = fp
            }

            onProgress?(DuplicateScanProgress(
                stage: .grouping,
                processed: end,
                total: candidateIndices.count,
                groupsFound: 0
            ))
        }

        if Task.isCancelled { return [] }

        var parent = Array(0..<valid.count)
        var pairKinds: [UInt64: DuplicateKind] = [:]

        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x {
                parent[x] = parent[parent[x]]
                x = parent[x]
            }
            return x
        }

        func unite(_ a: Int, _ b: Int) {
            let ra = find(a)
            let rb = find(b)
            if ra != rb { parent[rb] = ra }
        }

        for (lo, hi) in candidatePairs {
            let recA = valid[lo]
            let recB = valid[hi]

            let burstA = recA.item.asset.burstIdentifier
            let sameBurst = burstA != nil && burstA == recB.item.asset.burstIdentifier

            let dHashDist: Int? = if let ha = recA.dHash, let hb = recB.dHash {
                DuplicateHashMath.hammingDistance(ha, hb)
            } else {
                nil
            }

            var fpDist: Float? = nil
            if let fpA = featurePrints[lo], let fpB = featurePrints[hi] {
                var distance: Float = 0
                if (try? fpA.computeDistance(&distance, to: fpB)) != nil {
                    fpDist = distance
                }
            }

            if let kind = DuplicateHashMath.classifyPair(
                pixelWidthA: recA.pixelWidth,
                pixelHeightA: recA.pixelHeight,
                pixelWidthB: recB.pixelWidth,
                pixelHeightB: recB.pixelHeight,
                dHashDistance: dHashDist,
                featurePrintDistance: fpDist,
                sameBurst: sameBurst
            ) {
                let key = (UInt64(lo) << 32) | UInt64(hi)
                pairKinds[key] = kind
                unite(lo, hi)
            }
        }

        if Task.isCancelled { return [] }

        var rawGroups: [Int: [Int]] = [:]
        for idx in candidateIndices {
            rawGroups[find(idx), default: []].append(idx)
        }

        let clusters = rawGroups.values.filter { $0.count >= 2 }
        duplicateLogger.info("Pass 3 formed \(clusters.count) duplicate clusters")
        guard !clusters.isEmpty else { return [] }

        // PASS 4: Score cluster members off-main-thread and calculate real byte sizes
        onProgress?(DuplicateScanProgress(stage: .scoring, processed: 0, total: clusters.count, groupsFound: clusters.count))

        var outGroups: [DuplicateGroup] = []
        outGroups.reserveCapacity(clusters.count)

        let immutablePairKinds = pairKinds
        let scoreChunkSize = 12
        for start in stride(from: 0, to: clusters.count, by: scoreChunkSize) {
            if Task.isCancelled { return [] }
            let end = min(clusters.count, start + scoreChunkSize)
            let batchClusters = Array(clusters[start..<end])

            let batchGroups: [DuplicateGroup] = await Self.runOnWorker {
                var built: [DuplicateGroup] = []
                built.reserveCapacity(batchClusters.count)

                for memberIndices in batchClusters {
                    var candidates: [DuplicateCandidate] = []
                    candidates.reserveCapacity(memberIndices.count)

                    for idx in memberIndices {
                        let rec = valid[idx]
                        let img = Self.synchronousThumbnail(for: rec.item.asset, targetSize: fpTarget)
                        let score = Self.qualityScore(for: rec.item, image: img)
                        let bytes = PhotoLibraryService.fileSize(of: rec.item.asset)
                        candidates.append(
                            DuplicateCandidate(
                                item: rec.item,
                                fileSize: bytes,
                                pixelWidth: rec.pixelWidth,
                                pixelHeight: rec.pixelHeight,
                                qualityScore: score
                            )
                        )
                    }

                    let bestIndex = DuplicateHashMath.bestCandidateIndex(in: candidates)
                    let best = candidates[bestIndex]

                    var ordered = [best]
                    let rest = candidates.enumerated()
                        .filter { $0.offset != bestIndex }
                        .map(\.element)
                        .sorted { $0.item.date > $1.item.date }
                    ordered.append(contentsOf: rest)

                    var allExact = true
                    outer: for i in 0..<memberIndices.count {
                        for j in (i + 1)..<memberIndices.count {
                            let lo = min(memberIndices[i], memberIndices[j])
                            let hi = max(memberIndices[i], memberIndices[j])
                            let key = (UInt64(lo) << 32) | UInt64(hi)
                            if let kind = immutablePairKinds[key], kind != .exact {
                                allExact = false
                                break outer
                            }
                            if immutablePairKinds[key] == nil,
                               valid[lo].pixelWidth != valid[hi].pixelWidth || valid[lo].pixelHeight != valid[hi].pixelHeight {
                                allExact = false
                                break outer
                            }
                        }
                    }

                    let totalBytes = ordered.reduce(Int64(0)) { $0 + $1.fileSize }
                    let reclaimable = max(0, totalBytes - best.fileSize)
                    let groupID = ordered.map(\.id).sorted().joined(separator: "|")

                    built.append(
                        DuplicateGroup(
                            id: groupID,
                            kind: allExact ? .exact : .similar,
                            candidates: ordered,
                            bestID: best.id,
                            reclaimableBytes: reclaimable
                        )
                    )
                }
                return built
            }

            outGroups.append(contentsOf: batchGroups)
            onProgress?(DuplicateScanProgress(
                stage: .scoring,
                processed: end,
                total: clusters.count,
                groupsFound: clusters.count
            ))
        }

        let elapsed = Date().timeIntervalSince(startTime)
        duplicateLogger.info("Duplicate scan finished in \(elapsed, format: .fixed(precision: 2))s: \(outGroups.count) groups")

        return outGroups.sorted {
            if $0.reclaimableBytes != $1.reclaimableBytes {
                return $0.reclaimableBytes > $1.reclaimableBytes
            }
            return $0.latestDate > $1.latestDate
        }
    }

    private static func runOnWorker<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            workerQueue.async {
                continuation.resume(returning: work())
            }
        }
    }

    nonisolated private static func fetchAllImages() -> [PhotoItem] {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.predicate = NSPredicate(format: "mediaType == %ld", PHAssetMediaType.image.rawValue)
        let result = PHAsset.fetchAssets(with: opts)
        var out: [PhotoItem] = []
        out.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            out.append(PhotoItem(asset: asset))
        }
        return out
    }

    nonisolated private static func synchronousThumbnail(for asset: PHAsset, targetSize: CGSize) -> CGImage? {
        let opts = PHImageRequestOptions()
        opts.isSynchronous = true
        opts.deliveryMode = .fastFormat
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = false

        var resultCG: CGImage?
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFit,
            options: opts
        ) { image, _ in
            resultCG = image?.cgImage
        }
        return resultCG
    }

    nonisolated private static func featurePrint(_ image: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        return request.results?.first
    }

    nonisolated private static func qualityScore(for item: PhotoItem, image: CGImage?) -> Double {
        var score = item.isFavorite ? 1000.0 : 0.0
        guard let image else { return score }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])

        let face = VNDetectFaceCaptureQualityRequest()
        let aesthetics = VNCalculateImageAestheticsScoresRequest()
        try? handler.perform([face, aesthetics])

        let qualities = (face.results ?? []).compactMap { $0.faceCaptureQuality }
        if !qualities.isEmpty {
            score += Double(qualities.reduce(0, +)) / Double(qualities.count) * 100
        }

        if let obs = aesthetics.results?.first {
            score += Double(obs.overallScore + 1) * 10
        }

        score += min(sharpness(image) / 500, 1) * 10
        return score
    }

    nonisolated private static func sharpness(_ image: CGImage) -> Double {
        let w = 96, h = 96
        var px = [UInt8](repeating: 0, count: w * h)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(
                data: buf.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return 0 }
        var sum = 0.0, sumSq = 0.0, n = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let c = Int(px[y * w + x])
                let lap = Int(px[(y - 1) * w + x]) + Int(px[(y + 1) * w + x])
                    + Int(px[y * w + x - 1]) + Int(px[y * w + x + 1]) - 4 * c
                let v = Double(lap)
                sum += v
                sumSq += v * v
                n += 1
            }
        }
        let mean = sum / n
        return sumSq / n - mean * mean
    }
}

@MainActor
@Observable
final class DuplicateStore {
    enum ScanPhase: Equatable {
        case idle
        case scanning(DuplicateScanProgress)
        case ready
    }

    struct DeletedSummary: Equatable {
        let count: Int
        let freedBytes: Int64
    }

    private(set) var groups: [DuplicateGroup] = []
    private(set) var scanPhase: ScanPhase = .idle
    private(set) var hasCompletedInitialScan = false
    private(set) var lastDeletedSummary: DeletedSummary?
    var selectedDeleteIDs: Set<String> = []
    var errorMessage: String?

    @ObservationIgnored private let detector = DuplicateService()
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration: UInt64 = 0

    var totalExtraCopies: Int {
        groups.reduce(0) { $0 + $1.duplicateCount }
    }

    var totalReclaimableBytes: Int64 {
        groups.reduce(0) { $0 + $1.reclaimableBytes }
    }

    var selectedCount: Int {
        selectedDeleteIDs.count
    }

    var selectedItems: [DuplicateCandidate] {
        var result: [DuplicateCandidate] = []
        for group in groups {
            for candidate in group.candidates where selectedDeleteIDs.contains(candidate.id) {
                result.append(candidate)
            }
        }
        return result
    }

    var selectedBytes: Int64 {
        selectedItems.reduce(0) { $0 + $1.fileSize }
    }

    func startScanIfNeeded(using library: PhotoLibraryService) {
        guard !hasCompletedInitialScan else {
            if scanPhase == .idle {
                scanPhase = .ready
            }
            return
        }
        if case .scanning = scanPhase { return }
        rescan(using: library)
    }

    func rescan(using library: PhotoLibraryService) {
        guard library.access == .authorized || library.access == .limited else {
            duplicateLogger.info("Rescan skipped: access=\(String(describing: library.access))")
            scanPhase = .ready
            return
        }
        scanTask?.cancel()
        scanGeneration &+= 1
        let generation = scanGeneration
        lastDeletedSummary = nil
        scanPhase = .scanning(DuplicateScanProgress(stage: .fetching, processed: 0, total: 0, groupsFound: 0))
        duplicateLogger.info("DuplicateStore starting scan generation \(generation)")

        scanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let found = await self.detector.scanLibrary { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.scanGeneration == generation,
                          case .scanning = self.scanPhase else { return }
                    self.scanPhase = .scanning(progress)
                }
            }
            guard !Task.isCancelled, self.scanGeneration == generation else { return }
            self.groups = found
            var initialSelected = Set<String>()
            for group in found where group.kind == .exact {
                for c in group.candidates where c.id != group.bestID {
                    initialSelected.insert(c.id)
                }
            }
            self.selectedDeleteIDs = initialSelected
            self.hasCompletedInitialScan = true
            self.scanPhase = .ready
            duplicateLogger.info("DuplicateStore scan generation \(generation) ready: \(found.count) groups")
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        scanGeneration &+= 1
        scanPhase = .ready
    }

    func isSelected(_ id: String) -> Bool {
        selectedDeleteIDs.contains(id)
    }

    func toggleSelection(_ id: String) {
        if selectedDeleteIDs.contains(id) {
            selectedDeleteIDs.remove(id)
        } else {
            selectedDeleteIDs.insert(id)
        }
    }

    func keepOnlyBest(in group: DuplicateGroup) {
        for c in group.candidates {
            if c.id == group.bestID {
                selectedDeleteIDs.remove(c.id)
            } else {
                selectedDeleteIDs.insert(c.id)
            }
        }
    }

    func clearSelection(in group: DuplicateGroup) {
        for c in group.candidates {
            selectedDeleteIDs.remove(c.id)
        }
    }

    func selectAllDuplicates(in visibleGroups: [DuplicateGroup]) {
        for group in visibleGroups {
            keepOnlyBest(in: group)
        }
    }

    func clearAllSelection() {
        selectedDeleteIDs.removeAll()
    }

    func selectedCount(in group: DuplicateGroup) -> Int {
        group.candidates.filter { selectedDeleteIDs.contains($0.id) }.count
    }

    func deleteSelected(using library: PhotoLibraryService) async -> Bool {
        let candidates = selectedItems
        guard !candidates.isEmpty else { return false }

        let items = candidates.map(\.item)
        let bytes = candidates.reduce(Int64(0)) { $0 + $1.fileSize }
        let removedIDs = Set(candidates.map(\.id))

        do {
            try await library.delete(items)
            pruneRemovedAssets(removedIDs)
            lastDeletedSummary = DeletedSummary(count: candidates.count, freedBytes: bytes)
            return true
        } catch {
            let ns = error as NSError
            if ns.domain == PHPhotosErrorDomain, ns.code == PHPhotosError.userCancelled.rawValue {
                return false
            }
            errorMessage = error.localizedDescription
            return false
        }
    }

    func reconcileMissingAssets() {
        guard !groups.isEmpty else { return }
        let allIDs = groups.flatMap { $0.candidates.map(\.id) }
        guard !allIDs.isEmpty else { return }

        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: allIDs, options: nil)
        var existing = Set<String>()
        fetch.enumerateObjects { asset, _, _ in
            existing.insert(asset.localIdentifier)
        }
        let missing = Set(allIDs).subtracting(existing)
        if !missing.isEmpty {
            pruneRemovedAssets(missing)
        }
    }

    private func pruneRemovedAssets(_ removedIDs: Set<String>) {
        selectedDeleteIDs.subtract(removedIDs)
        var updated: [DuplicateGroup] = []
        for group in groups {
            let remaining = group.candidates.filter { !removedIDs.contains($0.id) }
            guard remaining.count >= 2 else { continue }
            let newBestID = remaining.contains(where: { $0.id == group.bestID })
                ? group.bestID
                : remaining[DuplicateHashMath.bestCandidateIndex(in: remaining)].id
            let total = remaining.reduce(Int64(0)) { $0 + $1.fileSize }
            let bestSize = remaining.first(where: { $0.id == newBestID })?.fileSize ?? 0
            updated.append(
                DuplicateGroup(
                    id: remaining.map(\.id).sorted().joined(separator: "|"),
                    kind: group.kind,
                    candidates: remaining,
                    bestID: newBestID,
                    reclaimableBytes: max(0, total - bestSize)
                )
            )
        }
        groups = updated
    }
}
