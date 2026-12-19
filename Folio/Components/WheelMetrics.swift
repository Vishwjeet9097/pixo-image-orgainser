import SwiftUI

enum WheelCoordinateSpace {
    static let name = "folioWheelSpace"
}

enum WheelElementRole: Sendable {
    case label
    case card
}

/// Pure math mapping vertical scroll distance into a rotating circular-table wheel (unit-testable).
struct WheelMetrics: Equatable, Sendable {
    let offset: Double
    let rotationZDegrees: Double
    let rotationXDegrees: Double
    let scale: Double
    let opacity: Double
    let blurRadius: Double
    let labelBlurRadius: Double
    let labelOpacity: Double
    let cardBlurRadius: Double
    let horizontalOffset: Double
    let verticalCorrection: Double

    /// Circular turntable projection along the right semicircle (-90°...0°...+90°).
    /// - Left numbers use progressive blur: 0 at focus -> very light near center -> medium -> heavy at both edges.
    /// - Right cards keep the 3 center complete cards razor crisp (0 blur) and slightly blur only the 2 edge-cropped cards.
    static func evaluateCircular(deltaY: Double, radius: Double) -> WheelMetrics {
        let safeRadius = max(540.0, radius)
        let rawAngle = deltaY / safeRadius
        let clampedAngle = max(-.pi * 0.5, min(.pi * 0.5, rawAngle))

        let targetCircleY = safeRadius * sin(clampedAngle)
        let verticalCorrection = targetCircleY - deltaY
        let horizontalOffset = safeRadius * 0.50 * (cos(clampedAngle) - 1.0)
        let rotationDegrees = clampedAngle * 180.0 / .pi

        let absNorm = min(1.0, abs(rawAngle) / (.pi * 0.5))
        let scale = 1.0 - pow(absNorm, 1.8) * 0.14
        let absDeg = abs(rawAngle) * 180.0 / .pi

        // Progressive number blur:
        // center (0°) = 0.0 -> nearest (±17°) = ~0.8pt -> near edge (±34°) = ~2.9pt -> both edges (±52°+) = ~5.8pt
        let labelBlurRadius: Double
        if absDeg <= 7.0 {
            labelBlurRadius = 0.0
        } else if absDeg <= 21.0 {
            let t = (absDeg - 7.0) / 14.0
            labelBlurRadius = t * 1.1
        } else if absDeg <= 38.0 {
            let t = (absDeg - 21.0) / 17.0
            labelBlurRadius = 1.1 + t * 2.3
        } else {
            let t = min(1.0, (absDeg - 38.0) / 20.0)
            labelBlurRadius = 3.4 + t * 3.4
        }

        let labelOpacity: Double
        if absDeg <= 7.0 {
            labelOpacity = 1.0
        } else if absDeg <= 22.0 {
            let t = (absDeg - 7.0) / 15.0
            labelOpacity = 1.0 - t * 0.16
        } else if absDeg <= 40.0 {
            let t = (absDeg - 22.0) / 18.0
            labelOpacity = 0.84 - t * 0.42
        } else if absDeg < 54.0 {
            let t = (absDeg - 40.0) / 14.0
            labelOpacity = max(0.0, 0.42 * (1.0 - t))
        } else {
            labelOpacity = 0.0
        }

        // Right image / book card blur:
        // 3 complete center cards (0 and ±1, <= 22°) stay completely sharp (0.0pt),
        // while the 2 edge-cropped cards (40-50% visible around ±34°) receive a smooth edge blur (~2.6pt up to ~4.8pt).
        let cardBlurRadius: Double
        if absDeg <= 22.0 {
            cardBlurRadius = 0.0
        } else if absDeg <= 45.0 {
            let t = (absDeg - 22.0) / 23.0
            cardBlurRadius = t * 4.6
        } else {
            let t = min(1.0, (absDeg - 45.0) / 16.0)
            cardBlurRadius = 4.6 + t * 1.4
        }

        let opacity: Double
        if absDeg <= 23.0 {
            opacity = 1.0 - (absDeg / 23.0) * 0.04
        } else if absDeg <= 44.0 {
            let t = (absDeg - 23.0) / 21.0
            opacity = 0.96 - t * 0.24
        } else if absDeg < 60.0 {
            let t = (absDeg - 44.0) / 16.0
            opacity = max(0.0, 0.72 * (1.0 - t))
        } else {
            opacity = 0.0
        }

        return WheelMetrics(
            offset: rawAngle,
            rotationZDegrees: rotationDegrees,
            rotationXDegrees: 0.0,
            scale: scale,
            opacity: opacity,
            blurRadius: labelBlurRadius,
            labelBlurRadius: labelBlurRadius,
            labelOpacity: labelOpacity,
            cardBlurRadius: cardBlurRadius,
            horizontalOffset: horizontalOffset,
            verticalCorrection: verticalCorrection
        )
    }

