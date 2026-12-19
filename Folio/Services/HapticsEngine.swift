import Foundation
import UIKit

/// Pure rate-limiting & debounce gate for wheel crossing haptics (unit-testable).
struct HapticDebounceGate: Sendable {
    let minInterval: TimeInterval
    let maxItemsPerSecond: Double

    private(set) var lastFireTime: TimeInterval = -.infinity
    private(set) var recentTickTimes: [TimeInterval] = []

    init(minInterval: TimeInterval = 0.035, maxItemsPerSecond: Double = 25.0) {
        self.minInterval = minInterval
        self.maxItemsPerSecond = maxItemsPerSecond
    }

    mutating func shouldFire(at now: TimeInterval) -> Bool {
        // Keep a 250ms rolling window to estimate crossing speed in items/sec.
        recentTickTimes.removeAll { now - $0 > 0.25 }
        recentTickTimes.append(now)

        let rate = Double(recentTickTimes.count) / 0.25
        if rate > maxItemsPerSecond {
            return false
        }
        guard now - lastFireTime >= minInterval else {
            return false
        }
        lastFireTime = now
        return true
    }

    mutating func reset() {
        lastFireTime = -.infinity
        recentTickTimes.removeAll()
    }
}

/// Centralized tactile engine. Pre-warms generators and respects user Settings and Low Power Mode.
@MainActor
final class HapticsEngine {
    static let shared = HapticsEngine()

    private let selectionGenerator = UISelectionFeedbackGenerator()
    private let softGenerator = UIImpactFeedbackGenerator(style: .soft)
    private let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private let rigidGenerator = UIImpactFeedbackGenerator(style: .rigid)

    private var gate = HapticDebounceGate()

    private var isEnabled: Bool {
        let userPref = UserDefaults.standard.object(forKey: "hapticsEnabled") as? Bool ?? true
        return userPref && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    private init() {}

    func prepare() {
        guard isEnabled else { return }
        selectionGenerator.prepare()
        softGenerator.prepare()
        lightGenerator.prepare()
        mediumGenerator.prepare()
        rigidGenerator.prepare()
    }

    func resetWheelStream() {
        gate.reset()
        prepare()
    }

    func selectionTick() {
        guard isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard gate.shouldFire(at: now) else { return }
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    func selectionForce() {
        guard isEnabled else { return }
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
    }

    func settleThud() {
        guard isEnabled else { return }
        softGenerator.impactOccurred(intensity: 0.7)
        softGenerator.prepare()
    }

    func tapOpen() {
        guard isEnabled else { return }
        lightGenerator.impactOccurred()
        lightGenerator.prepare()
    }

    func touchDown() {
        guard isEnabled else { return }
        softGenerator.impactOccurred(intensity: 0.42)
        softGenerator.prepare()
    }

    func bookOpenStart() {
        guard isEnabled else { return }
        mediumGenerator.impactOccurred()
        mediumGenerator.prepare()
    }

    func bookOpenEnd() {
        guard isEnabled else { return }
        softGenerator.impactOccurred(intensity: 0.85)
        softGenerator.prepare()
    }

    func pageFlipMid() {
        guard isEnabled else { return }
        mediumGenerator.impactOccurred(intensity: 0.78)
        mediumGenerator.prepare()
    }

    func pageFlipLand() {
        guard isEnabled else { return }
        softGenerator.impactOccurred(intensity: 0.25)
        softGenerator.prepare()
    }

    func sortToggle() {
        guard isEnabled else { return }
        rigidGenerator.impactOccurred(intensity: 0.8)
        rigidGenerator.prepare()
    }

    func deleteFeedback() {
        guard isEnabled else { return }
        mediumGenerator.impactOccurred()
        mediumGenerator.prepare()
    }
}
