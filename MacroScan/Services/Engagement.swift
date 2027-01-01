import Foundation
import UserNotifications

// The classifier returns a closed category, never the note, a substring or a hash.
// A note may concern several things. Count its most specific recognizable intent once.
enum EditIntent: String, CaseIterable {
    case portion, count, brand, swap, prep, sauce, oil, sweetener, milk, crust, side, add, remove, other

    private static let patterns: [(EditIntent, NSRegularExpression)] = [
        (.crust, #"\b(crusts?|pizza edge|borde|bordes|croute|pizzarand|cornicione|crosta)\b|ピザの耳|饼边|餅邊|크러스트"#),
        (.sauce, #"\b(sauces?|dressing|dip|ranch|mayo(nnaise)?|ketchup|vinaigrette|salsa|aderezo|molho|sosse|soße|sos)\b|ソース|ドレッシング|酱|醬|소스|صلصة"#),
        (.oil, #"\b(oils?|butter|ghee|cooking spray|aceite|mantequilla|azeite|manteiga|huile|beurre|ol|olio|burro|масло)\b|油|バター|버터|기름|زيت|तेल"#),
        (.milk, #"\b(milk|latte|cream|creamer|dairy|leche|lait|milch|leite|melk|молоко)\b|ミルク|牛乳|牛奶|豆乳|우유|حليب|दूध"#),
        (.sweetener, #"\b(sugar|syrup|sweetened|unsweetened|diet|sweetener|honey|azucar|sirop|sucre|zucker|acucar|zucchero|сахар)\b|糖|시럽|설탕|سكر|चीनी"#),
        (.brand, #"\b(brand|restaurant|marca|marque|marke|marchio|бренд)\b|ブランド|牌子|品牌|브랜드"#),
        (.prep, #"\b(baked|grilled|fried|air ?fried|roasted|boiled|steamed|cooked|raw|bake|frito|asado|crudo|cocido|horno|grille|cuit|gebraten|gekocht|assado|fritto)\b|焼|揚げ|蒸|煎|炸|구운|튀긴|مشوي"#),
        (.swap, #"\b(instead|swap(ped)?|substitute[ds]?|replaced|rather than|en vez|en lugar|au lieu|statt|em vez|al posto|вместо)\b|代わり|替换|換成|대신|بدل"#),
        (.portion, #"\b(half|quarter|third|portion|serving|smaller|bigger|larger|less|more|size|mitad|cuarto|demi|moitie|halfte|meia|metade|meta|половина)\b|[¼½¾%]|半|份|절반|نصف|आधा|\d\s*(g|kg|oz|lb|ml|grams?)\b"#),
        (.count, #"\b(one|two|three|four|double|single|twice|dos|tres|deux|zwei|duas|два)\b|\d"#),
        (.remove, #"\b(no|without|didn.t|left|skipped|removed?|omit(ted)?|sin|quite|sans|ohne|sem|senza|без)\b|抜き|抜いた|なし|没吃|不要|빼|بدون|बिना"#),
        (.add, #"\b(add(ed)?|extra|included|missing|forgot|plus|also|agregue|anadi|ajoute|acrescentei|aggiunto|добавил)\b|追加|加了|추가|اضفت"#),
        (.side, #"\b(side|shared|split|fries|chips|garniture|guarnicion|beilage)\b|付け合わせ|配菜|사이드"#)
    ].map { ($0, try! NSRegularExpression(pattern: $1)) }

    static func classify(_ text: String) -> Self {
        let s = String(text.prefix(400)).folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
                                                locale: Locale(identifier: "en_US_POSIX"))
        let range = NSRange(s.startIndex..., in: s)
        return patterns.first { $0.1.firstMatch(in: s, range: range) != nil }?.0 ?? .other
    }
}

struct EditMeasurement {
    let suggestions: [(rank: Int, intent: EditIntent)]
    let typed: EditIntent?
    let adjustedPortion: Bool

    init(questions: [String], selected: Set<String>, note: String, adjustedPortion: Bool) {
        suggestions = questions.prefix(2).enumerated().compactMap { index, text in
            selected.contains(text) ? (index + 1, .classify(text)) : nil
        }
        typed = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .classify(note)
        self.adjustedPortion = adjustedPortion
    }
}

enum ScanSource: String, Codable { case camera, gallery, barcode, circle, typed, edit, photo }

// Only fixed names and bounded counts.
@MainActor
enum LocalMetrics {
    enum Event: String {
        case editorOpened, editorPreview, editorSaved, editorEmpty, editBlocked, editCancelled, editFailed
        case suggestionsReady, suggestionsWait, suggestionsSlow, galleryDecodeFailed
        case launch, onboardingComplete, camera, gallery, typed, circle, barcode
        case scanStarted, scanFailed, scanSucceeded, previewDiscarded, mealSaved, corrected, deleted
        case weightSaved, history, paywall, purchaseStarted, purchased, purchaseCancelled, purchasePending
        case purchaseFailed, restoreStarted, restored, restoreEmpty, restoreFailed, reviewRequested
        case remindersScheduled, reminderError
    }

    enum SuggestionStage: String { case shown, selected, removed, submitted, applied }
    enum OfferStage: String { case shown, closed, started, verified, cancelled, failed, pending }
    enum ScanStage: String { case started, succeeded, failed, cancelled, blocked }

    static func suggestion(_ stage: SuggestionStage, rank: Int, intent: EditIntent) {
        guard (1...2).contains(rank) else { return }
        count("suggestion.\(stage.rawValue).\(rank).\(intent.rawValue)")
    }

    static func edit(_ measurement: EditMeasurement, applied: Bool) {
        let stage = applied ? "applied" : "submitted"
        let flags = [!measurement.suggestions.isEmpty, measurement.typed != nil, measurement.adjustedPortion]
        let method = flags.filter { $0 }.count > 1 ? "combined" : flags[0] ? "suggestion" : flags[1] ? "typed" : "portion"
        count("edit.\(stage).\(method)")
        for choice in measurement.suggestions {
            suggestion(applied ? .applied : .submitted, rank: choice.rank, intent: choice.intent)
        }
        if let intent = measurement.typed {
            count("note.\(stage).\(intent.rawValue)")
            if applied {
                count("note.\(measurement.suggestions.isEmpty ? "alone" : "alongside").\(intent.rawValue)")
            }
        }
    }

    static func offer(_ stage: OfferStage, placement: String, yearly: Bool? = nil) {
        guard placement != "testflight" else { return }
        let surface: String
        switch placement {
        case "feature-showcase", "mode-limit", "mode-menu": surface = "feature"
        case "first-meal": surface = "firstMeal"
        case "last-scan", "no-scans-fortune": surface = "scanLimit"
        case "onboarding": surface = "onboarding"
        default: surface = "other"
        }
        let plan = yearly.map { $0 ? ".annual" : ".monthly" } ?? ""
        count("offer.\(surface).\(stage.rawValue)" + plan)
    }

    static func scan(_ stage: ScanStage, source: ScanSource, mode: ScanMode, elapsed: TimeInterval? = nil) {
        count("scan.\(source.rawValue).\(mode.rawValue).\(stage.rawValue)")
        if let elapsed, stage == .succeeded {
            let bucket = elapsed < 3 ? "under3" : elapsed < 6 ? "under6" : elapsed < 10 ? "under10" :
                elapsed < 20 ? "under20" : "longer"
            count("speed.\(mode.rawValue).\(bucket)")
        }
    }

    static func portion(scale: Double, countBased: Bool) {
        let bucket = scale == 1 ? "reset" : countBased ? "pieces" : scale == 0.25 ? "quarter" :
            scale == 0.5 ? "half" : "threeQuarters"
        count("portion." + bucket)
    }

    private static let key = "ms_local_counts"
    static func record(_ event: Event) { count(event.rawValue) }
    static func visit(_ tab: AppTab) { count("tab." + tab.rawValue) }
    static func reach(_ step: OnboardingStep, paused: Bool = false) {
        count((paused ? "paused." : "reached.") + step.rawValue, once: !paused)
    }
    static func reset() {
        UsageSharing.reset()
        UserDefaults.standard.removeObject(forKey: key)
    }

    private static func count(_ name: String, once: Bool = false) {
        var values = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        let old = values[name, default: 0]
        guard old < (once ? 1 : 65535) else { return }
        values[name] = old + 1
        UserDefaults.standard.set(values, forKey: key)
        UsageSharing.record(name)
    }
}

/// An upload contains counts for a build, not an event history. A fresh random ID
/// belongs to exactly one immutable retry batch and is never used for another.
struct UsageBatch: Codable, Equatable, Sendable {
    let batch: String
    let build: Int
    let channel: String
    let counts: [String: Int]
}

struct UsageOutbox: Codable {
    private(set) var pending: [String: Int] = [:]
    private(set) var retry: UsageBatch?
    private var created: TimeInterval = 0
    private var retrySince: TimeInterval = 0
    private var nextAttempt: TimeInterval = 0
    private var build = 0
    private var channel = ""

    mutating func add(_ key: String, build: Int, channel: String, now: TimeInterval) {
        if self.build != build || self.channel != channel {
            self = UsageOutbox()
            self.build = build
            self.channel = channel
        }
        if pending.isEmpty || now - created >= 172800 || now < created {
            pending = [:]
            created = now
        }
        pending[key] = min(255, pending[key, default: 0] + 1)
    }

    mutating func take(at now: TimeInterval) -> UsageBatch? {
        if now < retrySince || now - retrySince >= 172800 { retry = nil }
        if now < created || now - created >= 172800 { pending = [:] }
        guard now >= nextAttempt || nextAttempt - now > 3600 else { return nil }
        if let retry { return retry }
        guard !pending.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for key in pending.keys.sorted().prefix(80) { counts[key] = pending.removeValue(forKey: key) }
        retry = UsageBatch(batch: UUID().uuidString.lowercased(), build: build, channel: channel, counts: counts)
        retrySince = now
        return retry
    }

    mutating func finish(_ batch: UsageBatch, status: Int, at now: TimeInterval) {
        guard retry == batch else { return }
        if [204, 400, 413].contains(status) {
            retry = nil
        }
        nextAttempt = status == 429 ? now + 3600 : 0
    }
}

// A single tap sends one bounded snapshot. No background sends or standing permission.
@MainActor
enum UsageSharing {
    private static let queueKey = "ms_usage_outbox_v1"
    private static var outbox: UsageOutbox = {
        guard let data = UserDefaults.standard.data(forKey: queueKey),
              let stored = try? JSONDecoder().decode(UsageOutbox.self, from: data) else { return UsageOutbox() }
        return stored
    }()
    private static var upload: Task<Int, Never>?
    private static let build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    private static let channel = AppReview.isTestFlight ? "beta" : "release"
    private static var now: TimeInterval { Date().timeIntervalSince1970 }
    static func reset() {
        upload?.cancel()
        upload = nil
        outbox = UsageOutbox()
        UserDefaults.standard.removeObject(forKey: queueKey)
    }

    private static func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(outbox), forKey: queueKey)
    }

    fileprivate static func record(_ name: String) {
        guard (1...9999).contains(build) else { return }
        outbox.add(name, build: build, channel: channel, now: now)
        persist()
    }

    static func send() async -> Bool {
        guard upload == nil, let batch = outbox.take(at: now) else { return false }
        persist()
        let task = Task { await MacroScanAPI.shared.submitUsage(batch) }
        upload = task
        let status = await task.value
        guard !task.isCancelled, upload == task else { return false }
        upload = nil
        outbox.finish(batch, status: status, at: now)
        persist()
        return status == 204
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
    // Every journal writes to the same notification identifiers. A reset in
    // a newly opened journal must also supersede the old journal's last add.
    private static var work: Task<Void, Never>?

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
        let previous = Self.work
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
        Self.work = task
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
