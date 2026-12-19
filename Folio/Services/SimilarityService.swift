import Photos
import Vision
import CoreGraphics

/// Groups bursts / near-duplicates and picks the best shot. 100% on-device (Vision).
/// Pipeline: time-window runs -> Vision feature-print distance (+ burst id) -> union-find -> score.
actor SimilarityService {
    struct AnalysisProgress: Sendable, Equatable {
        enum Stage: Sendable, Equatable {
            case fetching
            case grouping
            case scoring
            case finishing
        }

        let stage: Stage
        let processed: Int
        let total: Int
        let stacksFound: Int

        var fraction: Double {
            guard total > 0 else {
                return stage == .fetching ? 0.08 : 0.14
            }
            let ratio = Double(processed) / Double(total)
            return min(1.0, max(0.08, 0.08 + ratio * 0.90))
        }
    }

    typealias ImageLoader = @Sendable (PhotoItem) async -> CGImage?
    typealias ProgressHandler = @Sendable (AnalysisProgress) -> Void

    /// Photos taken within this many seconds of each other are candidates for one stack.
    private let timeWindow: TimeInterval = 20
    /// Feature-print distance under which two shots count as "the same moment".
    private let maxDistance: Float = 0.40

    func buildCards(
        from items: [PhotoItem],
        loader: @escaping ImageLoader,
        onProgress: ProgressHandler? = nil
    ) async -> [PhotoCard] {
        let sorted = items.sorted { $0.date < $1.date }
        let total = sorted.count
        onProgress?(AnalysisProgress(stage: .grouping, processed: 0, total: total, stacksFound: 0))

        var runs: [[PhotoItem]] = []
        for item in sorted {
            if item.isVideo { runs.append([item]); continue }
            if let last = runs.last?.last, !last.isVideo,
               item.date.timeIntervalSince(last.date) <= timeWindow {
                runs[runs.count - 1].append(item)
            } else {
                runs.append([item])
            }
        }

        var cards: [PhotoCard] = []
        var processed = 0
        var stacksFound = 0
        let reportStride = max(1, total / 36)
        var lastReported = 0

        for run in runs {
            if Task.isCancelled { break }
            if run.count == 1 {
                cards.append(PhotoCard(id: run[0].id, items: run, bestID: run[0].id))
                processed += 1
                if processed - lastReported >= reportStride || processed == total {
                    lastReported = processed
                    onProgress?(AnalysisProgress(stage: .grouping, processed: processed, total: total, stacksFound: stacksFound))
                }
            } else {
                let baseProcessed = processed
                let currentStacks = stacksFound
                let stepStride = max(1, reportStride / 2)
                let runCards = await cluster(run, loader: loader) { stepProcessed in
                    let current = min(total, baseProcessed + stepProcessed)
                    if stepProcessed % stepStride == 0 || stepProcessed == run.count {
                        onProgress?(AnalysisProgress(stage: .scoring, processed: current, total: total, stacksFound: currentStacks))
                    }
                }
                processed += run.count
                stacksFound += runCards.filter(\.isStack).count
                cards.append(contentsOf: runCards)
                lastReported = processed
                onProgress?(AnalysisProgress(stage: .scoring, processed: processed, total: total, stacksFound: stacksFound))
            }
        }
        onProgress?(AnalysisProgress(stage: .finishing, processed: total, total: total, stacksFound: stacksFound))
        return cards
    }

    private func cluster(
        _ run: [PhotoItem],
        loader: @escaping ImageLoader,
        onStep: (Int) -> Void
    ) async -> [PhotoCard] {
        var images = [CGImage?](repeating: nil, count: run.count)
        var prints = [VNFeaturePrintObservation?](repeating: nil, count: run.count)

        await withTaskGroup(of: (Int, CGImage?, VNFeaturePrintObservation?).self) { group in
            var nextIndex = 0
            var completed = 0
            let maxConcurrent = min(4, run.count)

            while nextIndex < maxConcurrent {
                let idx = nextIndex
                let item = run[idx]
                nextIndex += 1
                group.addTask {
                    let img = await loader(item)
                    let fp = img.flatMap { Self.featurePrint($0) }
                    return (idx, img, fp)
                }
            }

            for await (idx, img, fp) in group {
                if Task.isCancelled { break }
                images[idx] = img
                prints[idx] = fp
                completed += 1
                onStep(completed)

                if nextIndex < run.count {
                    let next = nextIndex
                    let item = run[next]
                    nextIndex += 1
                    group.addTask {
                        let img = await loader(item)
                        let fp = img.flatMap { Self.featurePrint($0) }
                        return (next, img, fp)
                    }
                }
            }
        }
        if Task.isCancelled { return [] }

        var parent = Array(0..<run.count)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }

        for i in 0..<run.count {
            for j in (i + 1)..<run.count {
                let burstA = run[i].asset.burstIdentifier
                var similar = burstA != nil && burstA == run[j].asset.burstIdentifier
                if !similar, let a = prints[i], let b = prints[j] {
                    var d: Float = 0
                    if (try? a.computeDistance(&d, to: b)) != nil, d < maxDistance { similar = true }
                }
                if similar {
                    let ra = find(i), rb = find(j)
                    if ra != rb { parent[rb] = ra }
                }
            }
        }

        var groups: [Int: [Int]] = [:]
        for i in 0..<run.count { groups[find(i), default: []].append(i) }

        return groups.values.sorted { $0[0] < $1[0] }.map { idxs in
            let members = idxs.map { run[$0] }
            if members.count == 1 {
                return PhotoCard(id: members[0].id, items: members, bestID: members[0].id)
            }
            let best = idxs.max { quality(run[$0], images[$0]) < quality(run[$1], images[$1]) } ?? idxs[0]
            return PhotoCard(id: members[0].id, items: members, bestID: run[best].id)
        }
    }

    // MARK: Vision helpers

    private nonisolated static func featurePrint(_ image: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        return request.results?.first
    }

    /// Priority: favorite > face quality > aesthetics > sharpness.
    private func quality(_ item: PhotoItem, _ image: CGImage?) -> Double {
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
            score += Double(obs.overallScore + 1) * 10   // -1...1 -> 0...20
        }

        score += min(sharpness(image) / 500, 1) * 10
        return score
    }

    /// Variance of the Laplacian on a small grayscale copy. Higher = sharper.
    private func sharpness(_ image: CGImage) -> Double {
        let w = 96, h = 96
        var px = [UInt8](repeating: 0, count: w * h)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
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
                sum += v; sumSq += v * v; n += 1
            }
        }
        let mean = sum / n
        return sumSq / n - mean * mean
    }
}
