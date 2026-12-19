import SwiftUI

struct RootView: View {
    @Environment(PhotoLibraryService.self) private var library
    @AppStorage(SettingsKey.hasCompletedOnboarding) private var hasCompletedOnboarding = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showSplash = true
    @State private var isInitialShelfReady = false
    @State private var showPreparingHint = false

    private var isAuthorized: Bool {
        library.access == .authorized || library.access == .limited
    }

    var body: some View {
        ZStack {
            Group {
                switch library.access {
                case .authorized, .limited:
                    if hasCompletedOnboarding {
                        MainTabView(
                            isSplashVisible: showSplash,
                            onInitialShelfReady: {
                                isInitialShelfReady = true
                            }
                        )
                    } else {
                        OnboardingView {
                            withAnimation(.smooth) {
                                hasCompletedOnboarding = true
                            }
                        }
                    }
                case .notDetermined, .denied:
                    PermissionView()
                }
            }

            if showSplash {
                FolioSplashView(showPreparingHint: showPreparingHint && isAuthorized)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            let minDuration: Duration = reduceMotion ? .milliseconds(150) : .milliseconds(550)
            let minSplashTask = Task {
                try? await Task.sleep(for: minDuration)
            }

            if isAuthorized {
                let hintTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    if showSplash && !isInitialShelfReady {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            showPreparingHint = true
                        }
                    }
                }

                await library.loadIndex()
                await minSplashTask.value

                if hasCompletedOnboarding {
                    let maxWaitDeadline = ContinuousClock.now + .seconds(2.5)
                    while !isInitialShelfReady
                            && !(library.hasLoadedIndex && library.years.isEmpty && library.albums.isEmpty)
                            && ContinuousClock.now < maxWaitDeadline {
                        try? await Task.sleep(for: .milliseconds(40))
                    }
                }
                hintTask.cancel()
            } else {
                await minSplashTask.value
            }

            withAnimation(.easeOut(duration: 0.36)) {
                showSplash = false
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            let previous = library.access
            let current = library.refreshAccess()
            if (current == .authorized || current == .limited) && (previous != current || library.years.isEmpty) {
                Task { await library.loadIndex() }
            }
        }
    }
}

/// Editorial brand splash matching Reference Image 1 (Cobalt -> Violet -> Magenta -> Coral -> Amber gradient + bold centered wordmark).
private struct FolioSplashView: View {
    var showPreparingHint: Bool = false

    var body: some View {
        ZStack {
            DesignTokens.primaryThemeBackground()

            Text("Pixo")
                .font(.system(size: 56, weight: .black, design: .serif))
                .tracking(-1.0)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.16), radius: 14, y: 4)

            VStack {
                Spacer()
                VStack(spacing: 12) {
                    if showPreparingHint {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white.opacity(0.82))
                            Text("Preparing your library…")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.white.opacity(0.80))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.12), in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.7)
                        }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    Text("Vishwjeet(Digilocker Developer)")
                        .font(.caption2.weight(.medium))
                        .tracking(0.3)
                        .foregroundStyle(.white.opacity(0.68))
                }
                .padding(.bottom, 34)
            }
        }
        .allowsHitTesting(false)
    }
}

struct MainTabView: View {
    var isSplashVisible: Bool = false
    var onInitialShelfReady: (() -> Void)? = nil

    @Environment(PhotoLibraryService.self) private var library
    @Environment(CleanupStore.self) private var store

    @State private var bottomMenu = BottomMenuCoordinator()
    @State private var duplicateStore = DuplicateStore()
    @State private var isBottomMenuHidden = false

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                NavigationStack {
                    LibraryView(
                        isTabActive: bottomMenu.selectedTab == .library,
                        isSplashActive: isSplashVisible,
                        onInitialShelfReady: onInitialShelfReady
                    )
                }
                .opacity(bottomMenu.selectedTab == .library ? 1 : 0)
                .allowsHitTesting(bottomMenu.selectedTab == .library)
                .accessibilityHidden(bottomMenu.selectedTab != .library)

                NavigationStack {
                    DuplicatesView()
                }
                .opacity(bottomMenu.selectedTab == .duplicates ? 1 : 0)
                .allowsHitTesting(bottomMenu.selectedTab == .duplicates)
                .accessibilityHidden(bottomMenu.selectedTab != .duplicates)

                NavigationStack {
                    OnThisDayView()
                }
                .opacity(bottomMenu.selectedTab == .onThisDay ? 1 : 0)
                .allowsHitTesting(bottomMenu.selectedTab == .onThisDay)
                .accessibilityHidden(bottomMenu.selectedTab != .onThisDay)

