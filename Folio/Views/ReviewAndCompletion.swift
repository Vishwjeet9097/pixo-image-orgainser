import SwiftUI

struct ReviewSheet: View {
    let session: CleanupSession
    let onConfirm: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 6)]

    var body: some View {
        let marked = session.markedItems
        NavigationStack {
            ZStack {
                DesignTokens.themeStageBackground()

                ScrollView {
                    Text("Tap a photo to keep it after all.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.76))
                        .padding(.top, 8)
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(marked) { item in
                            Button { withAnimation(.snappy) { session.restore(item.id) } } label: {
                                AssetImageView(asset: item.asset, size: CGSize(width: 120, height: 120))
                                    .aspectRatio(1, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(alignment: .bottomLeading) {
                                        HStack(spacing: 4) {
                                            if item.isScreenshot || item.isVideo {
                                                Image(systemName: item.isVideo ? "video.fill" : "camera.viewfinder")
                                                    .font(.caption2)
                                                    .padding(4)
                                                    .background(.ultraThinMaterial, in: Circle())
                                            }
                                            if let bytes = session.itemBytes[item.id], bytes > 0 {
                                                Text(Bytes.string(bytes))
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 2)
                                                    .background(.ultraThinMaterial, in: Capsule())
                                            }
                                        }
                                        .padding(4)
                                    }
                            }
                            .buttonStyle(FolioTactileButtonStyle(pressedScale: 0.94))
                            .accessibilityLabel(
                                Text("Keep \(item.shortMediaLabel) from \(item.date.formatted(date: .abbreviated, time: .shortened)) instead")
                            )
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 90)
                }
            }
            .preferredColorScheme(.dark)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationTitle("Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                }
            }
            .safeAreaBar(edge: .bottom) {
                Button {
                    busy = true
                    Task {
                        await onConfirm()
                        busy = false
                    }
                } label: {
                    Text("Delete \(marked.count) · \(Bytes.string(session.markedBytes))")
                        .frame(maxWidth: .infinity)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(busy || marked.isEmpty)
                .padding(.horizontal, 24)
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct CompletionView: View {
    let month: MonthKey
    var scope: CleanupScope? = nil
    let outcome: CleanupSession.Outcome
    let onDone: () -> Void

    @State private var stamped = false
    @State private var shareImage: Image?

    private var roomForPhotos: Int { Int(outcome.freedBytes / 3_000_000) }

    private var stampTitle: String {
        scope?.completionTitle ?? String(localized: "\(month.monthName) Cleaned")
    }

    private var shareSubtitle: String {
        scope?.shareSubtitle ?? month.title
    }

    private var shouldShowCalendar: Bool {
        scope == nil || scope?.monthKey != nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DesignTokens.primaryThemeBackground(dimmedForContrast: 0.24)

                ScrollView {
                    VStack(spacing: 28) {
                        StampView(text: stampTitle, color: .white)
                            .rotationEffect(.degrees(-8))
                            .scaleEffect(stamped ? 1 : 2.4)
                            .opacity(stamped ? 1 : 0)
                            .padding(.top, 24)

                        VStack(spacing: 6) {
                            Text(Bytes.string(outcome.freedBytes))
                                .font(.system(size: 52, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                            Text("freed up")
                                .foregroundStyle(.white.opacity(0.80))
                            if roomForPhotos > 0 {
                                Text("Room for about ^[\(roomForPhotos) more photo](inflect: true)")
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.76))
                            }
                        }

                        HStack(spacing: 32) {
                            stat(outcome.kept, "Kept")
                            stat(outcome.deleted, "Deleted")
                        }
                        .foregroundStyle(.white)

                        if shouldShowCalendar {
                            MonthCalendar(month: month, days: outcome.days)
                                .padding(14)
                                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                                        .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                                }
                                .padding(.horizontal)
                        }

                        Text("Deleted photos stay in Recently Deleted for 30 days.")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.76))
                    }
                    .padding()
                }
            }
            .preferredColorScheme(.dark)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if let shareImage {
                        ShareLink(
                            item: shareImage,
                            preview: SharePreview("\(shareSubtitle) cleaned", image: shareImage)
                        ) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.success, trigger: stamped)
            .task {
                withAnimation(.spring(duration: 0.6, bounce: 0.45)) { stamped = true }
                render()
            }
        }
    }

    private func stat(_ value: Int, _ title: LocalizedStringKey) -> some View {
        VStack {
            Text("\(value)").font(.title.bold())
            Text(title).font(.subheadline).foregroundStyle(.white.opacity(0.78))
        }
    }

    @MainActor private func render() {
        let renderer = ImageRenderer(
            content: ShareCard(month: month, scope: scope, outcome: outcome).frame(width: 360, height: 480)
        )
        renderer.scale = 3
        if let ui = renderer.uiImage { shareImage = Image(uiImage: ui) }
    }
}

/// Static image for sharing. Contains no photos, only the numbers.
struct ShareCard: View {
    let month: MonthKey
    var scope: CleanupScope? = nil
    let outcome: CleanupSession.Outcome

    private var stampTitle: String {
        scope?.completionTitle ?? String(localized: "\(month.monthName) Cleaned")
    }

    private var subtitle: String {
        scope?.shareSubtitle ?? month.title
    }

    var body: some View {
        ZStack {
            DesignTokens.primaryThemeBackground()
            VStack(spacing: 18) {
                Text(subtitle).font(.title2.weight(.semibold))
                Text(stampTitle.uppercased())
                    .font(.title.weight(.black)).tracking(2)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white, lineWidth: 4) }
                    .rotationEffect(.degrees(-6))
                Text(Bytes.string(outcome.freedBytes))
                    .font(.system(size: 64, weight: .bold, design: .rounded))
                Text("freed up")
                Text("\(outcome.deleted) deleted · \(outcome.kept) kept").font(.subheadline)
            }
            .foregroundStyle(.white)
        }
    }
}
