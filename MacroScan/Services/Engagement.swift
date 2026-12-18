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

enum AppReview {
    // Explicit tap fallback for TestFlight (where StoreKit's in-app requestReview is suppressed).
    static let writeReviewURL = URL(string: "https://apps.apple.com/app/id6848914305?action=write-review")!

    static var isTestFlight: Bool {
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
    }
}

enum ReviewTiming {
    private static let dateKey = "ms_review_date"
    private static let versionKey = "ms_review_version"
    private static let cooldown: TimeInterval = 90 * 86_400

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    static func eligibleForPostScan(
        _ entries: [MealEntry],
        defaults: UserDefaults = .standard,
        now: Date = Date()
    ) -> Bool {
        guard entries.count >= 2 else { return false }
        if defaults.string(forKey: versionKey) == version { return false }
        if let last = defaults.object(forKey: dateKey) as? Double,
           now.timeIntervalSince1970 - last < cooldown {
            return false
        }
        return true
    }

    static func markRequested(defaults: UserDefaults = .standard, now: Date = Date()) {
        defaults.set(version, forKey: versionKey)
        defaults.set(now.timeIntervalSince1970, forKey: dateKey)
    }

    static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: versionKey)
        defaults.removeObject(forKey: dateKey)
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

// The date on the offer is illustrative until StoreKit confirms the actual expiration.
@MainActor
enum TrialReminder {
    private static let identifier = "ms.trial.reminder"
    private static let intentKey = "ms_trial_reminder_product"
    private static var scheduling: Task<Void, Never>?

    static func date(before expiry: Date, calendar: Calendar = .current) -> Date? {
        calendar.date(byAdding: .day, value: -2, to: expiry)
    }

    static func setIntent(_ product: String?) {
        UserDefaults.standard.set(product, forKey: intentKey)
    }

    static func cancel() {
        scheduling?.cancel()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    @discardableResult
    static func deliverIfRequested(product: String, introductory: Bool, expiry: Date) -> Task<Void, Never>? {
        guard UserDefaults.standard.string(forKey: intentKey) == product else { return nil }
        setIntent(nil)
        guard introductory, let fire = date(before: expiry), fire > Date() else { return nil }
        let previous = scheduling
        previous?.cancel()
        scheduling = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            if status == .denied { return }
            if status == .notDetermined {
                guard (try? await center.requestAuthorization(options: [.alert, .provisional])) == true else { return }
            }
            guard !Task.isCancelled else { return }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Your free trial ends in two days")
            content.body = String(localized: "You can manage your MacroScan subscription in Settings.")
            var components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fire)
            components.timeZone = .current
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            try? await center.add(.init(identifier: identifier, content: content, trigger: trigger))
            if Task.isCancelled { center.removePendingNotificationRequests(withIdentifiers: [identifier]) }
        }
        return scheduling
    }
}