                NavigationStack {
                    ScreenshotsView()
                }
                .opacity(bottomMenu.selectedTab == .screenshots ? 1 : 0)
                .allowsHitTesting(bottomMenu.selectedTab == .screenshots)
                .accessibilityHidden(bottomMenu.selectedTab != .screenshots)

                NavigationStack {
                    SettingsView()
                }
                .opacity(bottomMenu.selectedTab == .settings ? 1 : 0)
                .allowsHitTesting(bottomMenu.selectedTab == .settings)
                .accessibilityHidden(bottomMenu.selectedTab != .settings)
            }

            PixoBottomMenuBar(
                coordinator: bottomMenu,
                duplicateGroupCount: duplicateStore.groups.count,
                isHidden: isBottomMenuHidden
            )
        }
        .environment(bottomMenu)
        .environment(duplicateStore)
        .onPreferenceChange(HideBottomMenuPreferenceKey.self) { hidden in
            isBottomMenuHidden = hidden
        }
        .preferredColorScheme(.dark)
        .task {
            if library.years.isEmpty {
                await library.loadIndex()
            }
        }
        .task(id: library.years) {
            await refreshReminder()
        }
        .onChange(of: store.cleanedKeys) { _, _ in
            Task { await refreshReminder() }
        }
    }

    private func refreshReminder() async {
        await ReminderService.refresh(
            suggestion: Suggestion.nextMonth(years: library.years, cleaned: store.cleanedKeys)
        )
    }
}

// MARK: - Photo Library Access Stage (Image 1 Primary Theme)

struct PermissionView: View {
    @Environment(PhotoLibraryService.self) private var library
    @Environment(\.openURL) private var openURL

    private var denied: Bool { library.access == .denied }

    var body: some View {
        ZStack {
            DesignTokens.primaryThemeBackground(dimmedForContrast: 0.20)

            VStack(spacing: 26) {
                Spacer()

                VStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(.white.opacity(0.16))
                            .overlay {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(.white.opacity(0.28), lineWidth: 1)
                            }
                            .frame(width: 78, height: 88)
                            .rotationEffect(.degrees(10))
                            .offset(x: 14, y: 2)

                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(.white.opacity(0.22))
                            .background(.ultraThinMaterial.opacity(0.45), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(.white.opacity(0.42), lineWidth: 1)
                            }
                            .overlay {
                                Image(systemName: "photo.stack.fill")
                                    .font(.system(size: 30, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                            .frame(width: 80, height: 90)
                            .rotationEffect(.degrees(-6))
                            .shadow(color: .black.opacity(0.28), radius: 20, y: 10)
                    }
                    .frame(height: 104)
                    .accessibilityHidden(true)

                    Text("Look Back, Tidy Up")
                        .font(.system(size: 34, weight: .bold))
                        .tracking(-0.7)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)

                    Text("Pixo turns your library into a yearly calendar flipbook so you can clean up one month at a time.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.84))
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 16) {
                    featureRow(
                        icon: "calendar",
                        title: "One Flipbook a Year",
                        subtitle: "Browse every month as an interactive photo calendar."
                    )
                    featureRow(
                        icon: "square.stack.3d.up.fill",
                        title: "Smart Best-Shot Stacking",
                        subtitle: "Similar shots group automatically right on your device."
                    )
                    featureRow(
                        icon: "lock.shield.fill",
                        title: "100% Private & On-Device",
                        subtitle: "No servers or uploads. Your photos never leave your iPhone."
                    )
                }
                .padding(20)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(.white.opacity(0.24), lineWidth: 0.75)
                }

                Spacer()

                Button {
                    if denied {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } else {
                        Task { await library.requestAccess() }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Text(denied ? "Open Settings" : "Allow Photo Access")
                            .font(.headline.weight(.semibold))
                        Image(systemName: "arrow.right")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(DesignTokens.onboardingDeepIndigo)
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .background(.white, in: Capsule())
                    .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
                }
                .buttonStyle(FolioTactileButtonStyle())

                if denied {
                    Text("Photo access is turned off. Enable it in Settings to continue.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.80))
                        .multilineTextAlignment(.center)
                }
            }
            .padding(24)
        }
        .preferredColorScheme(.dark)
    }

    private func featureRow(icon: String, title: LocalizedStringKey, subtitle: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.white.opacity(0.16), in: Circle())
                .overlay {
                    Circle().strokeBorder(.white.opacity(0.26), lineWidth: 0.75)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.78))
            }
        }
    }
}

