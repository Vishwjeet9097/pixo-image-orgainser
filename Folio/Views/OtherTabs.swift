import Photos
import PhotosUI
import SwiftUI
import UIKit

// MARK: - On This Day

struct OnThisDayView: View {
    @Environment(PhotoLibraryService.self) private var library
    @Environment(BottomMenuCoordinator.self) private var bottomMenu: BottomMenuCoordinator?
    @State private var groups: [OnThisDayGroup] = []
    @State private var selectedItem: PhotoItem?

    private let columns = [
        GridItem(.adaptive(minimum: 110), spacing: 4)
    ]

    var body: some View {
        ZStack {
            DesignTokens.themeStageBackground()

            ScrollView {
                if groups.isEmpty {
                    ContentUnavailableView(
                        "Nothing on This Day",
                        systemImage: "calendar",
                        description: Text("Photos taken on this date in past years will show up here.")
                    )
                    .foregroundStyle(.white)
                    .padding(.top, 80)
                } else {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(groups) { group in
                            Text(String(group.year))
                                .font(.title2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal)

                            LazyVGrid(columns: columns, spacing: 4) {
                                ForEach(group.items) { item in
                                    Button {
                                        selectedItem = item
                                    } label: {
                                        AssetImageView(
                                            asset: item.asset,
                                            size: CGSize(width: 140, height: 140)
                                        )
                                        .aspectRatio(1, contentMode: .fit)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    }
                                    .buttonStyle(FolioTactileButtonStyle(pressedScale: 0.94))
                                    .accessibilityLabel(
                                        Text("\(item.shortMediaLabel) from \(item.date.formatted(date: .abbreviated, time: .shortened))")
                                    )
                                }
                            }
                            .padding(.horizontal, 4)
                        }
                    }
                    .padding(.top)
                    .padding(.bottom, 96)
                }
            }
            .trackBottomMenuScroll(bottomMenu)
        }
        .preferredColorScheme(.dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle(
            Text(Date.now, format: .dateTime.month(.wide).day())
        )
        .sheet(item: $selectedItem) { item in
            OnThisDayDetailSheet(item: item)
        }
        .task(id: library.years) {
            groups = await library.itemsOnThisDay()
        }
    }
}

