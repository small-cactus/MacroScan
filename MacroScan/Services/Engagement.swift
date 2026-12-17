import Foundation
import UserNotifications

// Only fixed event names and bounded counts. No event stream, identifiers, payloads or upload.
@MainActor
enum LocalMetrics {
    enum Event: String {
        case launch, onboardingComplete, camera, gallery, typed, circle, barcode
        case scanStarted, scanFailed, scanSucceeded, previewDiscarded, mealSaved, corrected, deleted
        case weightSaved, history, paywall, purchaseStarted, purchased, purchaseCancelled, purchasePending
        case purchaseFailed, restoreStarted, restored, restoreEmpty, restoreFailed, reviewRequested
        case remindersScheduled, reminderError
    }

    private static let key = "ms_local_counts"
    static func record(_ event: Event) { count(event.rawValue) }
    static func visit(_ tab: AppTab) { count("tab." + tab.rawValue) }
    static func reach(_ step: OnboardingStep, paused: Bool = false) {
        count((paused ? "paused." : "reached.") + step.rawValue, once: !paused)
    }
    static func reset() { UserDefaults.standard.removeObject(forKey: key) }

    private static func count(_ name: String, once: Bool = false) {
        var values = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        let old = values[name, default: 0]
        guard old < (once ? 1 : 65535) else { return }
        values[name] = old + 1
        UserDefaults.standard.set(values, forKey: key)
    }
}

enum ReviewTiming {
    static func qualifies(mealCount: Int, days: Int, version: String, previous: String?,
                          lastRequest: Double, now: Double) -> Bool {
        mealCount >= 5 && days >= 3 && previous != version && now - lastRequest >= 120 * 86400
    }

    static func eligible(_ entries: [MealEntry]) -> Bool {
        let defaults = UserDefaults.standard
        guard entries.count >= 5 else { return false }
        var days = Set<Date>()
        for meal in entries {
            days.insert(Calendar.current.startOfDay(for: meal.parsedDate))
            if days.count >= 3 { break }
        }
        return qualifies(mealCount: entries.count, days: days.count, version: version,
                         previous: defaults.string(forKey: "ms_review_version"),
                         lastRequest: defaults.double(forKey: "ms_review_date"), now: Date().timeIntervalSince1970)
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    static func markRequested() {
        UserDefaults.standard.set(version, forKey: "ms_review_version")
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "ms_review_date")
    }
}

// A short, local sequence. A new log replaces it and a cleared journal cancels it.
@MainActor
final class MealReminders {
    private let center = UNUserNotificationCenter.current()
    private let ids = ["meal.tomorrow", "meal.return"]
    private var work: Task<Void, Never>?

    static func schedule(from now: Date, calendar: Calendar) -> [DateComponents] {
        [1, 3].compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { return nil }
            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.calendar = calendar
            components.timeZone = nil
            components.hour = 19
            components.minute = 0
            return components
        }
    }

    func update(enabled: Bool) {
        let previous = work
        previous?.cancel()
        let center = center, ids = ids
        work = Task {
            // Serialize replacements so a late add cannot undo a deletion.
            await previous?.value
            center.removePendingNotificationRequests(withIdentifiers: ids)
            center.removeDeliveredNotifications(withIdentifiers: ids)
            guard enabled, !Task.isCancelled else { return }
            do {
                let status = await center.notificationSettings().authorizationStatus
                guard !Task.isCancelled else { return }
                switch status {
                case .notDetermined:
                    guard try await center.requestAuthorization(options: [.alert, .provisional]) else { return }
                case .authorized, .provisional, .ephemeral: break
                default: return
                }
                let dates = Self.schedule(from: Date(), calendar: .current)
                for (id, date) in zip(ids, dates) {
                    guard !Task.isCancelled else { return }
                    let content = UNMutableNotificationContent()
                    content.title = "MacroScan"
                    content.body = id == ids[0] ? "Have a moment to log dinner?" : "Ready to log your next meal?"
                    content.interruptionLevel = .passive
                    let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: false)
                    try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
                }
                LocalMetrics.record(.remindersScheduled)
            } catch {
                if !Task.isCancelled { LocalMetrics.record(.reminderError) }
            }
        }
    }
}
