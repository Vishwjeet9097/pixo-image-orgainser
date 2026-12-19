import Observation
import SwiftUI

enum BottomMenuTab: String, CaseIterable, Identifiable, Hashable {
    case library
    case duplicates
    case onThisDay
    case screenshots
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: String(localized: "Library")
        case .duplicates: String(localized: "Duplicates")
        case .onThisDay: String(localized: "On This Day")
        case .screenshots: String(localized: "Screenshots")
        case .settings: String(localized: "Settings")
        }
    }

    var systemImage: String {
        switch self {
        case .library: "books.vertical"
        case .duplicates: "square.on.square"
        case .onThisDay: "calendar.badge.clock"
        case .screenshots: "camera.viewfinder"
        case .settings: "slider.horizontal.3"
        }
    }

    var selectedSystemImage: String {
        switch self {
        case .library: "books.vertical.fill"
        case .duplicates: "square.filled.on.square"
        case .onThisDay: "calendar.badge.clock"
        case .screenshots: "camera.viewfinder"
        case .settings: "slider.horizontal.3"
        }
    }
}

struct HideBottomMenuPreferenceKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

@MainActor
@Observable
final class BottomMenuCoordinator {
    var selectedTab: BottomMenuTab = .library
    private(set) var isCollapsed: Bool = false
    private(set) var isScrolling: Bool = false

    @ObservationIgnored private let expandDelay: Duration
    @ObservationIgnored private var expandTask: Task<Void, Never>?

    init(expandDelay: Duration = .seconds(5)) {
        self.expandDelay = expandDelay
    }

    func selectTab(_ tab: BottomMenuTab) {
        expandTask?.cancel()
        expandTask = nil
        isScrolling = false
        isCollapsed = false
        selectedTab = tab
    }

    func expandNow() {
        expandTask?.cancel()
        expandTask = nil
        isScrolling = false
        isCollapsed = false
    }

    func reportScrollActive(_ active: Bool) {
        if active {
            expandTask?.cancel()
            expandTask = nil
            isScrolling = true
            if !isCollapsed {
                isCollapsed = true
            }
        } else {
            isScrolling = false
            guard isCollapsed else { return }
            scheduleAutoExpand()
        }
    }

    private func scheduleAutoExpand() {
        expandTask?.cancel()
        let delay = expandDelay
        expandTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, !self.isScrolling else { return }
            self.isCollapsed = false
            self.expandTask = nil
        }
    }
}

extension View {
    func bottomMenuHidden(_ hidden: Bool = true) -> some View {
        preference(key: HideBottomMenuPreferenceKey.self, value: hidden)
    }

    func trackBottomMenuScroll(_ coordinator: BottomMenuCoordinator?) -> some View {
        onScrollPhaseChange { _, newPhase in
            guard let coordinator else { return }
            switch newPhase {
            case .interacting, .tracking, .decelerating:
                coordinator.reportScrollActive(true)
            case .idle:
                coordinator.reportScrollActive(false)
            case .animating:
                break
            @unknown default:
                break
            }
        }
    }
}

struct PixoBottomMenuBar: View {
    @Bindable var coordinator: BottomMenuCoordinator
    var duplicateGroupCount: Int = 0
    var isHidden: Bool = false

    @Namespace private var tabHighlightNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var morphAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.16)
            : .spring(response: 0.42, dampingFraction: 0.86)
    }

    var body: some View {
        Group {
            if !isHidden {
                HStack {
                    if coordinator.isCollapsed {
                        collapsedButton
                            .transition(.scale(scale: 0.82).combined(with: .opacity))
                        Spacer(minLength: 0)
                    } else {
                        expandedDock
                            .transition(.scale(scale: 0.92, anchor: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, coordinator.isCollapsed ? 18 : 12)
                .padding(.bottom, 6)
                .animation(morphAnimation, value: coordinator.isCollapsed)
            }
        }
        .animation(.easeOut(duration: 0.2), value: isHidden)
    }

    private var collapsedButton: some View {
        Button {
            HapticsEngine.shared.selectionForce()
            withAnimation(morphAnimation) {
                coordinator.expandNow()
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: coordinator.selectedTab.selectedSystemImage)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)

                if duplicateGroupCount > 0 && coordinator.selectedTab != .duplicates {
                    Circle()
                        .fill(DesignTokens.primaryMagenta)
                        .frame(width: 9, height: 9)
                        .overlay {
                            Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1)
                        }
                        .offset(x: -10, y: 11)
                }
            }
        }
        .buttonStyle(FolioTactileButtonStyle(pressedScale: 0.92))
        .folioGlassCircle()
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
        .accessibilityLabel(Text("Expand navigation menu, current tab \(coordinator.selectedTab.title)"))
    }

    private var expandedDock: some View {
        HStack(spacing: 2) {
            ForEach(BottomMenuTab.allCases) { tab in
                let isSelected = coordinator.selectedTab == tab
                Button {
                    guard coordinator.selectedTab != tab else { return }
                    HapticsEngine.shared.selectionForce()
                    withAnimation(morphAnimation) {
                        coordinator.selectTab(tab)
                    }
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: isSelected ? tab.selectedSystemImage : tab.systemImage)
                                .font(.system(size: 18, weight: isSelected ? .semibold : .medium))
                                .symbolEffect(.bounce.up, value: isSelected)
                                .frame(height: 22)

                            if tab == .duplicates && duplicateGroupCount > 0 {
                                Text(duplicateGroupCount > 99 ? "99+" : "\(duplicateGroupCount)")
                                    .font(.system(size: 9, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1.5)
                                    .background(DesignTokens.primaryMagenta, in: Capsule())
                                    .offset(x: 13, y: -5)
                            }
                        }

                        Text(tab.title)
                            .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.76)
                    }
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.68))
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            DesignTokens.primaryMagenta.opacity(0.36),
                                            DesignTokens.primaryCobalt.opacity(0.28)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .overlay {
                                    Capsule()
                                        .strokeBorder(.white.opacity(0.28), lineWidth: 0.75)
                                }
                                .matchedGeometryEffect(id: "activeBottomTabPill", in: tabHighlightNamespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tabAccessibilityLabel(for: tab))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .frame(maxWidth: 460)
        .folioGlassPill()
        .shadow(color: .black.opacity(0.32), radius: 18, y: 8)
    }

    private func tabAccessibilityLabel(for tab: BottomMenuTab) -> Text {
        if tab == .duplicates && duplicateGroupCount > 0 {
            return Text("\(tab.title), ^[\(duplicateGroupCount) group](inflect: true) found")
        }
        return Text(tab.title)
    }
}