private struct OnThisDayDetailSheet: View {
    let item: PhotoItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                DesignTokens.themeStageBackground()
                AssetImageView(asset: item.asset, size: CGSize(width: 600, height: 800), fit: true)
                    .ignoresSafeArea()
            }
            .navigationTitle(item.date.formatted(date: .abbreviated, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Screenshots Collection

struct ScreenshotsView: View {
    @Environment(PhotoLibraryService.self) private var library
    @Environment(BottomMenuCoordinator.self) private var bottomMenu: BottomMenuCoordinator?

    @State private var items: [PhotoItem] = []
    @State private var itemBytes: [String: Int64] = [:]
    @State private var totalBytes: Int64 = 0
    @State private var isLoading = true
    @State private var selectedItem: PhotoItem?
    @State private var openCleanup = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    var body: some View {
        ZStack {
            DesignTokens.themeStageBackground()

            if isLoading {
                WheelLoadingStageView(
                    title: String(localized: "Loading Screenshots"),
                    message: String(localized: "Scanning your screenshots…"),
                    accentColor: DesignTokens.onboardingSecondary,
                    progress: nil
                )
            } else if items.isEmpty {
                ContentUnavailableView(
                    "No Screenshots",
                    systemImage: "camera.viewfinder",
                    description: Text("Screenshots you take will show up here for easy cleanup.")
                )
                .foregroundStyle(.white)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        summaryBanner
                            .padding(.horizontal, 16)
                            .padding(.top, 8)

                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(items) { item in
                                Button {
                                    HapticsEngine.shared.tapOpen()
                                    selectedItem = item
                                } label: {
                                    screenshotTile(for: item)
                                }
                                .buttonStyle(FolioTactileButtonStyle(pressedScale: 0.94))
                                .accessibilityLabel(
                                    Text("Screenshot from \(item.date.formatted(date: .abbreviated, time: .shortened))")
                                )
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                    .padding(.bottom, 152)
                }
                .trackBottomMenuScroll(bottomMenu)
            }
        }
        .preferredColorScheme(.dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle("Screenshots")
        .overlay(alignment: .bottom) {
            if !isLoading && !items.isEmpty {
                cleanUpCTAButton
                    .padding(.bottom, (bottomMenu?.isCollapsed ?? false) ? 18 : 82)
                    .animation(.spring(response: 0.42, dampingFraction: 0.86), value: bottomMenu?.isCollapsed ?? false)
            }
        }
        .sheet(item: $selectedItem) { item in
            QuickPreviewSheet(item: item)
        }
        .navigationDestination(isPresented: $openCleanup) {
            MonthCleanupView(scope: .screenshots)
        }
        .task(id: "\(bottomMenu?.selectedTab.rawValue ?? "screenshots")-\(library.stats.screenshotCount)") {
            guard bottomMenu == nil || bottomMenu?.selectedTab == .screenshots else { return }
            await reloadScreenshots()
        }
        .onChange(of: openCleanup) { _, isActive in
            if !isActive {
                Task { await reloadScreenshots() }
            }
        }
    }

    private var summaryBanner: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [DesignTokens.primaryCobalt.opacity(0.85), DesignTokens.primaryMagenta.opacity(0.85)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Circle()
                    .strokeBorder(.white.opacity(0.32), lineWidth: 0.9)
                Image(systemName: "camera.viewfinder")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 48, height: 48)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("^[\(items.count) screenshot](inflect: true)")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)

                Text(totalBytes > 0
                     ? String(localized: "\(Bytes.string(totalBytes)) total · Tap to inspect")
                     : String(localized: "Tap any screenshot to inspect"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.76))
            }

            Spacer()

            if totalBytes > 0 {
                Text(Bytes.string(totalBytes))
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

    private func screenshotTile(for item: PhotoItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Color.clear
            .aspectRatio(0.76, contentMode: .fit)
            .overlay {
                AssetImageView(asset: item.asset, size: CGSize(width: 240, height: 316))
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.75)
            }
            .overlay(alignment: .bottomTrailing) {
                if let bytes = itemBytes[item.id], bytes > 0 {
                    Text(Bytes.string(bytes))
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(6)
                }
            }
    }

    private var cleanUpCTAButton: some View {
        Button {
            HapticsEngine.shared.tapOpen()
            openCleanup = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.body.weight(.semibold))
                Text("Clean Up")
                    .font(.headline.weight(.semibold))
                if totalBytes > 0 {
                    Text("· \(Bytes.string(totalBytes))")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .opacity(0.76)
                }
            }
            .foregroundStyle(DesignTokens.onboardingDeepIndigo)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(.white, in: Capsule())
            .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
        }
        .buttonStyle(FolioTactileButtonStyle())
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .accessibilityLabel("Clean up screenshots")
    }

    @MainActor
    private func reloadScreenshots() async {
        if items.isEmpty { isLoading = true }
        let fetched = await library.screenshotItems()
        items = fetched
        isLoading = false

        var runningTotal: Int64 = 0
        var sizes: [String: Int64] = [:]
        for item in fetched {
            if Task.isCancelled { return }
            let bytes = await library.cachedOrComputeSize(of: item)
            sizes[item.id] = bytes
            runningTotal += bytes
        }
        if !Task.isCancelled {
            itemBytes = sizes
            totalBytes = runningTotal
        }
    }
}

// MARK: - History

struct HistoryView: View {
    @Environment(CleanupStore.self) private var store

