import SwiftUI
import UIKit

enum DesignTokens {
    // MARK: Primary Reference Theme Palette (Image 1: Cobalt -> Violet -> Magenta -> Coral -> Amber)
    static let primaryCobalt = Color(red: 0.114, green: 0.310, blue: 0.910)   // #1D4FE8
    static let primaryViolet = Color(red: 0.560, green: 0.255, blue: 0.720)   // #8F41B8
    static let primaryMagenta = Color(red: 0.840, green: 0.247, blue: 0.480)  // #D63F7A
    static let primaryCoral = Color(red: 0.930, green: 0.425, blue: 0.240)    // #ED6C3D
    static let primaryAmber = Color(red: 0.965, green: 0.733, blue: 0.114)    // #F6BB1D

    // Semantic aliases wired to the Image 1 primary theme
    static let onboardingAccent = primaryMagenta
    static let onboardingSecondary = primaryAmber
    static let onboardingDeepIndigo = Color(red: 0.068, green: 0.088, blue: 0.300)
    static let onboardingCobalt = primaryCobalt

    static var onboardingGradient: LinearGradient {
        LinearGradient(
            colors: [primaryCobalt, primaryViolet, primaryMagenta, primaryCoral, primaryAmber],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Primary Image 1 atmospheric backdrop used across Splash, Onboarding, Permission, Loading, and Completion.
    @ViewBuilder
    static func primaryThemeBackground(dimmedForContrast: Double = 0.0) -> some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: primaryCobalt, location: 0.00),
                    .init(color: Color(red: 0.245, green: 0.320, blue: 0.880), location: 0.16),
                    .init(color: primaryViolet, location: 0.36),
                    .init(color: primaryMagenta, location: 0.55),
                    .init(color: primaryCoral, location: 0.76),
                    .init(color: primaryAmber, location: 1.00)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Upper-left cobalt intensity boost matching Image 1
            RadialGradient(
                colors: [
                    primaryCobalt.opacity(0.65),
                    .clear
                ],
                center: UnitPoint(x: 0.22, y: 0.08),
                startRadius: 10,
                endRadius: 340
            )

            // Lower-center warm golden sun pool matching Image 1 bottom glow
            RadialGradient(
                colors: [
                    primaryAmber.opacity(0.75),
                    primaryCoral.opacity(0.30),
                    .clear
                ],
                center: UnitPoint(x: 0.52, y: 0.94),
                startRadius: 12,
                endRadius: 320
            )

            if dimmedForContrast > 0 {
                LinearGradient(
                    colors: [
                        Color(red: 0.04, green: 0.03, blue: 0.12).opacity(dimmedForContrast * 1.15),
                        Color(red: 0.05, green: 0.03, blue: 0.11).opacity(dimmedForContrast * 0.82),
                        Color(red: 0.07, green: 0.03, blue: 0.10).opacity(dimmedForContrast)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// Reference Image 2 atmospheric variation: deep studio contrast over the primary Image 1 palette so photos & curved arrows pop.
    @ViewBuilder
    static func onboardingBackground() -> some View {
        ZStack {
            primaryThemeBackground(dimmedForContrast: 0.22)

            // Soft edge framing keeping top-left deep cobalt and bottom golden warmth clear
            RadialGradient(
                colors: [
                    .clear,
                    Color(red: 0.03, green: 0.02, blue: 0.12).opacity(0.28)
                ],
                center: .center,
                startRadius: 160,
                endRadius: 500
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// Unified vibrant Image 1 stage backdrop used on every content screen (Wheels, Calendar Book, Tabs & Sheets)
    /// so the Cobalt -> Violet -> Magenta -> Coral -> Amber flow is clearly visible behind photos & white type.
    @ViewBuilder
    static func themeStageBackground() -> some View {
        primaryThemeBackground(dimmedForContrast: 0.18)
    }

    // MARK: Surfaces
    static let wheelBackground = Color(red: 0.085, green: 0.065, blue: 0.220)
    static let bookBaseBackground = Color(red: 0.085, green: 0.065, blue: 0.220)
    static let primaryText = Color.white
    static let secondaryText = Color.white.opacity(0.82)

    @ViewBuilder
    static var wheelBackdrop: some View {
        themeStageBackground()
    }

    // MARK: Radii & Sizing
    static let cardCornerRadius: CGFloat = 28
    static let photoCardCornerRadius: CGFloat = 22
    static let detailCardCornerRadius: CGFloat = 20
    static let minTapTarget: CGFloat = 44

    // MARK: Typography
    static func serifDisplay(_ size: CGFloat) -> Font {
        .system(size: size, weight: .black, design: .serif)
    }

    static func bookAmbientBackground(accent: Color) -> LinearGradient {
        LinearGradient(
            colors: [
                primaryCobalt.opacity(0.38),
                primaryMagenta.opacity(0.28),
                bookBaseBackground
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    @ViewBuilder
    static func bookStageBackground(primary: Color, secondary: Color) -> some View {
        ZStack {
            themeStageBackground()

            // Subtle whisper of the active book/month ink without overpowering the primary Image 1 palette
            RadialGradient(
                colors: [
                    primary.opacity(0.18),
                    secondary.opacity(0.08),
                    .clear
                ],
                center: UnitPoint(x: 0.54, y: 0.50),
                startRadius: 20,
                endRadius: 340
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

struct GlassPillStyle: ViewModifier {
    var cornerRadius: CGFloat? = nil

    func body(content: Content) -> some View {
        if let cornerRadius {
            content
                .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content
                .glassEffect(.regular.interactive(), in: Capsule())
        }
    }
}

extension View {
    func folioGlassPill(cornerRadius: CGFloat? = nil) -> some View {
        modifier(GlassPillStyle(cornerRadius: cornerRadius))
    }

    func folioGlassCircle() -> some View {
        self.glassEffect(.regular.interactive(), in: Circle())
    }

    /// Adds a non-blocking tactile press scale + exact-location luminous glass ripple to any rounded card.
    func folioTouchFeedback(cornerRadius: CGFloat, isEnabled: Bool = true) -> some View {
        modifier(FolioTouchFeedbackModifier(cornerRadius: cornerRadius, isEnabled: isEnabled))
    }
}

// MARK: - Tactile Touch Effects (Cards & Buttons)

/// Tactile spring scale + subtle highlight veil for Buttons (pills, CTAs, photo grid tiles) without blocking scrolling.
struct FolioTactileButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.96

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .brightness(configuration.isPressed ? 0.045 : 0.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

/// Passive simultaneous UIKit recognizer that detects finger-down coordinate and release/cancel
/// without delaying or cancelling ScrollView scrolling, HorizontalRightPanGesture, or tap gestures.
private struct PassiveTouchTracker: UIGestureRecognizerRepresentable {
    let onTouchBegan: (CGPoint) -> Void
    let onTouchEnded: () -> Void

    final class PassiveRecognizer: UIGestureRecognizer {
        var onTouchBegan: ((CGPoint) -> Void)?
        var onTouchEnded: (() -> Void)?
        private var startPoint: CGPoint = .zero
        private var isTrackingTouch = false

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesBegan(touches, with: event)
            guard let view, let touch = touches.first else { return }
            let pt = touch.location(in: view)
            startPoint = pt
            isTrackingTouch = true
            onTouchBegan?(pt)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesMoved(touches, with: event)
            guard isTrackingTouch, let view, let touch = touches.first else { return }
            let pt = touch.location(in: view)
            // Release press lift smoothly once finger begins a scroll or swipe drag
            if hypot(pt.x - startPoint.x, pt.y - startPoint.y) > 12 {
                isTrackingTouch = false
                onTouchEnded?()
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesEnded(touches, with: event)
            if isTrackingTouch {
                isTrackingTouch = false
                onTouchEnded?()
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesCancelled(touches, with: event)
            if isTrackingTouch {
                isTrackingTouch = false
                onTouchEnded?()
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> PassiveRecognizer {
        let recognizer = PassiveRecognizer()
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = context.coordinator
        recognizer.onTouchBegan = onTouchBegan
        recognizer.onTouchEnded = onTouchEnded
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: PassiveRecognizer, context: Context) {
        recognizer.onTouchBegan = onTouchBegan
        recognizer.onTouchEnded = onTouchEnded
    }
}

private struct FolioTouchFeedbackModifier: ViewModifier {
    let cornerRadius: CGFloat
    let isEnabled: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPressed = false
    @State private var touchPoint: CGPoint = .zero
    @State private var rippleCount = 0
    @State private var rippleProgress: CGFloat = 0
    @State private var rippleOpacity: Double = 0

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        content
            .overlay {
                if isEnabled {
                    GeometryReader { _ in
                        ZStack {
                            // Subtle touch-down luminous wash & specular border glow
                            shape
                                .fill(
                                    RadialGradient(
                                        colors: [
                                            .white.opacity(isPressed ? 0.20 : 0.0),
                                            DesignTokens.primaryMagenta.opacity(isPressed ? 0.10 : 0.0),
                                            .clear
                                        ],
                                        center: .center,
                                        startRadius: 8,
                                        endRadius: 140
                                    )
                                )
                                .opacity(isPressed ? 1 : 0)

                            // Expanding glass ripple centered at exact touch location
                            if rippleOpacity > 0.005 && !reduceMotion {
                                ZStack {
                                    Circle()
                                        .fill(
                                            RadialGradient(
                                                colors: [
                                                    .white.opacity(0.32),
                                                    DesignTokens.primaryAmber.opacity(0.14),
                                                    .clear
                                                ],
                                                center: .center,
                                                startRadius: 2,
                                                endRadius: 84
                                            )
                                        )
                                        .frame(width: 28 + 148 * rippleProgress, height: 28 + 148 * rippleProgress)

                                    Circle()
                                        .strokeBorder(
                                            LinearGradient(
                                                colors: [.white.opacity(0.75), DesignTokens.primaryMagenta.opacity(0.45)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            ),
                                            lineWidth: 1.5
                                        )
                                        .frame(width: 20 + 132 * rippleProgress, height: 20 + 132 * rippleProgress)
                                }
                                .position(touchPoint)
                                .opacity(rippleOpacity)
                            }

                            if isPressed {
                                shape
                                    .strokeBorder(.white.opacity(0.42), lineWidth: 1.1)
                            }
                        }
                    }
                    .clipShape(shape)
                    .allowsHitTesting(false)
                }
            }
            .scaleEffect(isEnabled && isPressed && !reduceMotion ? 0.964 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.72), value: isPressed)
            .gesture(
                PassiveTouchTracker(
                    onTouchBegan: { point in
                        guard isEnabled else { return }
                        touchPoint = point
                        isPressed = true
                        HapticsEngine.shared.touchDown()
                        triggerRipple()
                    },
                    onTouchEnded: {
                        isPressed = false
                    }
                )
            )
    }

    private func triggerRipple() {
        guard !reduceMotion else { return }
        rippleCount += 1
        let currentID = rippleCount
        rippleProgress = 0
        rippleOpacity = 0.85
        withAnimation(.easeOut(duration: 0.46)) {
            rippleProgress = 1.0
            rippleOpacity = 0.0
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(480))
            if rippleCount == currentID {
                rippleProgress = 0
                rippleOpacity = 0
            }
        }
    }
}

/// Minimal loading screen matching the primary Image 1 theme: clean frosted emblem, progress bar, and calm message.
struct WheelLoadingStageView: View {
    let title: String
    let message: String
    var accentColor: Color = DesignTokens.primaryMagenta
    var progress: Double? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            DesignTokens.primaryThemeBackground(dimmedForContrast: 0.10)

            VStack(spacing: 24) {
                glassEmblem

                VStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .tracking(-0.3)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)

                    Text(message)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .multilineTextAlignment(.center)
                }

                progressTrack
                    .frame(width: 224)
            }
            .padding(.horizontal, 32)
        }
    }

    @ViewBuilder
    private var glassEmblem: some View {
        if reduceMotion {
            emblemLayers(phase: 0)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                emblemLayers(phase: context.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func emblemLayers(phase t: TimeInterval) -> some View {
        let sway = reduceMotion ? 0.0 : sin(t * 1.8)
        let floatY = reduceMotion ? 0.0 : cos(t * 2.1) * 3.0

        return ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.white.opacity(0.14))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(.white.opacity(0.26), lineWidth: 0.85)
                }
                .frame(width: 78, height: 96)
                .rotationEffect(.degrees(10 - sway * 1.8))
                .offset(x: 18, y: 2 + floatY * 0.5)

            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.white.opacity(0.12))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(.white.opacity(0.26), lineWidth: 0.85)
                }
                .frame(width: 78, height: 96)
                .rotationEffect(.degrees(-9 + sway * 1.8))
                .offset(x: -18, y: 2 - floatY * 0.5)

            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.white.opacity(0.20))
                .background(.ultraThinMaterial.opacity(0.45), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(.white.opacity(0.40), lineWidth: 1)
                }
                .overlay {
                    Image(systemName: "photo.stack.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 84, height: 102)
                .offset(y: floatY)
                .shadow(color: .black.opacity(0.24), radius: 18, y: 8)
        }
        .frame(height: 118)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var progressTrack: some View {
        if let progress {
            let clamped = min(1.0, max(0.06, progress))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.22))
                        .overlay {
                            Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 0.6)
                        }

                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.white, .white.opacity(0.92)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(12, geo.size.width * clamped))
                        .shadow(color: .white.opacity(0.45), radius: 6)
                        .animation(.easeOut(duration: 0.25), value: clamped)
                }
            }
            .frame(height: 6)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let t = reduceMotion ? 0.35 : (context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.55) / 1.55)
                let eased = 0.5 - 0.5 * cos(t * .pi * 2.0)

                GeometryReader { geo in
                    let pillWidth = geo.size.width * 0.38
                    let travel = max(0, geo.size.width - pillWidth)

                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(.white.opacity(0.22))
                            .overlay {
                                Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 0.6)
                            }

                        Capsule()
                            .fill(.white)
                            .frame(width: pillWidth)
                            .offset(x: travel * eased)
                            .shadow(color: .white.opacity(0.45), radius: 6)
                    }
                }
                .frame(height: 6)
            }
        }
    }
}
