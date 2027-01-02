import CryptoKit
import Foundation
import SwiftUI
import UIKit

@MainActor
final class JournalStore: ObservableObject {
    @Published private(set) var resetGeneration = 0
    @Published var entries: [MealEntry] = []
    @Published var goals: DailyGoals?
    @Published var profile: UserProfile?
    @Published private(set) var avatar: UIImage?
    // One measurement per local calendar day. Unit changes never round stored values.
    @Published private(set) var weights: [String: Double] = [:]
    @Published private(set) var targetWeightKg: Double?
    @Published private(set) var weightUnit: WeightUnit = .preferred()
    @Published var scanMode: ScanMode = .fast
    @Published var previewBeforeLogging: Bool = true
    @Published var circleToScanEnabled: Bool = false
    @Published private(set) var analysisEnabled = true
    @Published var hasEverScanned: Bool = false
    @Published var usage: UsageCounts?
    private let reminders = MealReminders()
    // Every store uses the same journal file. An old instance can still have
    // a snapshot in flight when a new one loads or resets that file.
    private static let diskQueue = DispatchQueue(label: "journal.persistence", qos: .utility)
    @Published var firstMealOfferID: String?
    @Published var scanIntroduction: ScanIntroduction?
    private var usageRevision = 0
    private static let preferenceKey = "ms_home_preparation"

    private var statedPreferences: [CookingHabit.Evidence] {
        guard let stored = defaults.data(forKey: Self.preferenceKey) else { return [] }
        return (try? JSONDecoder().decode([CookingHabit.Evidence].self, from: stored)) ?? []
    }

    var homeDefaults: [String] {
        CookingHabit.resolve(explicit: statedPreferences, meals: entries)
    }

    func remember(_ rules: [CookingHabit.Evidence]) {
        var saved = statedPreferences
        for var rule in rules where rule.recurring {
            rule.recorded = Date()
            saved.removeAll { $0.group == rule.group }
            saved.append(rule)
        }
        storePreferences(saved)
    }

    func forget(_ habit: CookingHabit) {
        let remaining = statedPreferences.filter { $0.group != habit.group }
        var meals = entries
        var changed = false
        for index in meals.indices where meals[index].preparation?.contains(where: { $0.group == habit.group }) == true {
            meals[index].preparation?.removeAll { $0.group == habit.group }
            if meals[index].preparation?.isEmpty == true { meals[index].preparation = nil }
            changed = true
        }
        if changed {
            entries = meals
            saveJournalToDisk()
        }
        // Confirming an older preview must not put a forgotten preference back.
        for index in jobs.indices {
            guard case var .preview(meal) = jobs[index].status,
                  meal.preparation?.contains(where: { $0.group == habit.group }) == true else { continue }
            meal.preparation?.removeAll { $0.group == habit.group }
            if meal.preparation?.isEmpty == true { meal.preparation = nil }
            jobs[index].status = .preview(meal)
        }
        storePreferences(remaining)
    }

    private func storePreferences(_ saved: [CookingHabit.Evidence]) {
        objectWillChange.send()
        if saved.isEmpty {
            defaults.removeObject(forKey: Self.preferenceKey)
        } else {
            defaults.set(try? JSONEncoder().encode(saved), forKey: Self.preferenceKey)
        }
        for question in editQuestions { question.task.cancel() }
        editQuestions.removeAll()
    }

    @Published var jobs: [ScanJob] = [] {
        didSet {
            // Progress events may arrive many times a second. Write only durable transitions.
            guard !jobs.elementsEqual(oldValue, by: {
                $0.id == $1.id && $0.status == $1.status &&
                $0.recoveryInput?.prepared == $1.recoveryInput?.prepared
            }) else { return }
            savePendingMeals()
        }
    }

    private var pendingURL: URL {
        journalFileURL.deletingLastPathComponent().appendingPathComponent("pending-meals-v1.json")
    }

    private var backgrounded = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private func savePendingMeals() {
        let snapshot = jobs
        let file = pendingURL
        Self.diskQueue.async {
            let records = snapshot.compactMap(PendingMeal.init)
            guard !records.isEmpty else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            do {
                var url = file
                let data = try JSONEncoder().encode(records)
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try url.setResourceValues(values)
            } catch {
                // Leave the last atomic snapshot intact. Never log the meal or request.
                NSLog("Could not save the pending meal queue.")
            }
        }
    }

    private func restorePendingMeals() {
        guard analysisEnabled, let data = try? Data(contentsOf: pendingURL),
              let saved = try? JSONDecoder().decode([PendingMeal].self, from: data) else { return }
        let committed = Set(entries.map(\.scanId))
        let previews = Set(saved.compactMap { $0.meal?.scanId }).subtracting(committed)
        jobs = saved.compactMap { record in
            guard !committed.contains(record.id),
                  record.replaces.map(committed.contains) ?? true,
                  record.correcting.map(previews.contains) ?? true else { return nil }
            if let source = record.draft?.reference?.sourceID,
               source != record.correcting && !committed.contains(source) { return nil }
            return record.restore()
        }
    }

    func canRetry(_ id: String) -> Bool {
        guard let job = jobs.first(where: { $0.id == id }), job.recoveryInput != nil,
              case let .failed(_, code) = job.status else { return false }
        return code == nil || code == "busy" || code == "analysis_failed"
    }