    /// Normalized offset evaluation (used for unit-testing normalized wheel positions).
    static func evaluate(offset: Double) -> WheelMetrics {
        let pitch = 222.0
        let radius = 740.0
        return evaluateCircular(deltaY: offset * pitch, radius: radius)
    }

    static let focused = WheelMetrics.evaluate(offset: 0)

    /// Normalized proximity to focal center (`1.0` at dead center -> `0.0` at >= 1 slot away).
    static func centerProximity(deltaY: Double, pitch: Double = 222.0) -> Double {
        let safePitch = max(80.0, pitch)
        return max(0.0, 1.0 - abs(deltaY) / safePitch)
    }

    /// Subtle 3D book-spine tilt around the Y axis as cards roll along the wheel arc (`0°` dead center).
    static func bookSpineTiltYDegrees(deltaY: Double, radius: Double) -> Double {
        let safeRadius = max(540.0, radius)
        let angle = max(-1.0, min(1.0, deltaY / (safeRadius * 0.52)))
        return -abs(angle) * 7.5
    }
}

/// Pure, unit-testable detent target selector guaranteeing the wheel settles on an item rather than between two.
struct WheelSlotMeasurement: Equatable, Sendable {
    let slotID: String
    let itemID: String
    let deltaY: Double
}

enum WheelSnapTargetSelector {
    static func nearestSlot(in measurements: [WheelSlotMeasurement]) -> WheelSlotMeasurement? {
        measurements.min { lhs, rhs in
            let lAbs = abs(lhs.deltaY)
            let rAbs = abs(rhs.deltaY)
            if abs(lAbs - rAbs) > 0.001 {
                return lAbs < rAbs
            }
            let lMain = lhs.slotID.hasPrefix("main#")
            let rMain = rhs.slotID.hasPrefix("main#")
            if lMain != rMain {
                return lMain && !rMain
            }
            return lhs.slotID < rhs.slotID
        }
    }
}

/// Filter modes for the Home Wheel shelf (`all` is the curated default centered on current year + smart albums).
enum WheelShelfFilterMode: String, CaseIterable, Identifiable, Sendable {
    case all
    case yearsOnly
    case albumsOnly

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .all: String(localized: "All")
        case .yearsOnly: String(localized: "Years")
        case .albumsOnly: String(localized: "Albums")
        }
    }

    var menuTitle: String {
        switch self {
        case .all: String(localized: "Years & Albums")
        case .yearsOnly: String(localized: "Years")
        case .albumsOnly: String(localized: "Albums")
        }
    }
}

/// Builds clean shelf order keeping current year at the anchor followed by curated albums and prior years.
enum WheelShelfOrder {
    static func build(
        years: [YearSummary],
        albums: [AlbumSummary],
        mode: WheelShelfFilterMode,
        currentYear: Int = Calendar.current.component(.year, from: .now)
    ) -> [WheelShelfItem] {
        let yearItems = years.map(WheelShelfItem.year)
        let albumItems = albums.map(WheelShelfItem.album)

        switch mode {
        case .yearsOnly:
            return yearItems.isEmpty ? albumItems : yearItems
        case .albumsOnly:
            return albumItems.isEmpty ? yearItems : albumItems
        case .all:
            guard !yearItems.isEmpty else { return albumItems }
            let anchorIdx = years.firstIndex(where: { $0.year == currentYear }) ?? 0
            let anchorItem = yearItems[anchorIdx]
            let otherYears = yearItems.enumerated().compactMap { $0.offset == anchorIdx ? nil : $0.element }
            return [anchorItem] + albumItems + otherYears
        }
    }
}

