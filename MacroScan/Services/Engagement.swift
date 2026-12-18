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

    // Reserve before calling StoreKit, which can suspend our scene and never
    // reports whether the system actually showed the review sheet.
    @MainActor static func reserveOnboardingRequest(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: "ms_review_date") == nil,
              defaults.object(forKey: "ms_review_version") == nil else { return false }
        markRequested(defaults: defaults)
        return true
    }

    static func markRequested(defaults: UserDefaults = .standard) {
        defaults.set(version, forKey: "ms_review_version")
        defaults.set(Date().timeIntervalSince1970, forKey: "ms_review_date")
    }
}

// One upcoming meal, then a different meal on each of the next two local dates.
// The last saved meal anchors the sequence, so relaunching never extends it.
@MainActor
final class MealReminders {
    enum Meal: String, CaseIterable {
        case breakfast, lunch, dinner

        var id: String { "meal." + rawValue }

        var time: DateComponents {
            switch self {
            case .breakfast: return DateComponents(hour: 8, minute: 0)
            case .lunch: return DateComponents(hour: 12, minute: 30)
            case .dinner: return DateComponents(hour: 18, minute: 30)
            }
        }

        var message: String {
            switch self {
            case .breakfast: return String(localized: "Ready to log breakfast?")
            case .lunch: return String(localized: "Ready to log lunch?")
            case .dinner: return String(localized: "Ready to log dinner?")
            }
        }
    }

    struct Reminder {
        let meal: Meal
        let date: DateComponents
    }

    private let center = UNUserNotificationCenter.current()
    private static let ids = Meal.allCases.map(\.id) + ["meal.tomorrow", "meal.return"]
    private var work: Task<Void, Never>?

    static func schedule(lastMeal: Date, now: Date, calendar: Calendar) -> [Reminder] {
        guard lastMeal <= now else { return [] }
        let quietUntil = lastMeal.addingTimeInterval(3 * 3600)
        let meals = Meal.allCases
        let candidates = meals.indices.compactMap { index -> (index: Int, date: Date)? in
            guard let date = calendar.nextDate(after: quietUntil, matching: meals[index].time,
                                               matchingPolicy: .nextTime) else { return nil }
            return (index, date)
        }
        guard let first = candidates.min(by: { $0.date < $1.date }) else { return [] }
        return meals.indices.compactMap { offset in
            let meal = meals[(first.index + offset) % meals.count]
            guard let day = calendar.date(byAdding: .day, value: offset, to: first.date) else { return nil }
            // A floating local time follows the device. Rebuild on significant clock changes too.
            var date = calendar.dateComponents([.year, .month, .day], from: day)
            date.hour = meal.time.hour
            date.minute = meal.time.minute
            guard let fireDate = calendar.date(from: date), fireDate > now else { return nil }
            return Reminder(meal: meal, date: date)
        }
    }

    @discardableResult
    func update(lastMeal: Date?) -> Task<Void, Never> {
        let previous = work
        previous?.cancel()
        let task = Task { [center] in
            // Serialize replacements so a late add cannot undo a deletion.
            await previous?.value
            guard !Task.isCancelled else { return }
            let plan = lastMeal.map { Self.schedule(lastMeal: $0, now: Date(), calendar: .current) } ?? []
            center.removeDeliveredNotifications(withIdentifiers: Self.ids)
            let active = Set(plan.map { $0.meal.id })
            center.removePendingNotificationRequests(withIdentifiers: Self.ids.filter { !active.contains($0) })
            guard !plan.isEmpty else { return }
            do {
                let status = await center.notificationSettings().authorizationStatus
                guard !Task.isCancelled else { return }
                switch status {
                case .notDetermined:
                    guard try await center.requestAuthorization(options: [.alert, .provisional]) else { return }
                case .authorized, .provisional, .ephemeral: break
                default:
                    center.removePendingNotificationRequests(withIdentifiers: Self.ids)
                    return
                }
                let pending = await center.pendingNotificationRequests()
                var changed = false
                for reminder in plan {
                    guard !Task.isCancelled else { return }
                    let meal = reminder.meal
                    let trigger = UNCalendarNotificationTrigger(dateMatching: reminder.date, repeats: false)
                    guard let fireDate = trigger.nextTriggerDate() else { continue }
                    if pending.contains(where: {
                        $0.identifier == meal.id && $0.content.body == meal.message &&
                        ($0.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() == fireDate
                    }) { continue }

                    let content = UNMutableNotificationContent()
                    content.title = "MacroScan"
                    content.body = meal.message
                    content.interruptionLevel = .passive
                    try await center.add(UNNotificationRequest(identifier: meal.id, content: content, trigger: trigger))
                    changed = true
                }
                if changed && !Task.isCancelled { LocalMetrics.record(.remindersScheduled) }
            } catch {
                if !Task.isCancelled { LocalMetrics.record(.reminderError) }
            }
        }
        work = task
        return task
    }
}