    func retryJob(_ id: String, subscription: SubscriptionManager) {
        guard canRetry(id), let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].status = .scanning
        resumePendingMeals(subscription: subscription)
    }

    func resumePendingMeals(subscription: SubscriptionManager) {
        backgrounded = false
        guard analysisEnabled else { return }
        for job in pendingJobs where activeTasks[job.id] == nil {
            guard let input = job.recoveryInput else { continue }
            startJob(job.id, input: input, subscription: subscription, replacesId: job.replacesId)
        }
    }

    func enteredBackground() {
        backgrounded = true
        for index in jobs.indices where jobs[index].status == .scanning {
            jobs[index].holdForReview = true
        }
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish meal review") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
        finishBackgroundWritesIfIdle()
    }

    private func finishBackgroundWritesIfIdle() {
        guard backgroundTask != .invalid, activeTasks.isEmpty else { return }
        Self.diskQueue.async { [weak self] in
            Task { @MainActor in
                guard let self, self.activeTasks.isEmpty else { return }
                self.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func startJob(_ id: String, input: ScanInput, subscription: SubscriptionManager, replacesId: String?) {
        activeTasks[id] = Task {
            await runScanJob(jobId: id, input: input, subscription: subscription, replacesId: replacesId)
        }
    }

    @Published var recentAutoLoggedId: String?
    // Ephemeral, memory-only scan diagnostics for TestFlight Scan Debug Mode.
    // Never persisted to disk or included in journal.json.
    @Published private(set) var debugRecords: [String: ScanDebugRecord] = [:]
    @Published private(set) var debugOrder: [String] = []

    func debugRecord(for id: String) -> ScanDebugRecord? {
        debugRecords[id]
    }

    var latestDebugRecord: ScanDebugRecord? {
        debugOrder.first.flatMap { debugRecords[$0] }
    }

    func storeDebugRecord(_ record: ScanDebugRecord) {
        debugRecords[record.id] = record
        debugOrder.removeAll { $0 == record.id }
        debugOrder.insert(record.id, at: 0)
        if debugOrder.count > 16 {
            let evicted = debugOrder.removeLast()
            debugRecords.removeValue(forKey: evicted)
        }
    }

    func updateDebugTelemetry(
        for id: String,
        saliency12: [Float]? = nil,
        denseCalorieField: PortionNeuralEstimator.DenseCalorieField? = nil,
        saliencyHeatmap: UIImage? = nil,
        realityOverlay: UIImage? = nil
    ) {
        guard var rec = debugRecords[id] else { return }
        if let saliency12 { rec.saliency12 = saliency12 }
        if let denseCalorieField { rec.denseCalorieField = denseCalorieField }
        if let saliencyHeatmap { rec.saliencyHeatmapImage = saliencyHeatmap }
        if let realityOverlay { rec.realityOverlayImage = realityOverlay }
        debugRecords[id] = rec
    }

    func clearDebugRecords() {
        debugRecords.removeAll()
        debugOrder.removeAll()
        DebugCaptureStore.shared.clearAll()
    }
    // Keep a small decoded image ready through the processing, review and history handoff.
    private let thumbnails: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 12
        return cache
    }()

    func thumbnail(for id: String) -> UIImage? {
        thumbnails.object(forKey: id as NSString)
    }

    private var activeTasks: [String: Task<Void, Never>] = [:]
    private let defaults = UserDefaults.standard

    private let journalFileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MacroScan", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("journal.json")
    }()

    init() {
        // Serialize with earlier saves before either migration or the first read.
        // Disk jobs own immutable snapshots and never wait on the main actor.
        Self.diskQueue.sync {}
        migrateFromReactNativeIfNeeded()
        loadState()
        restorePendingMeals()
        defaults.removeObject(forKey: "ms_intro_until")
        defaults.removeObject(forKey: "ms_first_use_day")
        if !entries.isEmpty { defaults.set(true, forKey: "ms_first_meal_logged") }
        refreshMealReminders()
        if let data = defaults.data(forKey: "ms_quota") {
            usage = try? JSONDecoder().decode(UsageCounts.self, from: data)
        }
    }

    // MARK: - Computed Properties

    var isOnboarded: Bool {
        guard let name = profile?.name.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !name.isEmpty
    }

    var pendingJobs: [ScanJob] {
        jobs.filter { $0.status == .queued || $0.status == .scanning }
    }

    var activePreviewJob: (job: ScanJob, meal: MealEntry)? {
        let suspended = Set(jobs.compactMap(\.correctingPreviewID))
        for job in jobs where !suspended.contains(job.id) {
            if case let .preview(meal) = job.status {
                return (job, meal)
            }
        }
        return nil
    }

    var firstFailedJob: (id: String, message: String, code: String?)? {
        for job in jobs where !job.inlineEdit {
            if case let .failed(msg, code) = job.status {
                return (job.id, msg, code)
            }
        }
        return nil
    }

    var pendingQuestion: ScanJob? {
        guard let first = firstFailedJob, first.code == "clarify" else { return nil }
        return jobs.first { $0.id == first.id && $0.followUp != nil }
    }

    var todayKey: String { AppDateKey.key(for: Date()) }

    var totalsByDay: [String: MacroTotals] {
        var map: [String: MacroTotals] = [:]
        for meal in entries {
            let k = AppDateKey.key(for: meal.parsedDate)
            var t = map[k] ?? MacroTotals()
            t.calories += Double(meal.calories)
            t.proteins += Double(meal.protein)
            t.carbohydrates += Double(meal.carbs)
            t.fats += Double(meal.fat)
            t.fiber += Double(meal.fiber)
            t.sodium += Double(meal.sodium)
            map[k] = t
        }
        return map
    }

    func impact(of meal: MealEntry, preview: Bool) -> MealImpact {
        let day = preview ? todayKey : AppDateKey.key(for: meal.parsedDate)
        // Entries are newest first. Preserve that ordering even when two
        // confirmations have the same timestamp.
        var before = 0, after = 0
        var older = preview
        for entry in entries {
            if entry.scanId == meal.scanId { older = true; continue }
            guard AppDateKey.key(for: entry.parsedDate) == day else { continue }
            if older { before += entry.calories } else { after += entry.calories }
        }
        return MealImpact(goal: goals?.calories ?? 0, before: before, meal: meal.calories, after: after)
    }

    var todayTotals: MacroTotals {
        totalsByDay[todayKey] ?? MacroTotals()
    }

    var todayMeals: [MealEntry] {
        let today = todayKey
        return entries
            .filter { AppDateKey.key(for: $0.parsedDate) == today }
            .sorted { $0.parsedDate > $1.parsedDate }
    }

    var latestTodayMeal: MealEntry? {
        todayMeals.first
    }

    var streak: Int {
        let loggedDays = Set(entries.map { AppDateKey.key(for: $0.parsedDate) })
        let cal = Calendar.current
        var cursor = Date()
        if !loggedDays.contains(AppDateKey.key(for: cursor)) {
            guard let yesterday = cal.date(byAdding: .day, value: -1, to: cursor) else { return 0 }
            cursor = yesterday
        }
        var count = 0
        while loggedDays.contains(AppDateKey.key(for: cursor)) {
            count += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return count
    }

    var isStreakContinuable: Bool {
        let loggedToday = entries.contains { AppDateKey.key(for: $0.parsedDate) == todayKey }
        return !loggedToday && streak > 0
    }

    var weekCompleted: [Bool] {
        let loggedDays = Set(entries.map { AppDateKey.key(for: $0.parsedDate) })
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let offset = AppDateKey.indexInWeek(today, calendar: cal)
        guard let weekStart = cal.date(byAdding: .day, value: -offset, to: today) else {
            return Array(repeating: false, count: 7)
        }
        return (0..<7).map { offset in
            guard let d = cal.date(byAdding: .day, value: offset, to: weekStart) else { return false }
            return loggedDays.contains(AppDateKey.key(for: d))
        }
    }

    var uniqueFoodCount: Int {
        Set(entries.map { $0.productName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }).count
    }

    static func dailyScanLimit(isPlus: Bool) -> Int { isPlus ? 20 : 3 }

    func remainingFreeScans(isUnlimited: Bool, isPlus: Bool) -> Int {
        if isUnlimited { return 999 }
        let todayUTC = AppDateKey.utcDayString()
        let counts = usage?.day == todayUTC ? usage : nil
        let general = Self.dailyScanLimit(isPlus: isPlus) - (counts?.scans ?? 0)
        return scanMode == .fast || isPlus ? max(0, general) : 0
    }

    // MARK: - Persistence & Profile Updates

    // A goal is independent of the dated measurements and the calorie budget.
    func setWeightTarget(_ kilograms: Double?) {
        if let kilograms, !(0.1...1000).contains(kilograms) { return }
        targetWeightKg = kilograms
        defaults.set(kilograms, forKey: "ms_target_weight_kg")
    }

    @discardableResult
    func logWeight(_ value: Double, in unit: WeightUnit, on date: Date) -> Bool {
        let kg = unit.kilograms(value)
        let now = Date()
        guard (0.1...1000).contains(kg), Calendar.current.isDate(date, inSameDayAs: now) else { return false }
        LocalMetrics.record(.weightSaved)
        weights[AppDateKey.key(for: now)] = kg
        weightUnit = unit
        defaults.set(unit.rawValue, forKey: "ms_weight_unit")
        defaults.set(weights, forKey: "ms_weight_kg")
        return true
    }

    func removeWeight(on date: Date) {
        weights.removeValue(forKey: AppDateKey.key(for: date))
        defaults.set(weights, forKey: "ms_weight_kg")
    }

    func setAvatar(_ data: Data?) {
        avatar = data.flatMap { UIImage(data: $0) }
        defaults.set(data, forKey: "ms_avatar")
    }

    func saveProfile(name: String, appleLinked: Bool? = nil) {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let linked = appleLinked ?? profile?.appleLinked ?? defaults.bool(forKey: "ms_requires_apple")
        let next = UserProfile(name: cleaned, appleLinked: linked)
        profile = next
        if let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: "ms_profile")
        }
    }

    func saveGoals(_ newGoals: DailyGoals) {
        goals = newGoals
        if let data = try? JSONEncoder().encode(newGoals) {
            defaults.set(data, forKey: "ms_goals")
        }
    }

    // Keep free and subscribed preferences independent. StoreKit can deliver
    // the same entitlement repeatedly during launch, restore and renewal.
    private var paidScanModes = false
    private var scanModeKey: String { paidScanModes ? "ms_paid_scan_mode" : "ms_scan_mode" }

    func usePaidScanModes(_ paid: Bool) {
        guard paidScanModes != paid else { return }
        paidScanModes = paid
        scanMode = paid ? (defaults.string(forKey: scanModeKey).flatMap(ScanMode.init(rawValue:)) ?? .accurate) : .fast
    }

    func chooseMode(_ mode: ScanMode, subscription: SubscriptionManager, typed: Bool = false) {
        guard subscription.canUse(mode) else {
            subscription.presentPaywall(placement: "mode-menu", typed: typed) { [weak self, weak subscription] purchased in
                guard purchased, let subscription, subscription.canUse(mode) else { return }
                self?.usePaidScanModes(true)
                self?.setScanMode(mode)
            }
            return
        }
        usePaidScanModes(subscription.isPlus || subscription.isUnlimited)
        setScanMode(mode)
    }

    func setScanMode(_ mode: ScanMode) {
        guard mode == .fast || paidScanModes else { return }
        scanMode = mode
        defaults.set(mode.rawValue, forKey: scanModeKey)
    }

    func setPreviewBeforeLogging(_ enabled: Bool) {
        previewBeforeLogging = enabled
        defaults.set(enabled, forKey: "ms_preview_before_logging")
    }

    func setCircleToScan(_ enabled: Bool) {
        circleToScanEnabled = enabled
        defaults.set(enabled, forKey: "ms_circle_to_scan")
    }

    // One request per estimate, shared by preview, details and history. A completed Task
    // retains just its result. Bound memory and never add suggestions to the saved journal.
    private(set) var editQuestions: [(id: String, preferences: [String], task: Task<[MealEditSuggestion]?, Never>)] = []

    private func forgetQuestions(_ id: String) {
        guard let index = editQuestions.firstIndex(where: { $0.id == id }) else { return }
        editQuestions.remove(at: index).task.cancel()
    }

    @discardableResult
    private func prepareQuestions(for meal: MealEntry) -> Task<[MealEditSuggestion]?, Never>? {
        guard analysisEnabled else { return nil }
        let preferences = homeDefaults
        if let cached = editQuestions.first(where: { $0.id == meal.scanId }) {
            if cached.preferences == preferences { return cached.task }
            forgetQuestions(meal.scanId)
        }
        if editQuestions.count >= 12 { editQuestions.removeFirst().task.cancel() }
        let requiresApple = profile?.appleLinked == true
        let task = Task { await MacroScanAPI.shared.editQuestions(for: meal, requiresApple: requiresApple,
                                                                  homeDefaults: preferences) }
        editQuestions.append((meal.scanId, preferences, task))
        return task
    }

    func questions(for meal: MealEntry) async -> [MealEditSuggestion] {
        let prefetched = editQuestions.contains { $0.id == meal.scanId }
        for _ in 0...(prefetched ? 1 : 0) {
            guard !Task.isCancelled, let task = prepareQuestions(for: meal) else { return [] }
            let result = await task.value
            guard analysisEnabled, !Task.isCancelled,
                  editQuestions.contains(where: { $0.id == meal.scanId && $0.task == task && $0.preferences == homeDefaults }) else { return [] }
            if let result { return result }
            forgetQuestions(meal.scanId)
        }
        return []
    }

    func setAnalysisEnabled(_ enabled: Bool) {
        analysisEnabled = enabled
        defaults.set(enabled, forKey: "ms_analysis_enabled")
        if !enabled { cancelAllJobs() }
    }

    func refreshMealReminders() {
        // Entries are sorted newest first. Never treat an invalid migrated timestamp as a new meal.
        reminders.update(lastMeal: entries.first.flatMap { MealEntry.parseISO($0.date) })
    }

    func refreshUsage() {
        guard isOnboarded else { return }
        usageRevision += 1
        let revision = usageRevision
        Task {
            guard let latest = await MacroScanAPI.shared.readUsage(requiresApple: profile?.appleLinked == true),
                  revision == usageRevision, isOnboarded else { return }
            guard pendingJobs.isEmpty else { return }
            storeUsage(latest)
        }
    }

    private func storeUsage(_ value: UsageCounts) {
        usage = value
        defaults.set(try? JSONEncoder().encode(value), forKey: "ms_quota")
    }

    private func completedScan(_ mode: ScanMode, unlimited: Bool) {
        usageRevision += 1
        guard !unlimited else { return }
        let day = AppDateKey.utcDayString()
        var value = usage.flatMap { $0.day == day ? $0 : nil } ?? UsageCounts(day: day)
        value.scans = (value.scans ?? 0) + 1
        if mode == .accurate { value.accurate = (value.accurate ?? 0) + 1 }
        if mode == .ultraAccurate { value.search = (value.search ?? 0) + 1 }
        storeUsage(value)
    }

    func canCircle(_ subscription: SubscriptionManager) -> Bool {
        subscription.isUnlimited || subscription.isPlus
    }

    func exhausted(isUnlimited: Bool, isPlus: Bool) -> Bool {
        !isUnlimited && usage?.day == AppDateKey.utcDayString()
            && (usage?.scans ?? 0) >= Self.dailyScanLimit(isPlus: isPlus)
    }

    // MARK: - Scan Queue & Preview-Before-Eat Engine

    private func originalMeal(_ saved: String?, _ preview: String?) -> MealEntry? {
        if let saved { return entries.first { $0.scanId == saved } }
        if let preview, let job = jobs.first(where: { $0.id == preview }), case .preview(let meal) = job.status {
            return meal
        }
        return nil
    }

    func enqueueMeal(
        _ submitted: ScanInput,
        subscription: SubscriptionManager,
        replacesId: String? = nil,
        correctingPreviewID: String? = nil,
        inlineEditID: String? = nil,
        priorAttemptID: String? = nil,
        guided: Bool = false
    ) {
        var input = submitted
        if let id = correctingPreviewID {
            guard replacesId == nil, let original = jobs.first(where: { $0.id == id }),
                  case .preview = original.status, !jobs.contains(where: { $0.correctingPreviewID == id }) else { return }
        }
        if let id = replacesId {
            guard entries.contains(where: { $0.scanId == id }),
                  !jobs.contains(where: { $0.replacesId == id && $0.status == .scanning }) else { return }
        }
        guard analysisEnabled else {
            guard inlineEditID == nil else { return }
            subscription.alertMessage = String(localized: "Meal analysis is off in Profile → Settings → Privacy & Data.")
            return
        }
        let original = originalMeal(replacesId, correctingPreviewID)
        if input.reference == nil, !input.ignoreHistory, !input.answeredQuestion {
            let text = input.hint ?? (original == nil && input.source == .typed ? input.description : nil)
            if let text {
                let base = original.map { $0.portioned(scale: input.editScale, label: "") }
                let intent = MealIntent.resolve(text, entries: entries, editing: base)
                if case .preference(let rules) = intent, original == nil { remember(rules); return }
                if intent.needsAnswer {
                    let question = original == nil ? String(localized: "What did you eat?") : String(localized: "What was different?")
                    var job = ScanJob(id: inlineEditID ?? UUID().uuidString, label: text,
                                      status: .failed(message: question, code: "clarify"),
                                      replacesId: replacesId, mode: input.mode)
                    job.inlineEdit = inlineEditID != nil
                    job.guided = guided
                    job.source = input.source
                    job.followUp = original == nil ? input : nil
                    jobs.append(job)
                    return
                }
                input.reference = intent.match
            }
        }
        if let reference = input.reference {
            guard (!reference.removing || original != nil),
                  let source = original ?? entries.first(where: { $0.scanId == reference.sourceID }),
                  source.scanId == reference.sourceID else { return }
            let current = original == nil ? source : source.portioned(scale: input.editScale, label: "")
            guard reference.matches(current) else { return }
        }
        func unlock(_ placement: String) {
            // Blocked edits retry the gate after dismissing the editor, so the
            // system can present the subscription sheet without racing it.
            guard inlineEditID == nil else { return }
            offerScan(placement, input: input, subscription: subscription, replacesId: replacesId, correctingPreviewID: correctingPreviewID)
        }
        guard subscription.canUse(input.mode) else {
            unlock("mode-limit")
            return
        }
        let atLimit = exhausted(isUnlimited: subscription.isUnlimited, isPlus: subscription.isPlus)
        if atLimit && (input.selection != "all" || replacesId != nil || correctingPreviewID != nil) {
            unlock("no-scans-fortune")
            return
        }
        if input.selection != "all" && !canCircle(subscription) {
            unlock("feature-showcase")
            return
        }
        if !subscription.isUnlimited {
            let counts = usage?.day == AppDateKey.utcDayString() ? usage : nil
            let used = counts?.scans ?? 0
            if atLimit ? !pendingJobs.isEmpty : used + pendingJobs.count >= Self.dailyScanLimit(isPlus: subscription.isPlus) {
                guard inlineEditID == nil else { return }
                subscription.alertMessage = input.source == .typed ? String(localized: "Analyzing meal") : String(localized: "Your remaining scans are in progress.")
                return
            }
        }
        let jobId = inlineEditID ?? "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(4))"
        if let priorAttemptID { DebugCaptureStore.shared.carryAttempts(from: priorAttemptID, to: jobId) }
        let label = input.reference?.name ?? input.description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? input.hint?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? String(localized: "Meal photo")
        let thumb: UIImage? = input.image ?? input.base64JPEG.flatMap {
            Data(base64Encoded: $0).flatMap(UIImage.init(data:))
        }

        var job = ScanJob(
            id: jobId,
            label: label,
            thumbnail: thumb,
            status: .scanning,
            replacesId: replacesId,
            mode: input.mode,
            originalDescription: input.description,
            originalImageBase64: input.base64JPEG
        )
        job.referenceSource = input.reference?.sourceID
        job.correctingPreviewID = correctingPreviewID
        job.inlineEdit = inlineEditID != nil
        job.source = original?.isTyped == true ? .typed : input.source
        if let photo = input.image, input.base64JPEG == nil, input.reference == nil {
            input.upload = PendingPhoto(photo: photo, detailed: input.mode != .fast)
        }
        job.recoveryInput = input
        let previous = jobs.first { $0.id == correctingPreviewID }
        job.guided = guided || previous?.guided == true
        job.gifted = previous?.gifted == true
        job.edited = previous != nil
        LocalMetrics.scan(.started, source: input.source, mode: input.mode)
        if let edit = input.editMeasurement { LocalMetrics.edit(edit, applied: false) }
        job.record(thumb == nil ? .text : .photo)
        if input.barcode != nil { LocalMetrics.record(.barcode) }
        if input.selection != "all" { LocalMetrics.record(.circle) }
        LocalMetrics.record(.scanStarted)
        jobs.insert(job, at: 0)

        startJob(jobId, input: input, subscription: subscription, replacesId: replacesId)
    }

    @discardableResult
    func changePortion(of original: MealEntry, previewID: String?, scale: Double, label: String) -> Bool {
        guard scale > 0, scale <= 6 else { return false }
        let meal = original.portioned(scale: scale, label: label)
        if let previewID {
            guard let index = jobs.firstIndex(where: { $0.id == previewID }),
                  case let .preview(current) = jobs[index].status, current == original,
                  !jobs.contains(where: { $0.correctingPreviewID == previewID }) else { return false }
            jobs[index].edited = true
            jobs[index].status = .preview(meal)
        } else {
            guard entries.contains(original), !jobs.contains(where: { $0.replacesId == original.scanId }) else { return false }
            commitEntry(meal, replacesId: original.scanId)
        }
        DebugCaptureStore.shared.saveCalculation(PortionChange(changedAtMS: Date().timeIntervalSince1970 * 1000,
            scale: scale, label: label, before: original.nutrients, after: meal.nutrients),
            name: "portion_" + UUID().uuidString + ".json", for: original.scanId)
        return true
    }

    func finishInlineEdit(_ id: String, clarify: ((String) -> Void)? = nil) async -> String? {
        await activeTasks[id]?.value
        guard let job = jobs.first(where: { $0.id == id && $0.inlineEdit }),
              case let .failed(message, code) = job.status else { return nil }
        if code == "clarify" { clarify?(message) }
        cancelJob(id: id)
        return message
    }

    private func offerScan(_ placement: String, input: ScanInput, subscription: SubscriptionManager,
                           replacesId: String?, correctingPreviewID: String?) {
        let generation = resetGeneration
        let photo = input.image ?? input.base64JPEG.flatMap { Data(base64Encoded: $0).flatMap(UIImage.init(data:)) }
        subscription.presentPaywall(placement: placement, image: photo, typed: originalMeal(replacesId, correctingPreviewID)?.isTyped ?? (input.source == .typed), hasPendingMeal: true) {
            [weak self, weak subscription] purchased in
            guard purchased, let self, let subscription, subscription.isUnlimited,
                  self.resetGeneration == generation, self.analysisEnabled else { return }
            self.enqueueMeal(input, subscription: subscription, replacesId: replacesId, correctingPreviewID: correctingPreviewID)
        }
    }

    private func lockResult(_ id: String, input: ScanInput, subscription: SubscriptionManager) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        let job = jobs.remove(at: index)
        DebugCaptureStore.shared.removeCapture(for: id)
        LocalMetrics.scan(.blocked, source: input.source, mode: input.mode)
        let placement = exhausted(isUnlimited: false, isPlus: subscription.isPlus) ? "no-scans-fortune"
            : input.selection == "all" ? "mode-limit" : "feature-showcase"
        offerScan(placement, input: input, subscription: subscription, replacesId: job.replacesId,
                  correctingPreviewID: job.correctingPreviewID)
    }

    private func runScanJob(jobId: String, input: ScanInput, subscription: SubscriptionManager, replacesId: String?) async {
        defer {
            activeTasks[jobId] = nil
            finishBackgroundWritesIfIdle()
        }
        guard let initialJob = jobs.first(where: { $0.id == jobId }) else { return }
        let timeline = ScanTimeline()
        let tutorial = initialJob.guided && !initialJob.edited
        let start = Date()
        let detailed = input.mode != .fast
        let editingID = jobs.first(where: { $0.id == jobId })?.correctingPreviewID
        let original = originalMeal(replacesId, editingID)
        if (replacesId != nil || editingID != nil) && original == nil {
            cancelJob(id: jobId)
            return
        }
        let repeating = input.reference != nil

        // Check the result before uploading a photo when the cached allowance is spent.
        // A day rollover or a stale count can still allow this exact request through.
        if !input.prepared && exhausted(isUnlimited: subscription.isUnlimited, isPlus: subscription.isPlus) {
            let latest = await MacroScanAPI.shared.readUsage(requiresApple: profile?.appleLinked == true)
            guard !Task.isCancelled, jobs.contains(where: { $0.id == jobId }) else { return }
            if let latest, latest.day == AppDateKey.utcDayString() { storeUsage(latest) }
            if exhausted(isUnlimited: subscription.isUnlimited, isPlus: subscription.isPlus) {
                lockResult(jobId, input: input, subscription: subscription)
                return
            }
        }

        // Run JPEG compression, 3D camera evidence extraction, recent-scan coherence, and on-device
        // MacroNet/CalorieMap CoreML inference IN PARALLEL (zero sequential pre-upload waterfall!).
        // Server uses Cloudflare Images for dynamic crops, so redundant 4-quadrant tile uploads are skipped
        // (~8-10x smaller upload payload on slow cellular/Wi-Fi with zero vision quality loss!).
        let captureDebug = subscription.scanDebugEnabled
        let needsPhotoEvidence = !input.prepared && input.image != nil && !repeating && replacesId == nil &&
            input.selection == "all" && input.hint == nil && input.description == nil && input.barcode == nil

        async let preparedBase64Task: String? = Task.detached(priority: .userInitiated) {
            timeline.mark("jpeg.start")
            defer { timeline.mark("jpeg.end") }
            if repeating { return original?.imageUri }
            if let raw = input.base64JPEG, !raw.isEmpty { return raw }
            return input.upload?.jpeg()
        }.value

        async let camEvidenceTask: CameraSample.Evidence? = {
            guard needsPhotoEvidence, input.base64JPEG == nil,
                  let measurement = input.measurement, let photo = input.image else { return nil }
            let aspect = Double(photo.size.width / max(1, photo.size.height))
            return await Task.detached(priority: .userInitiated) {
                timeline.mark("geometry.start")
                defer { timeline.mark("geometry.end") }
                return measurement.scanEvidence(aspect: aspect, detailed: detailed)
            }.value
        }()

        async let matchTask: (vector: [Float]?, match: RecentScanContext?) = {
            guard needsPhotoEvidence, let photo = input.image else { return (nil, nil) }
            timeline.mark("matching.start")
            defer { timeline.mark("matching.end") }
            return await RecentScanCoherence.shared.extractAndMatch(image: photo)
        }()

        async let neuralTask: PortionNeuralEstimator.Estimate? = {
            guard needsPhotoEvidence, let photo = input.image else { return nil }
            let sampleForNeural = input.base64JPEG == nil ? input.measurement : nil
            return await PortionNeuralEstimator.shared.estimateWithTrace(image: photo, sample: sampleForNeural, timeline: timeline)
        }()

        let preparedBase64 = await preparedBase64Task
        if Task.isCancelled { return }
        if !repeating && (input.image != nil || input.base64JPEG != nil) && preparedBase64 == nil {
            updateJob(jobId, status: .failed(message: String(localized: "Could not read this photo. Please choose another."), code: nil))
            return
        }
        if !detailed, let index = jobs.firstIndex(where: { $0.id == jobId }) {
            jobs[index].record(input.barcode != nil ? .barcode : preparedBase64 == nil ? .analyze : .inspect)
        }

        var evidence = input.prepared ? input.preparedEvidence : (preparedBase64 != nil ? await camEvidenceTask : nil)
        let tiles: [String]? = nil
        let matchResult = await matchTask
        let deviceEstimate = preparedBase64 != nil ? await neuralTask : nil
        let neuralPrior = deviceEstimate?.prior
        if Task.isCancelled { return }

        let transaction = subscription.jwsToken
        let betaProof = subscription.betaScanProof
        let unlimitedAtRequest = subscription.isUnlimited
        let requiresApple = profile?.appleLinked == true
        let preferences = homeDefaults

        let coherenceFeatureVector: [Float]? = matchResult.vector
        let recentScanContext: RecentScanContext? = input.prepared ? input.preparedContext : matchResult.match
        if let neuralPrior {
            if var existing = evidence {
                existing.neuralPrior = neuralPrior
                evidence = existing
            } else {
                evidence = CameraSample.Evidence(
                    optics: CameraSample.Optics(),
                    depth: nil,
                    layers: nil,
                    highResVolume: nil,
                    neuralPrior: neuralPrior
                )
            }
        }
        let cameraEvidence = evidence
        guard !Task.isCancelled, let index = jobs.firstIndex(where: { $0.id == jobId }) else { return }
        let archive = DebugCaptureStore.shared
        let captureSource = input.measurement ?? input.archiveOnly
        let pixels = input.image?.cgImage.map { [$0.width, $0.height] }
        timeline.mark("prepared")
        if !input.prepared {
            // Queue on the same serial writer as deletion before the request
            // can suspend or the recovery draft can drop the original buffers.
            if let capture = captureSource?.rawDebugCapture {
                archive.save(capture, for: jobId)
            } else if let frame = captureSource?.arArchive {
                archive.saveFrame(frame, for: jobId)
            }
            archive.saveTensors(timeline.drainMaps(), for: jobId)
            archive.saveCalculation(ScanDeviceInput(startedAtMS: timeline.startedAtMS, timeline: timeline.events,
                inputPixels: pixels, depthOrigin: captureSource?.captureOrigin.rawValue,
                depthNote: captureSource?.depthDiagnosticNote, camera: cameraEvidence, deviceModels: deviceEstimate,
                rejectedPasses: deviceEstimate == nil ? timeline.rejectedPasses : nil, recentMatch: recentScanContext), name: "input.json", for: jobId)

            var draft = input
            draft.prepared = true
            draft.preparedEvidence = cameraEvidence
            draft.preparedContext = recentScanContext
            draft.base64JPEG = preparedBase64
            draft.upload = nil
            draft.image = nil
            draft.measurement = nil
            draft.archiveOnly = nil
            draft.parallaxImage = nil
            jobs[index].recoveryInput = draft
            // A relaunch must send the identical JPEG and reservation token, even if
            // cellular conditions changed between the two attempts.
            await withCheckedContinuation { done in Self.diskQueue.async { done.resume() } }
            guard !Task.isCancelled, jobs.contains(where: { $0.id == jobId }) else { return }
        }

        var received: ScanAPIResponse?
        var failureReceipt: ScanValue?
        defer {
            // Preserve interrupted and clarified attempts across retries. Never
            // resurrect a canceled job or retain an HTTP error body.
            if !Task.isCancelled, let job = jobs.first(where: { $0.id == jobId }) {
                let outcome: String? = switch job.status {
                case .failed(_, let code): code ?? "request_failed"
                case .scanning, .queued: "interrupted"
                case .preview, .done: nil
                }
                if let outcome {
                    timeline.mark("attempt.end")
                    let attempt = IncompleteScanAttempt(startedAtMS: timeline.startedAtMS, timeline: timeline.events,
                        mode: input.mode, source: initialJob.source, selection: input.selection, description: input.description,
                        correction: input.hint, barcode: input.barcode, outcome: outcome, question: received?.question,
                        server: received?.scanReceipt ?? failureReceipt, serverFood: received?.food)
                    archive.saveCalculation(attempt, name: "attempt_" + UUID().uuidString + ".json", for: jobId)
                }
            }
        }
        do {
            // Launch the scan request immediately; thumbnail decoding and debug record capture
            // run concurrently while the network request is in flight (zero pre-request blocking!).
            timeline.mark("request.start")
            async let response = MacroScanAPI.shared.scanMeal(
                base64Image: repeating ? nil : preparedBase64,
                tiles: tiles,
                cameraEvidence: cameraEvidence,
                recentScan: recentScanContext,
                reference: input.reference,
                homeDefaults: preferences,
                description: repeating ? nil : input.description,
                hint: repeating ? nil : input.hint,
                barcode: repeating ? nil : input.barcode,
                selection: repeating ? "all" : input.selection,
                mode: input.mode,
                transactionJWS: transaction,
                betaProof: betaProof,
                requiresApple: requiresApple,
                includeDepthDebug: captureDebug,
                requestID: initialJob.requestID, tutorial: tutorial
            ) { [weak self] update in
                guard !Task.isCancelled, let self,
                      let index = self.jobs.firstIndex(where: { $0.id == jobId }) else { return }
                switch update {
                case .stage(let stage): timeline.mark("progress." + stage.rawValue)
                case .title: timeline.mark("progress.title")
                }
                self.jobs[index].receive(update)
            }
            if captureDebug {
                let host = MacroScanAPI.currentEndpointHost
                let debugRecord = await Task.detached(priority: .utility) {
                    return ScanDebugPayloadFormatter.buildRecord(
                        id: jobId,
                        input: input,
                        preparedBase64: preparedBase64,
                        tiles: tiles,
                        cameraEvidence: cameraEvidence,
                        recentScan: recentScanContext,
                        homeDefaults: preferences,
                        transactionJWS: transaction,
                        betaProof: betaProof,
                        endpointHost: host
                    )
                }.value
                if !Task.isCancelled {
                    storeDebugRecord(debugRecord)
                }
            }
            if let preparedBase64 {
                let thumb = await Task.detached(priority: .userInitiated) {
                    Data(base64Encoded: preparedBase64).flatMap { UIImage(data: $0) }?
                        .preparingThumbnail(of: CGSize(width: 360, height: 360))
                }.value
                guard !Task.isCancelled, let idx = jobs.firstIndex(where: { $0.id == jobId }) else { return }
                if let thumb {
                    thumbnails.setObject(thumb, forKey: jobId as NSString)
                    jobs[idx].thumbnail = thumb
                }
            }
            let result = try await response
            received = result
            timeline.mark("request.received")
            guard !Task.isCancelled, jobs.contains(where: { $0.id == jobId }) else { return }
            if let replacesId, !entries.contains(where: { $0.scanId == replacesId }) {
                cancelJob(id: jobId)
                return
            }
            if let reference = input.reference, original == nil,
               !entries.contains(where: { reference.matches($0) }) { cancelJob(id: jobId); return }
            guard var food = result.reused == true ? input.reference?.known : result.food else {
                guard input.barcode == nil else {
                    updateJob(jobId, status: .failed(message: String(localized: "No food found. Try a clearer photo or description."), code: nil))
                    return
                }
                let correction = original != nil && input.hint != nil
                let prompt = result.question ?? (correction ? String(localized: "What was different?") : String(localized: "What did you eat?"))
                if original == nil, let index = jobs.firstIndex(where: { $0.id == jobId }) {
                    var followUp = input
                    // Reuse the exact bytes rather than holding a full decoded
                    // image per unanswered photo in a batch.
                    if let preparedBase64, input.measurement == nil {
                        followUp.image = nil
                        followUp.base64JPEG = preparedBase64
                    }
                    jobs[index].followUp = followUp
                }
                if captureDebug {
                    debugRecords[jobId]?.outcome.state = .clarified(prompt)
                }
                updateJob(jobId, status: .failed(message: prompt, code: "clarify"))
                return
            }
            if let reference = input.reference {
                // Older Workers can interpret a repeated side as a fresh
                // description. Never accept a new portion of a different size.
                let acknowledged = result.reused == true && reference.known != nil
                let measured = reference.known == nil && food.ingredients?.count == 1 &&
                    reference.grams.map { abs($0 - (food.edibleWeight ?? -1)) <= 0.01 } == true
                guard acknowledged || measured else {
                    updateJob(jobId, status: .failed(message: String(localized: "Couldn’t finish this estimate. Try a clearer photo or a food description."), code: "analysis_failed"))
                    return
                }
            }
            if let reference = input.reference, let original {
                let current = original.portioned(scale: input.editScale, label: "")
                guard let combined = current.nutrients.adding(food, reference: reference) else {
                    updateJob(jobId, status: .failed(message: String(localized: "What was different?"), code: "clarify"))
                    return
                }
                food = combined
            }

            guard food.isUsableEstimate else {
                updateJob(jobId, status: .failed(message: String(localized: "Couldn’t finish this estimate. Try a clearer photo or a food description."), code: "analysis_failed"))
                return
            }
            let artwork: MealArtwork?
            if input.selection == "all", input.barcode == nil, input.hint == nil, replacesId == nil,
               result.menuPhoto != nil || result.menuCrop != nil, let preparedBase64 {
                artwork = await Task.detached(priority: .utility) {
                    MealArtwork.fromMenu(result, original: preparedBase64)
                }.value
                guard !Task.isCancelled, let index = jobs.firstIndex(where: { $0.id == jobId }) else { return }
                if artwork?.selected == true {
                    thumbnails.removeObject(forKey: jobId as NSString)
                    jobs[index].thumbnail = nil
                }
            } else { artwork = nil }
            // Swap only once we have a valid replacement. A canceled or failed
            // request leaves the original available for another edit.
            let editing = jobs.first(where: { $0.id == jobId })?.correctingPreviewID
            let currentPreparation = originalMeal(replacesId, editing)?.preparation
            let priorArtwork: MealArtwork? = {
                if let editing, let original = jobs.first(where: { $0.id == editing }),
                   case .preview(let entry) = original.status { return entry.artwork }
                if let replacesId { return entries.first { $0.scanId == replacesId }?.artwork }
                return nil
            }()
            if let editing {
                guard jobs.contains(where: { $0.id == editing }) else { cancelJob(id: jobId); return }
                forgetQuestions(editing)
                thumbnails.removeObject(forKey: editing as NSString)
            }
            let elapsed = String(format: "%.1f", max(0, Date().timeIntervalSince(start)))
            // Even legacy responses can't infer consumption from a photo or skip its review.
            let looksEaten = !repeating && preparedBase64 == nil && input.barcode == nil && result.alreadyEaten
            var updatedFood = food
            let isEstimatedPhotoMeal = preparedBase64 != nil
                && (input.barcode ?? "").isEmpty
                && original == nil
                && !repeating
                && result.basis != "label"
            if isEstimatedPhotoMeal, let direction = goals?.resolvedDirection, direction != .maintain {
                updatedFood = updatedFood.calibrated(for: direction, neuralCalories: cameraEvidence?.neuralPrior?.calories)
            }
            updatedFood.looksEaten = looksEaten
            if updatedFood.details == nil { updatedFood.details = MealDetails() }
            updatedFood.details?.isTextDescription = (preparedBase64 == nil && !(input.description ?? "").isEmpty)

            let originalDate: String = if let replacesId, let old = entries.first(where: { $0.scanId == replacesId }) {
                old.date
            } else {
                MealEntry.isoString()
            }

            var meal = MealEntry(
                scanId: jobId,
                date: originalDate,
                productName: food.name ?? original?.productName ?? input.description ?? String(localized: "Meal"),
                imageUri: preparedBase64,
                artwork: artwork ?? priorArtwork,
                looksEaten: looksEaten,
                nutrients: updatedFood,
                hadBarcode: !(input.barcode ?? "").isEmpty,
                hasDrawing: input.selection != "all",
                modelUsed: result.model,
                sources: food.details?.sources,
                isWebSearch: result.tools?.contains("web_search") == true,
                scanMetadata: ScanMetadata(
                    scanMode: input.mode.rawValue,
                    profile: result.profile,
                    tools: result.tools,
                    usedBarcode: !(input.barcode ?? "").isEmpty,
                    processingTime: elapsed,
                    modelUsed: result.model,
                    usedCircleScan: input.selection != "all",
                    selection: input.selection,
                    looksEaten: looksEaten,
                    basis: result.basis
                ),
                confidenceCheck: isEstimatedPhotoMeal ? result.confidenceCheck : nil
            )

            meal.typedEntry = original?.isTyped ?? (initialJob.source == .typed)
            if let reference = input.reference, let original {
                meal.productName = reference.removing ? food.name ?? original.productName : original.productName
                meal.hadBarcode = original.hadBarcode
                meal.hasDrawing = original.hasDrawing
                meal.scanMetadata?.selection = original.scanMetadata?.selection ?? "all"
                meal.scanMetadata?.usedCircleScan = original.scanMetadata?.usedCircleScan ?? original.hasDrawing
                meal.scanMetadata?.usedBarcode = original.scanMetadata?.usedBarcode ?? original.hadBarcode
                meal.nutrients.details?.isTextDescription = original.nutrients.details?.isTextDescription
                if reference.index == nil {
                    meal.repeatUnit = reference.known?.multiplied(by: 1 / reference.units)
                }
            }
            if let ref = input.reference, original == nil, ref.units > 1 {
                meal.repeatUnit = food.multiplied(by: 1 / ref.units)
            }
            meal.preparation = currentPreparation
            if !repeating || input.reference?.removing == true, let authored = input.hint ?? (input.source == .typed && original == nil ? input.description : nil) {
                for var signal in CookingHabit.signals(in: authored) {
                    signal.recorded = Date()
                    var evidence = meal.preparation ?? []
                    if !signal.recurring && evidence.contains(where: { $0.group == signal.group && $0.recurring }) { continue }
                    evidence.removeAll { $0.group == signal.group }
                    evidence.append(signal)
                    meal.preparation = evidence
                }
            }
            if let portion = input.rescanPortion {
                meal = meal.portioned(scale: portion.scale, label: portion.label)
            }
            let factor = isEstimatedPhotoMeal ? goals?.resolvedDirection.calorieCalibrationFactor(
                estimatedCalories: food.calories?.amount, neuralCalories: cameraEvidence?.neuralPrior?.calories
            ) ?? 1 : 1
            timeline.mark("display.ready")
            let calculation = ScanCalculation(
                startedAtMS: timeline.startedAtMS, timeline: timeline.events, resumed: input.prepared,
                mode: input.mode, source: initialJob.source, selection: input.selection,
                description: input.description, correction: input.hint, barcode: input.barcode,
                homeDefaults: preferences, inputPixels: pixels,
                depthOrigin: captureSource?.captureOrigin.rawValue, depthNote: captureSource?.depthDiagnosticNote,
                server: result.scanReceipt, metadata: meal.scanMetadata, serverFood: result.food,
                reference: input.reference, editScale: input.editScale,
                goalFactor: factor, portionScale: input.rescanPortion?.scale, displayedFood: meal.nutrients
            )
            if let old = replacesId ?? editingID {
                archive.cloneCapture(from: old, to: jobId, previousJPEG: original?.imageUri)
            }
            archive.saveCalculation(calculation, name: "calculation.json", for: jobId)
            if captureDebug, var rec = debugRecords[jobId] {
                let gramsList = (meal.nutrients.ingredients ?? []).compactMap { $0.presentation.grams }
                rec.outcome = ScanDebugRecord.Outcome(
                    state: .succeeded,
                    productName: meal.displayTitle,
                    calories: meal.calories,
                    protein: meal.protein,
                    carbs: meal.carbs,
                    fat: meal.fat,
                    ingredientGramsTotal: gramsList.isEmpty ? nil : gramsList.reduce(0, +),
                    ingredientCount: meal.nutrients.ingredients?.count ?? 0,
                    modelUsed: result.model,
                    profile: result.profile,
                    tools: result.tools ?? [],
                    processingTime: elapsed,
                    reused: result.reused == true,
                    basis: result.basis,
                    confidenceCheck: result.confidenceCheck,
                    depthDebug: result.depthDebug
                )
                debugRecords[jobId] = rec
            }
            // A fresh gift is granted only against zero usage. Replace a stale
            // cached balance immediately, then reconcile with the service below.
            // A replay or a competing result may already have used other scans.
            if result.tutorialGift, tutorial, !input.prepared, !hasEverScanned, pendingJobs.count == 1 {
                usageRevision += 1
                storeUsage(UsageCounts(day: AppDateKey.utcDayString(), scans: 0))
            }
            hasEverScanned = true
            defaults.set(true, forKey: "ms_has_ever_scanned")
            LocalMetrics.record(.scanSucceeded)
            LocalMetrics.scan(.succeeded, source: input.source, mode: input.mode, elapsed: Date().timeIntervalSince(start))
            if let edit = input.editMeasurement { LocalMetrics.edit(edit, applied: true) }
            if result.tutorialGift {
                if let index = jobs.firstIndex(where: { $0.id == jobId }) { jobs[index].gifted = true }
            } else if !input.prepared {
                completedScan(input.mode, unlimited: unlimitedAtRequest)
            }

            let returned = jobs.first(where: { $0.id == jobId })?.holdForReview == true
            let wantsReview = initialJob.guided || returned || input.prepared || (input.preview && previewBeforeLogging)
            let shouldPreview = editing != nil || (replacesId == nil && wantsReview)
            if let vector = coherenceFeatureVector, replacesId == nil {
                let ingList = (meal.nutrients.ingredients ?? []).map {
                    RecentScanContext.Ingredient(name: $0.presentation.name, grams: $0.presentation.grams)
                }
                let totalGrams = ingList.compactMap(\.grams).reduce(0, +)
                Task {
                    await RecentScanCoherence.shared.recordScan(
                        id: meal.scanId,
                        vector: vector,
                        status: .saved,
                        name: meal.displayTitle,
                        grams: totalGrams > 0 ? totalGrams : (meal.nutrients.edibleWeight ?? 0),
                        calories: Double(meal.calories),
                        protein: meal.nutrients.proteins?.amount ?? Double(meal.protein),
                        carbs: meal.nutrients.carbohydrates?.amount ?? Double(meal.carbs),
                        fat: meal.nutrients.fats?.amount ?? Double(meal.fat),
                        ingredients: ingList
                    )
                }
            }
            if shouldPreview {
                updateJob(jobId, status: .preview(meal), label: meal.productName, imageBase64: preparedBase64)
            } else {
                commitEntry(meal, replacesId: replacesId)
                jobs.removeAll { $0.id == jobId }
            }
            if input.prepared || result.tutorialGift { refreshUsage() }
            // Publish first. Do not await a helper model on the scan or quota path.
            if food.name?.isEmpty == false && !repeating { prepareQuestions(for: meal) }
        } catch let err as MacroScanAPIError {
            guard !Task.isCancelled, jobs.contains(where: { $0.id == jobId }) else { return }
            timeline.mark("request.failed")
            if case let .failedScan(_, _, receipt) = err { failureReceipt = receipt }
            #if MACROSCAN_BETA_ACCESS
            if err.code == "testflight_unavailable" { subscription.setTestFlightUnlimited(false) }
            #endif
            if err.code == "upgrade", !subscription.isUnlimited {
                if let latest = await MacroScanAPI.shared.readUsage(requiresApple: profile?.appleLinked == true) {
                    guard !Task.isCancelled, jobs.contains(where: { $0.id == jobId }) else { return }
                    if pendingJobs.count == 1 { storeUsage(latest) }
                }
                guard !Task.isCancelled, jobs.contains(where: { $0.id == jobId }) else { return }
                if !subscription.isUnlimited {
                    lockResult(jobId, input: input, subscription: subscription)
                    return
                }
            }
            // If iOS suspended the connection, keep the same request until foreground.
            if backgrounded, !initialJob.inlineEdit, err.code == nil { return }
            if captureDebug {
                debugRecords[jobId]?.outcome.state = .failed(err.localizedDescription, err.code)
            }
            let typed = original?.isTyped ?? (initialJob.source == .typed)
            let message = typed && (err.code == nil || err.code == "busy")
                ? String(localized: "Couldn’t recheck this meal") : err.localizedDescription
            updateJob(jobId, status: .failed(message: message, code: err.code))
        } catch {
            if Task.isCancelled { return }
            if captureDebug {
                debugRecords[jobId]?.outcome.state = .failed(error.localizedDescription, nil)
            }
            updateJob(jobId, status: .failed(message: error.localizedDescription, code: nil))
        }
    }

    func chooseArtwork(for id: String, selected: Bool) {
        if let i = jobs.firstIndex(where: { $0.id == id }), case var .preview(entry) = jobs[i].status {
            entry.artwork?.selected = selected
            jobs[i].status = .preview(entry)
            jobs[i].thumbnail = nil
        } else if let i = entries.firstIndex(where: { $0.scanId == id }) {
            entries[i].artwork?.selected = selected
            saveJournalToDisk()
        } else { return }
        thumbnails.removeObject(forKey: id as NSString)
    }

    func answerQuestion(_ id: String, answer: String, subscription: SubscriptionManager) {
        let reply = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty, let job = jobs.first(where: { $0.id == id }),
              case .failed(_, "clarify") = job.status, var input = job.followUp else { return }
        input.prepared = false
        let question = input.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let combined = question.isEmpty ? reply : question + " — " + reply
        // Preserve the fresh answer even if the original filled the text field.
        input.description = combined.utf16.count <= 800 ? combined : String(decoding: reply.utf16.prefix(798), as: UTF16.self)
        input.answeredQuestion = true
        input.reference = nil
        if input.source == .typed {
            input.reference = MealIntent.resolve(question + " " + reply, entries: entries).match
                ?? MealIntent.resolve(reply, entries: entries).match
        }
        cancelJob(id: id, keepingAttempts: true)
        enqueueMeal(input, subscription: subscription, priorAttemptID: id, guided: job.guided)
        DebugCaptureStore.shared.removeCapture(for: id)
    }

    func commitPreview(jobId: String) {
        guard !jobs.contains(where: { $0.correctingPreviewID == jobId }),
              let idx = jobs.firstIndex(where: { $0.id == jobId }),
              case let .preview(meal) = jobs[idx].status else { return }
        #if DEBUG
        if jobId.hasPrefix("debug-preview-") {
            jobs.remove(at: idx)
            return
        }
        #endif
        scanIntroduction = ScanIntroduction(jobs[idx])
        commitEntry(meal, replacesId: nil)
        Task { await RecentScanCoherence.shared.markSaved(id: meal.scanId) }
        jobs.remove(at: idx)
    }

    func discardPreview(jobId: String) {
        if let job = jobs.first(where: { $0.id == jobId }), case .preview = job.status {
            scanIntroduction = ScanIntroduction(job)
        }
        LocalMetrics.record(.previewDiscarded)
        Task { await RecentScanCoherence.shared.markUndone(id: jobId) }
        cancelJob(id: jobId)
    }

    func cancelJob(id: String) { cancelJob(id: id, keepingAttempts: false) }

    private func cancelJob(id: String, keepingAttempts: Bool) {
        let canceled = [id] + jobs.filter { $0.correctingPreviewID == id }.map(\.id)
        for job in pendingJobs where canceled.contains(job.id) {
            LocalMetrics.scan(.cancelled, source: job.source, mode: job.mode)
            if job.inlineEdit { LocalMetrics.record(.editCancelled) }
        }
        for key in canceled {
            if key != id || !keepingAttempts { DebugCaptureStore.shared.removeCapture(for: key) }
            forgetQuestions(key)
            thumbnails.removeObject(forKey: key as NSString)
            activeTasks.removeValue(forKey: key)?.cancel()
        }
        jobs.removeAll { canceled.contains($0.id) }
    }

    func cancelAllJobs() {
        for request in editQuestions { request.task.cancel() }
        editQuestions.removeAll()
        for job in jobs {
            DebugCaptureStore.shared.removeCapture(for: job.id)
            thumbnails.removeObject(forKey: job.id as NSString)
        }
        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()
        jobs.removeAll()
    }

    func removeMeal(_ meal: MealEntry) {
        Task { await RecentScanCoherence.shared.markUndone(id: meal.scanId) }
        forgetQuestions(meal.scanId)
        thumbnails.removeObject(forKey: meal.scanId as NSString)
        LocalMetrics.record(.deleted)
        if firstMealOfferID == meal.scanId { firstMealOfferID = nil }
        entries.removeAll { $0.scanId == meal.scanId }
        DebugCaptureStore.shared.removeCapture(for: meal.scanId)
        refreshMealReminders()
        if recentAutoLoggedId == meal.scanId { recentAutoLoggedId = nil }
        for job in jobs where job.id == meal.scanId || job.replacesId == meal.scanId || job.referenceSource == meal.scanId {
            cancelJob(id: job.id)
        }
        saveJournalToDisk()
    }

    func repeatMeal(_ meal: MealEntry) {
        var copy = meal
        copy.preparation = nil
        copy.scanId = "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(4))"
        commitEntry(copy, replacesId: nil, repeated: true)
    }

    func clearJournal() {
        Task { await RecentScanCoherence.shared.clear() }
        defaults.removeObject(forKey: Self.preferenceKey)
        cancelAllJobs()
        clearDebugRecords()
        reminders.update(lastMeal: nil)
        thumbnails.removeAllObjects()
        firstMealOfferID = nil
        scanIntroduction = nil
        entries = []
        recentAutoLoggedId = nil
        saveJournalToDisk()
    }

    #if DEBUG
    func injectDebugPreviewJob() {
        let previewMeal: MealEntry
        let thumb: UIImage?
        if let sample = latestTodayMeal ?? entries.first {
            var copy = sample
            copy.scanId = "debug-preview-\(Int(Date().timeIntervalSince1970))"
            copy.date = MealEntry.isoString()
            previewMeal = copy
            thumb = sample.decodedImage()
        } else {
            let sampleImg = UIImage(named: "WelcomeBowl")
            let b64 = sampleImg.flatMap { MacroScanAPI.prepareJPEG(from: $0, maxSide: 640) }
            previewMeal = MealEntry(
                scanId: "debug-preview-\(Int(Date().timeIntervalSince1970))",
                date: MealEntry.isoString(),
                productName: "Grilled Salmon & Avocado Bowl",
                imageUri: b64,
                nutrients: FoodNutrients(
                    name: "Grilled Salmon & Avocado Bowl",
                    calories: NutrientAmount(amount: 640, marginOfErrorPercent: 12),
                    proteins: NutrientAmount(amount: 46),
                    carbohydrates: NutrientAmount(amount: 42),
                    fats: NutrientAmount(amount: 31),
                    fiber: NutrientAmount(amount: 8),
                    sodium: NutrientAmount(amount: 540),
                    ingredients: [
                        MealIngredient(name: "Grilled Salmon Fillet", description: "6 oz seared Atlantic salmon"),
                        MealIngredient(name: "Avocado", description: "Half sliced ripe avocado"),
                        MealIngredient(name: "Steamed Jasmine Rice", description: "3/4 cup cooked")
                    ],
                    details: MealDetails(summary: "Balanced high-protein salmon bowl.", servingSize: "1 bowl")
                ),
                scanMetadata: ScanMetadata(scanMode: "fast")
            )
            thumb = sampleImg
            if goals == nil {
                goals = .default
            }
        }
        let job = ScanJob(
            id: previewMeal.scanId,
            label: previewMeal.productName,
            thumbnail: thumb,
            status: .preview(previewMeal),
            replacesId: nil,
            mode: previewMeal.modeEnum,
            originalDescription: nil,
            originalImageBase64: nil
        )
        jobs.removeAll { $0.id.hasPrefix("debug-preview-") }
        jobs.insert(job, at: 0)
    }
    #endif

    func deleteAccountAndReset() async throws {
        cancelAllJobs()
        try await MacroScanAPI.shared.deleteRemoteAccount(requiresApple: profile?.appleLinked == true)
        try resetApp(deletingAccount: true)
    }

    /// Discard this installation's journal and preferences. A local reset cannot
    /// mint a new trial, change the signed-in account, or refill a scan quota.
    func resetApp() throws {
        try resetApp(deletingAccount: false)
    }

    private func resetApp(deletingAccount: Bool) throws {
        let url = journalFileURL
        let legacy = legacyStorageURL
        // Drain queued atomic writes before deleting. Also clear the original
        // AsyncStorage copy so a migrated installation retains no old meals.
        try Self.diskQueue.sync {
            for item in [legacy, url] {
                do { try FileManager.default.removeItem(at: item) }
                catch CocoaError.fileNoSuchFile { continue }
            }
        }
        cancelAllJobs()
        clearDebugRecords()
        usageRevision += 1
        reminders.update(lastMeal: nil)
        thumbnails.removeAllObjects()
        if profile?.appleLinked == true { defaults.set(true, forKey: "ms_requires_apple") }
        firstMealOfferID = nil
        scanIntroduction = nil
        entries = []
        goals = nil
        profile = nil
        avatar = nil
        weights = [:]
        setWeightTarget(nil)
        weightUnit = .preferred()
        scanMode = paidScanModes ? .accurate : .fast
        previewBeforeLogging = true
        circleToScanEnabled = false
        hasEverScanned = false
        recentAutoLoggedId = nil
        for key in [Self.preferenceKey, "ms_weight_unit", "ms_weight_kg", "ms_avatar", "ms_profile", "ms_goals",
                    "ms_scan_mode", "ms_paid_scan_mode", "ms_preview_before_logging", "ms_circle_to_scan",
                    "ms_has_ever_scanned", "ms_scan_orb_opens", "ms_label_emphasis_seen", "ms_review_date", "ms_review_version",
                    AppAppearance.preferenceKey, "ms_openai_consent", "ms_analysis_enabled"] {
            defaults.removeObject(forKey: key)
        }
        if deletingAccount {
            usage = nil
            analysisEnabled = true
            for key in ["ms_quota", "ms_requires_apple"] {
                defaults.removeObject(forKey: key)
            }
        } else if !analysisEnabled {
            // Starting setup again must never silently revoke a privacy opt-out.
            defaults.set(false, forKey: "ms_analysis_enabled")
        }
        defaults.removeObject(forKey: "ms_first_meal_logged")
        TrialReminder.setIntent(nil)
        TrialReminder.cancel()
        LocalMetrics.reset()
        resetGeneration += 1
    }

    // MARK: - Private Helpers

    private func updateJob(_ id: String, status: ScanJobStatus, label: String? = nil, imageBase64: String? = nil) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        var job = jobs[idx]
        if case .failed(_, let code) = status, code != "clarify" {
            LocalMetrics.record(.scanFailed)
            LocalMetrics.scan(.failed, source: job.source, mode: job.mode)
            if job.inlineEdit { LocalMetrics.record(.editFailed) }
        }
        let parent = job.correctingPreviewID
        if case .preview = status {
            job.recoveryInput = nil
            job.correctingPreviewID = nil
            job.inlineEdit = false
        }
        job.status = status
        if let label { job.label = label }
        if let imageBase64 { job.originalImageBase64 = imageBase64 }
        // Never switch a visible question or preview mid-answer when scans
        // complete out of order. New results wait behind the visible job.
        let waitForTurn: Bool
        switch status {
        case .preview: waitForTurn = activePreviewJob != nil
        case .failed: waitForTurn = !job.inlineEdit && firstFailedJob != nil
        default: waitForTurn = false
        }
        if case .preview = status, let parent {
            // Replace a pending edit and its original in a single durable transition.
            DebugCaptureStore.shared.removeCapture(for: parent)
            var reordered = jobs
            reordered.removeAll { $0.id == parent || $0.id == id }
            if waitForTurn { reordered.append(job) } else { reordered.insert(job, at: 0) }
            jobs = reordered
        } else if waitForTurn {
            var reordered = jobs
            reordered.remove(at: idx)
            reordered.append(job)
            jobs = reordered
        } else {
            jobs[idx] = job
        }
    }

    private func commitEntry(_ meal: MealEntry, replacesId: String?, repeated: Bool = false) {
        var saved = meal
        if let replacesId {
            guard let index = entries.firstIndex(where: { $0.scanId == replacesId }) else { return }
            for job in jobs where job.referenceSource == replacesId && job.id != saved.scanId {
                cancelJob(id: job.id)
            }
            if saved.scanId != replacesId {
                forgetQuestions(replacesId)
                DebugCaptureStore.shared.removeCapture(for: replacesId)
            }
            saved.date = entries[index].date
            entries[index] = saved
        } else {
            // The local day at confirmation wins, including a scan that crossed midnight.
            saved.date = MealEntry.isoString()
            firstMealOfferID = !repeated && entries.isEmpty && !defaults.bool(forKey: "ms_first_meal_logged")
                ? saved.scanId : nil
            defaults.set(true, forKey: "ms_first_meal_logged")
            entries.insert(saved, at: 0)
        }
        entries.sort { $0.parsedDate > $1.parsedDate }
        saveJournalToDisk()
        Haptics.play(.saved)
        LocalMetrics.record(replacesId == nil ? .mealSaved : .corrected)
        if replacesId == nil {
            refreshMealReminders()
        }
    }

    private func loadState() {
        let savedTarget = defaults.double(forKey: "ms_target_weight_kg")
        targetWeightKg = (0.1...1000).contains(savedTarget) ? savedTarget : nil
        weights = defaults.dictionary(forKey: "ms_weight_kg") as? [String: Double] ?? [:]
        weightUnit = WeightUnit(rawValue: defaults.string(forKey: "ms_weight_unit") ?? "") ?? .preferred()
        avatar = defaults.data(forKey: "ms_avatar").flatMap { UIImage(data: $0) }
        if let data = try? Data(contentsOf: journalFileURL),
           let decoded = try? JSONDecoder().decode([MealEntry].self, from: data) {
            entries = decoded.sorted { $0.parsedDate > $1.parsedDate }
        }
        if let data = defaults.data(forKey: "ms_goals"),
           var decoded = try? JSONDecoder().decode(DailyGoals.self, from: data) {
            // Auto-fill realistic balanced macro targets if legacy storage only saved calories
            if decoded.calories > 0 && (decoded.proteins <= 0 || decoded.carbohydrates <= 0 || decoded.fats <= 0) {
                let cal = Double(decoded.calories)
                if decoded.proteins <= 0 { decoded.proteins = Int((cal * 0.30 / 4.0).rounded()) }
                if decoded.carbohydrates <= 0 { decoded.carbohydrates = Int((cal * 0.40 / 4.0).rounded()) }
                if decoded.fats <= 0 { decoded.fats = Int((cal * 0.30 / 9.0).rounded()) }
                if let updated = try? JSONEncoder().encode(decoded) {
                    defaults.set(updated, forKey: "ms_goals")
                }
            }
            goals = decoded
        }
        if let data = defaults.data(forKey: "ms_profile"),
           let decoded = try? JSONDecoder().decode(UserProfile.self, from: data) {
            profile = decoded
        }
        // Ignore old free-mode selections until StoreKit restores paid access.
        scanMode = .fast
        if defaults.object(forKey: "ms_preview_before_logging") != nil {
            previewBeforeLogging = defaults.bool(forKey: "ms_preview_before_logging")
        }
        circleToScanEnabled = defaults.bool(forKey: "ms_circle_to_scan")
        // Preserve explicit opt-outs from earlier versions without recording a consent grant.
        analysisEnabled = defaults.object(forKey: "ms_analysis_enabled") as? Bool
            ?? defaults.object(forKey: "ms_openai_consent") as? Bool
            ?? true
        hasEverScanned = defaults.bool(forKey: "ms_has_ever_scanned") || !entries.isEmpty
    }

    private func saveJournalToDisk() {
        let snapshot = entries
        let url = journalFileURL
        Self.diskQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    // MARK: - Seamless One-Time Migration from Legacy React Native AsyncStorage

    private var legacyStorageURL: URL {
        journalFileURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("com.smallcactus.MacroScan", isDirectory: true)
            .appendingPathComponent("RCTAsyncLocalStorage_V1", isDirectory: true)
    }

    private func migrateFromReactNativeIfNeeded() {
        guard !defaults.bool(forKey: "ms_migrated_rn_v1") else { return }
        defer { defaults.set(true, forKey: "ms_migrated_rn_v1") }

        let rnDir = legacyStorageURL
        let manifestURL = rnDir.appendingPathComponent("manifest.json")
        guard let manifestData = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any] else {
            return
        }

        func readRNValue(_ key: String) -> String? {
            if let str = manifest[key] as? String { return str }
            if manifest.keys.contains(key) {
                let hash = Insecure.MD5.hash(data: Data(key.utf8))
                    .map { String(format: "%02x", $0) }.joined()
                let fileURL = rnDir.appendingPathComponent(hash)
                if let str = try? String(contentsOf: fileURL, encoding: .utf8) {
                    return str
                }
            }
            return nil
        }

        // 1. Meal history
        if let rawHistory = readRNValue("@product_history"),
           let data = rawHistory.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([MealEntry].self, from: data),
           !decoded.isEmpty {
            try? data.write(to: journalFileURL, options: .atomic)
        }

        // 2. Goals
        if let rawGoals = readRNValue("@user_goals"),
           let data = rawGoals.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let cal = Int(round((dict["calories"] as? Double) ?? Double(dict["calories"] as? Int ?? 0)))
            let pro = Int(round((dict["proteins"] as? Double) ?? Double(dict["proteins"] as? Int ?? 0)))
            let carb = Int(round((dict["carbohydrates"] as? Double) ?? Double(dict["carbohydrates"] as? Int ?? 0)))
            let fat = Int(round((dict["fats"] as? Double) ?? Double(dict["fats"] as? Int ?? 0)))
            if cal > 0 || pro > 0 || carb > 0 || fat > 0 {
                let g = DailyGoals(calories: cal, proteins: pro, carbohydrates: carb, fats: fat)
                if let encoded = try? JSONEncoder().encode(g) {
                    defaults.set(encoded, forKey: "ms_goals")
                }
            }
        }

        // 3. User name / Apple flag
        let rawName = readRNValue("userName")?.trimmingCharacters(in: .whitespacesAndNewlines)
        var appleLinked = false
        if let rawUser = readRNValue("@user"),
           let d = rawUser.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            appleLinked = (obj["apple"] as? Bool) == true
        }
        if let rawName, !rawName.isEmpty {
            let p = UserProfile(name: rawName, appleLinked: appleLinked)
            if let encoded = try? JSONEncoder().encode(p) {
                defaults.set(encoded, forKey: "ms_profile")
            }
        }

        // 4. Mode and circle
        if let mode = readRNValue("selectedMode") {
            defaults.set(mode, forKey: "ms_scan_mode")
        }
        if readRNValue("foodSelectionEnabled") == "true" {
            defaults.set(true, forKey: "ms_circle_to_scan")
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

// A pending scan is separate from the journal. Persist the upload-sized JPEG
// and derived evidence only. Never serialize a raw sensor frame or a receipt.
private struct PendingMeal: Codable {
    let id: String
    let label: String
    let mode: ScanMode
    let source: ScanSource
    let meal: MealEntry?
    let question: String?
    let replaces: String?
    let correcting: String?
    let request: UUID
    let guided: Bool
    let gifted: Bool
    let edited: Bool
    let draft: Draft?

    struct Draft: Codable {
        var jpeg: String?
        let text, hint, barcode, portionLabel: String?
        let selection: String
        let preview, fromGallery, answered, ignoreHistory: Bool
        let reference: MealReference?
        let scale: Double
        let portionScale: Double?
        let evidence: CameraSample.Evidence?
        let recent: RecentScanContext?
        let prepared: Bool

        init(_ input: ScanInput) {
            jpeg = input.base64JPEG
            text = input.description
            hint = input.hint
            barcode = input.barcode
            selection = input.selection
            preview = input.preview
            fromGallery = input.fromGallery
            reference = input.reference
            scale = input.editScale
            portionScale = input.rescanPortion?.scale
            portionLabel = input.rescanPortion?.label
            answered = input.answeredQuestion
            ignoreHistory = input.ignoreHistory
            evidence = input.preparedEvidence
            recent = input.preparedContext
            prepared = input.prepared
        }

        func restore(mode: ScanMode) -> ScanInput {
            var input = ScanInput(base64JPEG: jpeg, description: text, hint: hint, barcode: barcode,
                                  selection: selection, mode: mode, preview: preview, fromGallery: fromGallery,
                                  reference: reference, editScale: scale, answeredQuestion: answered,
                                  ignoreHistory: ignoreHistory)
            if let portionScale { input.rescanPortion = (portionScale, portionLabel ?? "") }
            input.preparedEvidence = evidence
            input.preparedContext = recent
            input.prepared = prepared
            return input
        }
    }

    init?(_ job: ScanJob) {
        guard !job.id.hasPrefix("debug-preview-") else { return nil }
        var input: ScanInput?
        switch job.status {
        case .preview(let result):
            meal = result
            question = nil
        case .scanning, .queued, .failed(_, nil), .failed(_, "busy"), .failed(_, "analysis_failed"):
            guard let active = job.recoveryInput else { return nil }
            input = active
            meal = nil
            question = nil
        case .failed(let message, "clarify"):
            guard let followUp = job.followUp else { return nil }
            input = followUp
            meal = nil
            question = message
        default: return nil
        }
        id = job.id
        label = job.label
        mode = job.mode
        source = job.source
        replaces = job.replacesId
        correcting = meal == nil ? job.correctingPreviewID : nil
        request = job.requestID
        guided = job.guided
        gifted = job.gifted
        edited = job.edited
        var saved = input.map(Draft.init)
        if saved?.jpeg == nil, let image = input?.image {
            let upload = input?.upload ?? PendingPhoto(photo: image, detailed: mode != .fast)
            guard let jpeg = upload.jpeg() else { return nil }
            saved?.jpeg = jpeg
        }
        draft = saved
    }

    func restore() -> ScanJob? {
        let input = draft?.restore(mode: mode)
        let status: ScanJobStatus
        if let meal { status = .preview(meal) }
        else if input == nil { return nil }
        else if let question { status = .failed(message: question, code: "clarify") }
        else { status = .scanning }
        var job = ScanJob(id: id, label: label, status: status, replacesId: replaces, mode: mode,
                          originalDescription: input?.description, originalImageBase64: meal?.imageUri ?? draft?.jpeg,
                          correctingPreviewID: correcting, followUp: question == nil ? nil : input,
                          referenceSource: input?.reference?.sourceID, source: source)
        job.requestID = request
        job.holdForReview = true
        job.guided = guided
        job.gifted = gifted
        job.edited = edited
        if question == nil { job.recoveryInput = input }
        if let jpeg = draft?.jpeg, let data = Data(base64Encoded: jpeg) { job.thumbnail = UIImage(data: data) }
        if status == .scanning { job.record(draft?.jpeg == nil ? .text : .photo) }
        return job
    }
}