/// Selects the default focal shelf item so the current calendar year always starts dead-center on launch.
enum WheelShelfDefaultSelection {
    static func initialFocusID(
        in items: [WheelShelfItem],
        currentYear: Int = Calendar.current.component(.year, from: .now)
    ) -> String? {
        if let current = items.first(where: {
            if case .year(let y) = $0 { return y.year == currentYear }
            return false
        }) {
            return current.id
        }
        if let firstYear = items.first(where: {
            if case .year = $0 { return true }
            return false
        }) {
            return firstYear.id
        }
        return items.first?.id
    }
}

extension View {
    /// Applies shared circular-wheel rigid curvature & rotation around the viewport's horizontal center,
    /// using the stable `WheelCoordinateSpace.name` space so `deltaY` and `wheelRadius` stay exact.
    func wheelElementVisualEffect(
        role: WheelElementRole,
        viewportSize: CGSize,
        reduceMotion: Bool
    ) -> some View {
        let isReduceMotion = reduceMotion
        let safeViewport = CGSize(
            width: max(320.0, viewportSize.width),
            height: max(480.0, viewportSize.height)
        )
        return visualEffect { content, proxy in
            let frame = proxy.frame(in: .named(WheelCoordinateSpace.name))
            let deltaY = Double(frame.midY) - Double(safeViewport.height) * 0.5
            let wheelRadius = max(560.0, Double(safeViewport.height) * 0.85)
            let metrics = WheelMetrics.evaluateCircular(deltaY: deltaY, radius: wheelRadius)
            let proximity = WheelMetrics.centerProximity(deltaY: deltaY)

            let elementWidth = max(1.0, Double(frame.width))
            let pivotX = Double(safeViewport.width) * 0.5
            let centerX = Double(frame.midX)
            let pivotAnchor = UnitPoint(x: 0.5 + (pivotX - centerX) / elementWidth, y: 0.5)

            let blur = isReduceMotion ? 0.0 : (role == .label ? metrics.labelBlurRadius : metrics.cardBlurRadius)
            let alpha = isReduceMotion ? (abs(deltaY) < 120 ? 1.0 : 0.72) : (role == .label ? metrics.labelOpacity : metrics.opacity)
            let focusBoost = isReduceMotion ? 1.0 : (role == .label ? (1.0 + 0.05 * proximity) : (1.0 + 0.03 * proximity))
            let scale = isReduceMotion ? 1.0 : metrics.scale * focusBoost
            let angle = isReduceMotion ? Angle.zero : .degrees(metrics.rotationZDegrees)
            let tiltY = (isReduceMotion || role == .label) ? 0.0 : WheelMetrics.bookSpineTiltYDegrees(deltaY: deltaY, radius: wheelRadius)
            let dx = isReduceMotion ? 0.0 : metrics.horizontalOffset
            let dy = isReduceMotion ? 0.0 : metrics.verticalCorrection

            return content
                .blur(radius: blur)
                .rotation3DEffect(.degrees(tiltY), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.45)
                .scaleEffect(scale, anchor: pivotAnchor)
                .rotationEffect(angle, anchor: pivotAnchor)
                .offset(x: dx, y: dy)
                .opacity(alpha)
        }
    }
}

/// Fixed left-edge luminous focal indicator aligned cleanly to the wheel's center axis.
struct FocusArrow: View {
    var body: some View {
        HStack(spacing: 4) {
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [DesignTokens.primaryAmber, .white],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 3, height: 18)
                .shadow(color: DesignTokens.primaryAmber.opacity(0.65), radius: 6)

            Image(systemName: "arrowtriangle.right.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(DesignTokens.primaryText)
                .shadow(color: .black.opacity(0.32), radius: 4, y: 1)
        }
        .padding(.leading, 12)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