// MARK: - Editorial Onboarding (Image 2 Layout + Image 1 Primary Theme + Clean CTA Button)

struct OnboardingView: View {
    let onFinish: () -> Void

    @Environment(PhotoLibraryService.self) private var library
    @Environment(CleanupStore.self) private var store

    @State private var step = 0
    @State private var isPreparingToEnter = false
    @AppStorage(SettingsKey.reminderEnabled) private var reminderEnabled = false
    @AppStorage(SettingsKey.reminderMinutes) private var reminderMinutes = 21 * 60

    private let totalSteps = 3

    private var suggestion: MonthSummary? {
        Suggestion.nextMonth(years: library.years, cleaned: store.cleanedKeys)
    }

    private var sampleCoverIDs: (top: String?, bottom: String?) {
        var ids: [String] = []
        for year in library.years {
            if let id = year.coverID, !ids.contains(id) { ids.append(id) }
            for month in year.months {
                if let id = month.coverID, !ids.contains(id) { ids.append(id) }
                if ids.count >= 2 { break }
            }
            if ids.count >= 2 { break }
        }
        if ids.count < 2 {
            for album in library.albums {
                if let id = album.coverID, !ids.contains(id) { ids.append(id) }
                if ids.count >= 2 { break }
            }
        }
        return (ids.first, ids.count > 1 ? ids[1] : ids.first)
    }

    private var timeBinding: Binding<Date> {
        Binding {
            Calendar.current.date(
                bySettingHour: reminderMinutes / 60,
                minute: reminderMinutes % 60,
                second: 0,
                of: .now
            ) ?? .now
        } set: { date in
            let c = Calendar.current.dateComponents([.hour, .minute], from: date)
            reminderMinutes = (c.hour ?? 21) * 60 + (c.minute ?? 0)
        }
    }