    var body: some View {
        ZStack {
            DesignTokens.themeStageBackground()

            if store.records.isEmpty {
                ContentUnavailableView(
                    "No Cleanups Yet",
                    systemImage: "checkmark.seal",
                    description: Text("Months you finish will be marked here.")
                )
                .foregroundStyle(.white)
            } else {
                List {
                    Section("Total Freed") {
                        Label {
                            Text(Bytes.string(store.totalFreed))
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                        } icon: {
                            Image(systemName: "sparkles")
                                .foregroundStyle(DesignTokens.primaryAmber)
                        }
                        .listRowBackground(Color.white.opacity(0.11))
                    }

                    Section("Cleaned Months") {
                        ForEach(store.records.sorted { $0.key > $1.key }) { rec in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(rec.key.title)
                                        .font(.headline)
                                        .foregroundStyle(.white)

                                    Text("\(rec.deleted) deleted · \(rec.kept) kept")
                                        .font(.subheadline)
                                        .foregroundStyle(.white.opacity(0.72))
                                }

                                Spacer()

                                Text(Bytes.string(rec.freedBytes))
                                    .foregroundStyle(.white.opacity(0.84))
                            }
                            .listRowBackground(Color.white.opacity(0.11))
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .preferredColorScheme(.dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle("History")
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(PhotoLibraryService.self) private var library
    @Environment(CleanupStore.self) private var store
    @Environment(BottomMenuCoordinator.self) private var bottomMenu: BottomMenuCoordinator?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage(SettingsKey.reminderEnabled)
    private var reminderEnabled = false

    @AppStorage(SettingsKey.reminderMinutes)
    private var reminderMinutes = 21 * 60

    @AppStorage(SettingsKey.hasCompletedOnboarding)
    private var hasCompletedOnboarding = true

    @AppStorage("hapticsEnabled")
    private var hapticsEnabled = true

    @State private var notificationAuthorized = true

    // MARK: Reminder Time Binding

    private var timeBinding: Binding<Date> {
        Binding {
            Calendar.current.date(
                bySettingHour: reminderMinutes / 60,
                minute: reminderMinutes % 60,
                second: 0,
                of: .now
            ) ?? .now
        } set: { date in
            let components = Calendar.current.dateComponents([.hour, .minute], from: date)
            reminderMinutes = (components.hour ?? 21) * 60 + (components.minute ?? 0)
        }
    }

    private var accessLabel: String {
        switch library.access {
        case .authorized: String(localized: "Full")
        case .limited: String(localized: "Limited")
        case .denied: String(localized: "Off")
        case .notDetermined: String(localized: "Not Set")
        }
    }

    // MARK: Settings UI

    var body: some View {
        ZStack {
            DesignTokens.themeStageBackground()

            Form {
                Section("Activity") {
                    NavigationLink {
                        HistoryView()
                    } label: {
                        LabeledContent("Cleanup History") {
                            Text(store.totalFreed > 0 ? Bytes.string(store.totalFreed) : String(localized: "None"))
                                .foregroundStyle(.white.opacity(0.76))
                        }
                    }
                }
                .listRowBackground(Color.white.opacity(0.11))

                Section("Evening Reminder") {
                    Toggle("Suggest a month each night", isOn: $reminderEnabled)

                    if reminderEnabled {
                        DatePicker(
                            "Time",
                            selection: timeBinding,
                            displayedComponents: .hourAndMinute
                        )

                        if !notificationAuthorized {
                            Button("Enable Notifications in Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    openURL(url)
                                }
                            }
                            .foregroundStyle(DesignTokens.primaryAmber)
                        }
                    }
                }
                .listRowBackground(Color.white.opacity(0.11))

                Section("Photo Access") {
                    LabeledContent("Access", value: accessLabel)

                    if library.access == .limited {
                        Button("Select More Photos") {
                            presentLimitedPicker()
                        }
                    }

                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                }
                .listRowBackground(Color.white.opacity(0.11))

                Section("Experience") {
                    Toggle("Haptic Feedback", isOn: $hapticsEnabled)

                    Button("Replay Intro & Library Insights") {
                        hasCompletedOnboarding = false
                    }
                }
                .listRowBackground(Color.white.opacity(0.11))

                Section("Privacy") {
                    Text("Pixo works entirely on your device. There are no servers and no uploads, and your photos never leave your iPhone.")
                        .font(.callout)
                }
                .listRowBackground(Color.white.opacity(0.11))

                Section("About") {
                    LabeledContent(
                        "Developer",
                        value: "Vishwjeet(Digilocker Developer)"
                    )

                    LabeledContent(
                        "Version",
                        value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
                    )
                }
                .listRowBackground(Color.white.opacity(0.11))
            }
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 92, for: .scrollContent)
            .trackBottomMenuScroll(bottomMenu)
        }
        .preferredColorScheme(.dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle("Settings")
        .task {
            notificationAuthorized = await ReminderService.isAuthorized()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { notificationAuthorized = await ReminderService.isAuthorized() }
            }
        }
        .onChange(of: reminderEnabled) { _, enabled in
            Task {
                if enabled {
                    let granted = await ReminderService.requestPermission()
                    notificationAuthorized = granted
                    if !granted {
                        reminderEnabled = false
                        return
                    }
                }
                await refreshReminder()
            }
        }
        .onChange(of: reminderMinutes) { _, _ in
            Task { await refreshReminder() }
        }
    }

    // MARK: Refresh Reminder

    private func refreshReminder() async {
        await ReminderService.refresh(
            suggestion: Suggestion.nextMonth(years: library.years, cleaned: store.cleanedKeys)
        )
    }

    // MARK: Limited Photo Library Picker

    @MainActor
    private func presentLimitedPicker() {
        guard library.access == .limited else { return }

        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first,
            var top = windowScene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            return
        }
        while let presented = top.presentedViewController {
            top = presented
        }

        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top) { _ in }
    }
}
