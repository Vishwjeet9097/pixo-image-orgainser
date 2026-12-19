import SwiftUI
import Photos

/// Loads a PHAsset thumbnail asynchronously and fills whatever space it is given.
struct AssetImageView: View {
    @Environment(PhotoLibraryService.self) private var library
    @Environment(\.displayScale) private var displayScale

    private let source: Source
    var size: CGSize = CGSize(width: 300, height: 300)   // points
    var fit = false

    @State private var image: UIImage?

    private enum Source {
        case asset(PHAsset?)
        case id(String?)
        var key: String? {
            switch self {
            case .asset(let a): a?.localIdentifier
            case .id(let i): i
            }
        }
    }

    init(asset: PHAsset?, size: CGSize = CGSize(width: 300, height: 300), fit: Bool = false) {
        self.source = .asset(asset); self.size = size; self.fit = fit
    }
    init(localID: String?, size: CGSize = CGSize(width: 300, height: 300), fit: Bool = false) {
        self.source = .id(localID); self.size = size; self.fit = fit
    }

    var body: some View {
        let px = CGSize(width: size.width * displayScale, height: size.height * displayScale)
        let mode: PHImageContentMode = fit ? .aspectFit : .aspectFill
        let displayed = image ?? library.cachedThumbnail(forID: source.key, size: px, contentMode: mode)

        Color.secondary.opacity(0.12)
            .overlay {
                if let displayed {
                    Image(uiImage: displayed)
                        .resizable()
                        .aspectRatio(contentMode: fit ? .fit : .fill)
                }
            }
            .clipped()
            .task(id: source.key) { await load(px: px, mode: mode, hasCached: displayed != nil) }
    }

    private func load(px: CGSize, mode: PHImageContentMode, hasCached: Bool) async {
        if hasCached {
            if image == nil, let key = source.key,
               let cached = library.cachedThumbnail(forID: key, size: px, contentMode: mode) {
                image = cached
            }
            return
        }
        let asset: PHAsset?
        switch source {
        case .asset(let a): asset = a
        case .id(let id): asset = id.flatMap(PhotoLibraryService.asset(withID:))
        }
        guard let asset else { image = nil; return }
        if let cached = library.cachedThumbnail(forID: asset.localIdentifier, size: px, contentMode: mode) {
            image = cached
            return
        }
        await library.streamImage(for: asset, size: px, contentMode: mode) { next in
            if image == nil {
                withAnimation(.easeOut(duration: 0.12)) { image = next }
            } else {
                image = next
            }
        }
    }
}