    var body: some View {
        ZStack {
            DesignTokens.onboardingBackground()

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 24)
                    .padding(.top, 10)

                Spacer(minLength: 8)

                heroCollage
                    .frame(maxWidth: .infinity)
                    .frame(height: 360)

                Spacer(minLength: 14)

                editorialCopySection
                    .padding(.horizontal, 24)

                Spacer(minLength: 18)

                bottomCTABar
                    .padding(.horizontal, 24)
                    .padding(.bottom, 10)

                Text("Developed by Vishwjeet(Digilocker Developer)")
                    .font(.caption2.weight(.medium))
                    .tracking(0.25)
                    .foregroundStyle(.white.opacity(0.66))
                    .padding(.bottom, 10)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            if library.years.isEmpty {
                await library.loadIndex()
            }
        }
    }

    // MARK: Top Bar

    private var topBar: some View {
        HStack {
            HStack(spacing: 6) {
                ForEach(0..<totalSteps, id: \.self) { index in
                    Capsule()
                        .fill(index == step ? Color.white : Color.white.opacity(0.30))
                        .frame(width: index == step ? 26 : 8, height: 5)
                }
            }
            .animation(.snappy, value: step)

            Spacer()

            Button(isPreparingToEnter ? "Preparing…" : "Skip") {
                finishOnboarding()
            }
            .disabled(isPreparingToEnter)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white.opacity(0.82))
            .frame(minHeight: 36)
        }
    }

    // MARK: Overlapping Tilted Photo Cards & Curved Pointer Badges (Reference Image 2)

    private var heroCollage: some View {
        let covers = sampleCoverIDs
        let upperIcon: String = switch step {
        case 0: "photo"
        case 1: "square.stack.3d.up"
        default: "calendar"
        }
        let lowerIcon: String = switch step {
        case 0: "hand.thumbsup"
        case 1: "sparkles"
        default: "bell.badge"
        }

        return ZStack {
            // Subtle translucent glass silhouette backplates matching Image 2
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(.white.opacity(0.09))
                .overlay {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(.white.opacity(0.16), lineWidth: 0.75)
                }
                .frame(width: 176, height: 220)
                .offset(x: -10, y: -54)

            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(.white.opacity(0.09))
                .overlay {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(.white.opacity(0.16), lineWidth: 0.75)
                }
                .frame(width: 180, height: 224)
                .rotationEffect(.degrees(17))
                .offset(x: 34, y: 26)

            // Lower tilted card
            heroPhotoCard(
                photoID: covers.bottom,
                gradientColors: [DesignTokens.primaryMagenta, DesignTokens.primaryAmber],
                fallbackSymbol: step == 2 ? "bell.and.waves.left.and.right.fill" : "photo.on.rectangle.angled"
            )
            .frame(width: 178, height: 182)
            .rotationEffect(.degrees(12))
            .offset(x: 0, y: 74)
            .shadow(color: .black.opacity(0.38), radius: 22, y: 12)

            // Upper overlapping tilted card
            heroPhotoCard(
                photoID: covers.top,
                gradientColors: [DesignTokens.primaryCobalt, DesignTokens.primaryMagenta],
                fallbackSymbol: "books.vertical.fill"
            )
            .frame(width: 186, height: 186)
            .rotationEffect(.degrees(-11))
            .offset(x: -14, y: -58)
            .shadow(color: .black.opacity(0.40), radius: 24, y: 12)

            // Curved white pointer arrow: top card right -> circular frosted icon badge
            OnboardingCurvedArrow(direction: .topRightToBadge)
                .stroke(.white.opacity(0.92), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .frame(width: 64, height: 52)
                .offset(x: 96, y: -96)

            glassIconBadge(systemName: upperIcon)
                .offset(x: 112, y: -44)

            // Curved white pointer arrow: lower card left -> circular frosted icon badge
            OnboardingCurvedArrow(direction: .bottomLeftToBadge)
                .stroke(.white.opacity(0.92), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .frame(width: 56, height: 52)
                .offset(x: -98, y: 94)

            glassIconBadge(systemName: lowerIcon)
                .offset(x: -102, y: 42)
        }
        .animation(.spring(duration: 0.45, bounce: 0.25), value: step)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func heroPhotoCard(
        photoID: String?,
        gradientColors: [Color],
        fallbackSymbol: String
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        ZStack {
            if let photoID {
                AssetImageView(localID: photoID, size: CGSize(width: 240, height: 240))
            } else {
                LinearGradient(
                    colors: gradientColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .overlay {
                    ZStack {
                        Circle()
                            .fill(.white.opacity(0.18))
                            .frame(width: 96, height: 96)
                            .offset(x: 34, y: -34)
                        Image(systemName: fallbackSymbol)
                            .font(.system(size: 42, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.94))
                    }
                }
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.white.opacity(0.32), lineWidth: 1)
        }
    }

    private func glassIconBadge(systemName: String) -> some View {
        ZStack {
            Circle()
                .fill(.white.opacity(0.14))
                .background(.ultraThinMaterial.opacity(0.45), in: Circle())
            Circle()
                .strokeBorder(.white.opacity(0.36), lineWidth: 0.9)
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 46, height: 46)
        .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
    }

    // MARK: Editorial Headline + Context Row

    private var editorialCopySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if step == 0 {
                editorialHeadline(
                    topLine: "Take your photos to",
                    icon: "sparkles",
                    bottomLine: "new heights"
                )
                Text("Turn your camera roll into tactile yearly flipbooks and keep only what matters.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.80))
                    .fixedSize(horizontal: false, vertical: true)
            } else if step == 1 {
                editorialHeadline(
                    topLine: "Keep only your",
                    icon: "square.stack.3d.up",
                    bottomLine: "best shots"
                )

                if library.stats.totalItems > 0 {
                    HStack(spacing: 10) {
                        compactStatBadge(
                            icon: "photo.on.rectangle",
                            text: "\(library.stats.totalItems) items"
                        )
                        if library.stats.burstCount > 0 {
                            compactStatBadge(
                                icon: "square.stack.fill",
                                text: "\(library.stats.burstCount) similar"
                            )
                        }
                        if library.stats.estimatedFreeableBytes > 0 {
                            compactStatBadge(
                                icon: "sparkles",
                                text: "~\(Bytes.string(library.stats.estimatedFreeableBytes)) freeable"
                            )
                        }
                    }
                    .padding(.top, 2)
                } else {
                    Text("Similar bursts and clutter stack automatically, staying 100% private on your iPhone.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.80))
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                editorialHeadline(
                    topLine: "A gentle nudge",
                    icon: "bell",
                    bottomLine: "every evening"
                )

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Daily reminder")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(suggestion.map { "Next up: \($0.key.title)" } ?? "Pick a month in 60 seconds")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.76))
                    }

                    Spacer()

                    DatePicker("Reminder Time", selection: timeBinding, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .colorScheme(.dark)
                        .tint(DesignTokens.primaryMagenta)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(.white.opacity(0.24), lineWidth: 0.75)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.25), value: step)
    }

    private func editorialHeadline(topLine: LocalizedStringKey, icon: String, bottomLine: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(topLine)
                .font(.system(size: 35, weight: .bold))
                .tracking(-0.8)
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.82)

            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(.white.opacity(0.12))
                    Circle()
                        .strokeBorder(.white.opacity(0.36), lineWidth: 1)
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.95))
                }
                .frame(width: 40, height: 40)

                Text(bottomLine)
                    .font(.system(size: 35, weight: .bold))
                    .tracking(-0.8)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
        }
    }

    private func compactStatBadge(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2.weight(.semibold))
            Text(text)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
        }
        .foregroundStyle(.white.opacity(0.94))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.white.opacity(0.14), in: Capsule())
        .overlay {
            Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 0.75)
        }
    }

    // MARK: Bottom Clean CTA Button Bar (No Slider)

    private var bottomCTABar: some View {
        HStack(spacing: 12) {
            if step > 0 {
                Button {
                    HapticsEngine.shared.selectionForce()
                    withAnimation(.smooth) { step -= 1 }
                } label: {
                    ZStack {
                        Circle()
                            .fill(.white.opacity(0.14))
                        Circle()
                            .strokeBorder(.white.opacity(0.30), lineWidth: 1)
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 58, height: 58)
                }
                .buttonStyle(FolioTactileButtonStyle())
                .accessibilityLabel("Previous")
            }

            Button {
                advanceStep()
            } label: {
                HStack(spacing: 10) {
                    if isPreparingToEnter {
                        ProgressView()
                            .controlSize(.small)
                            .tint(DesignTokens.onboardingDeepIndigo)
                        Text("Preparing your library…")
                            .font(.headline.weight(.semibold))
                    } else {
                        Text(step == totalSteps - 1 ? "Get Started" : "Continue")
                            .font(.headline.weight(.semibold))
                        Image(systemName: "arrow.right")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .foregroundStyle(DesignTokens.onboardingDeepIndigo)
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .background(.white, in: Capsule())
                .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
            }
            .disabled(isPreparingToEnter)
            .buttonStyle(FolioTactileButtonStyle())
        }
    }

    private func advanceStep() {
        HapticsEngine.shared.tapOpen()
        if step < totalSteps - 1 {
            withAnimation(.smooth) { step += 1 }
        } else {
            finishOnboarding(requestReminder: true)
        }
    }

    private func finishOnboarding(requestReminder: Bool = false) {
        guard !isPreparingToEnter else { return }
        Task {
            isPreparingToEnter = true
            if requestReminder {
                let granted = await ReminderService.requestPermission()
                reminderEnabled = granted
                await ReminderService.refresh(suggestion: suggestion)
            }
            if !library.hasLoadedIndex {
                await library.loadIndex()
            }
            if !library.hasWarmedInitialCovers {
                let shelfIDs = WheelShelfOrder.build(
                    years: library.years,
                    albums: library.albums,
                    mode: .all
                ).compactMap { item -> String? in
                    switch item {
                    case .year(let y):
                        if case .photo(let id) = store.coverChoice(for: y) { return id }
                        return y.coverID
                    case .album(let a):
                        return a.coverID
                    }
                }
                let priorityIDs = Array(shelfIDs.prefix(4) + shelfIDs.suffix(3))
                await library.prepareInitialShelfCovers(
                    for: priorityIDs,
                    pixelSize: CGSize(width: 512, height: 608)
                )
            }
            onFinish()
        }
    }
}

/// Thin curved white pointer arc with arrowhead matching Reference Image 2.
private struct OnboardingCurvedArrow: Shape {
    enum Direction {
        case topRightToBadge
        case bottomLeftToBadge
    }

    let direction: Direction

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch direction {
        case .topRightToBadge:
            let start = CGPoint(x: rect.minX, y: rect.minY + 6)
            let end = CGPoint(x: rect.maxX - 8, y: rect.maxY - 4)
            let control = CGPoint(x: rect.maxX - 4, y: rect.minY)
            path.move(to: start)
            path.addQuadCurve(to: end, control: control)
            path.move(to: CGPoint(x: end.x - 4.5, y: end.y - 5.5))
            path.addLine(to: end)
            path.addLine(to: CGPoint(x: end.x + 4.5, y: end.y - 5.5))
        case .bottomLeftToBadge:
            let start = CGPoint(x: rect.maxX, y: rect.maxY - 6)
            let end = CGPoint(x: rect.minX + 10, y: rect.minY + 4)
            let control = CGPoint(x: rect.minX + 8, y: rect.maxY)
            path.move(to: start)
            path.addQuadCurve(to: end, control: control)
            path.move(to: CGPoint(x: end.x - 4.5, y: end.y + 5.5))
            path.addLine(to: end)
            path.addLine(to: CGPoint(x: end.x + 4.5, y: end.y + 5.5))
        }
        return path
    }
}
