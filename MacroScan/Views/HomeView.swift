import PhotosUI
import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject var journal: JournalStore
    @EnvironmentObject var subscription: SubscriptionManager
    @Binding var selectedTab: AppTab
    let reviewMeal: MealEntry?
    let reviewPaused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var dimProjection = false
    private var motion: AppMotion { AppMotion(reduceMotion) }
    let onOpenCamera: () -> Void
    let onOpenManual: () -> Void
    let onOpenCircle: (UIImage) -> Void
    let onOpenHistory: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    @State private var detailPresentation: MealDetailPresentation?
    @Binding var dismissedPreviewJobId: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var weekdayHighlight
    @State private var showStreakSheet = false
    @Binding var selectedDayKey: String
    @State private var macroPage: Int = 0
    @State private var expandedQueue = false
    @State private var mealToFix: MealEntry?
    @State private var fixPreviewJobId: String?
    @State private var fixHintText = ""
    @State private var showFixAlert = false

    init(
        selectedTab: Binding<AppTab>,
        selectedDayKey: Binding<String>,
        reviewMeal: MealEntry?,
        reviewPaused: Bool,
        dismissedPreviewJobId: Binding<String?>,
        onOpenCamera: @escaping () -> Void,
        onOpenManual: @escaping () -> Void = {},
        onOpenCircle: @escaping (UIImage) -> Void,
        onOpenHistory: @escaping () -> Void = {}
    ) {
        self._selectedTab = selectedTab
        self._selectedDayKey = selectedDayKey
        self.reviewMeal = reviewMeal
        self.reviewPaused = reviewPaused
        self._dismissedPreviewJobId = dismissedPreviewJobId
        self.onOpenCamera = onOpenCamera
        self.onOpenManual = onOpenManual
        self.onOpenCircle = onOpenCircle
        self.onOpenHistory = onOpenHistory
    }

    private struct MealDetailPresentation: Identifiable {
        let id = UUID()
        let meal: MealEntry
        let previewJobId: String?
        let isPreview: Bool
        let autoLogged: Bool
    }

    // MARK: - Computed Day & Totals

    private var isViewingToday: Bool {
        selectedDayKey == journal.todayKey
    }

    private var selectedDayLabel: String {
        if isViewingToday { return String(localized: "Today") }
        let cal = Calendar.current
        if let yesterday = cal.date(byAdding: .day, value: -1, to: Date()),
           AppDateKey.key(for: yesterday) == selectedDayKey {
            return String(localized: "Yesterday")
        }
        if let match = weekDays.first(where: { $0.dateKey == selectedDayKey }) {
            return Self.shortWeekdayFormatter.string(from: match.date)
        }
        return String(localized: "Today")
    }

    private var activeTotals: MacroTotals {
        journal.totalsByDay[selectedDayKey] ?? MacroTotals()
    }

    private var activeDayMeals: [MealEntry] {
        journal.entries
            .filter { AppDateKey.key(for: $0.parsedDate) == selectedDayKey }
            .sorted { $0.parsedDate > $1.parsedDate }
    }

    private var eatenCalories: Int { Int(round(activeTotals.calories)) }
    private var eatenProtein: Int { Int(round(activeTotals.proteins)) }
    private var eatenCarbs: Int { Int(round(activeTotals.carbohydrates)) }
    private var eatenFat: Int { Int(round(activeTotals.fats)) }

    private var calorieGoal: Int { journal.goals?.calories ?? 0 }
    private var hasCalorieGoal: Bool { calorieGoal > 0 }

    /// Unclamped ratio so Apple Activity-style Lap 2 wraps cleanly when > 1.0!
    private var calorieRatio: Double {
        guard hasCalorieGoal else { return 0 }
        return max(0.0, Double(eatenCalories) / Double(calorieGoal))
    }

    private var previewMeal: MealEntry? {
        isViewingToday ? reviewMeal : nil
    }

    private var projecting: Bool { previewMeal != nil }

    private var projectionCycleID: String? {
        guard !reviewPaused, scenePhase == .active, !reduceMotion else { return nil }
        return previewMeal?.scanId
    }

    private var readoutOpacity: Double {
        guard dimProjection, projectionCycleID != nil else { return 1 }
        // The review scrim also dims these values.
        return colorScheme == .dark ? 0.72 : 0.54
    }

    // One clock for both nutrient pages and calories. No timer mutates the meal or totals.
    private func pulseProjection() async {
        dimProjection = false
        guard projectionCycleID != nil else { return }
        do {
            try await Task.sleep(for: .milliseconds(500))
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 1.45)) { dimProjection.toggle() }
                try await Task.sleep(for: .milliseconds(1450))
            }
        } catch { return }
    }

    private var remainingScansCount: Int {
        journal.remainingFreeScans(isUnlimited: subscription.isUnlimited, isPlus: subscription.isPlus)
    }

    private var showScanQuotaInPill: Bool {
        !subscription.isUnlimited && !journal.isFirstDayAccess
    }

    private var failedJobAlertBinding: Binding<Bool> {
        Binding(
            get: { journal.firstFailedJob != nil },
            set: { isPresented in
                if !isPresented, let failed = journal.firstFailedJob {
                    journal.cancelJob(id: failed.id)
                }
            }
        )
    }

    private struct WeekDayItem: Identifiable {
        let date: Date
        let dateKey: String
        let weekdayLabel: String
        let dayNumber: String
        let isToday: Bool
        let isFuture: Bool
        let ratio: Double
        let hasMeals: Bool

        var id: String { dateKey }
    }

    private var weekDays: [WeekDayItem] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today) // 1=Sun, 2=Mon...
        let daysSinceMonday = (weekday + 5) % 7
        guard let monday = cal.date(byAdding: .day, value: -daysSinceMonday, to: today) else { return [] }
        let goal = Double(max(1, calorieGoal))

        return (0..<7).compactMap { offset in
            guard let d = cal.date(byAdding: .day, value: offset, to: monday) else { return nil }
            let key = AppDateKey.key(for: d)
            let totals = journal.totalsByDay[key]
            let cals = totals?.calories ?? 0
            return WeekDayItem(
                date: d,
                dateKey: key,
                weekdayLabel: Self.shortWeekdayFormatter.string(from: d),
                dayNumber: Self.dayNumberFormatter.string(from: d),
                isToday: key == journal.todayKey,
                isFuture: d > today,
                ratio: hasCalorieGoal ? (cals / goal) : (cals > 0 ? 1.0 : 0.0),
                hasMeals: cals > 0
            )
        }
    }

    // MARK: - Body

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            MacroHeader {
                nativeModeDropdown
                streakPill
            }
            .animation(motion.control, value: journal.scanMode)
            .animation(motion.control, value: journal.streak)
            VStack(alignment: .leading, spacing: 0) {
                weekAtAGlanceStrip.padding(.top, 14)
                calorieSummary.padding(.top, 10)
                macroPaginatedSection.padding(.top, 25)
                Text("Recently uploaded")
                    .font(.system(size: 17.5, weight: .bold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 25)
                    .padding(.bottom, 12)

                LazyVStack(spacing: 12) {
                    if activeDayMeals.isEmpty {
                        emptyHistoryPlaceholderCard.transition(motion.blurFade)
                    }
                    ForEach(activeDayMeals) { meal in
                        compactMealCard(meal: meal)
                            .transition(motion.row)
                    }
                }
            }
            .animation(motion.handoff, value: journal.entries.map(\.scanId))
            .animation(motion.control, value: journal.goals)
            .animation(motion.control, value: selectedDayKey)
            .padding(.horizontal, 18)
            .padding(.bottom, 20)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if let preview = journal.activePreviewJob, dismissedPreviewJobId == preview.job.id {
                    resumePreviewBanner(job: preview.job, meal: preview.meal)
                        .transition(motion.tray)
                }
                if !journal.pendingJobs.isEmpty {
                    pendingTray
                        .transition(motion.tray)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
        .task(id: projectionCycleID) { await pulseProjection() }
        .onChange(of: journal.pendingJobs.isEmpty) { empty in
            if empty { expandedQueue = false }
        }
        .background(MacroCanvasBackground())
        // Meal Detail Pop-Up Sheet (includes super-easy Undo button!)
        .sheet(item: $detailPresentation, onDismiss: {
            if mealToFix != nil { showFixAlert = true }
        }) { ctx in
            MealDetailSheet(
                meal: ctx.meal,
                previewJobId: ctx.previewJobId,
                isPreview: ctx.isPreview,
                autoLogged: ctx.autoLogged,
                onConfirm: ctx.isPreview ? {
                    if let jobId = ctx.previewJobId {
                        journal.commitPreview(jobId: jobId)
                    }
                } : nil,
                onDiscard: ctx.isPreview ? {
                    if let jobId = ctx.previewJobId {
                        journal.discardPreview(jobId: jobId)
                    }
                } : nil,
                onFix: { target in
                    scheduleFixPrompt(for: target, previewJobId: ctx.previewJobId)
                },
                onDelete: ctx.isPreview ? nil : { target in
                    journal.removeMeal(target)
                },
                onRepeat: ctx.isPreview ? nil : { target in
                    journal.repeatMeal(target)
                    selectedDayKey = journal.todayKey
                }
            )
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(32)
        }
        // Streak Detail Pop-Up Sheet
        .sheet(isPresented: $showStreakSheet) {
            HomeStreakSheet()
                .environmentObject(journal)
                .macroPanel([.height(264), .large])
        }
        .alert("Fix Estimate", isPresented: $showFixAlert) {
            TextField("e.g., half portion, oat milk, no mayo", text: $fixHintText)
            Button("Re-scan") { submitFixEstimate() }
            Button("Cancel", role: .cancel) { clearFixState() }
        } message: {
            if let meal = mealToFix {
                Text("Tell MacroScan what to adjust for \(meal.displayTitle).")
            } else {
                Text("Tell MacroScan what to adjust in this estimate.")
            }
        }
        .alert("Scan Couldn't Finish", isPresented: failedJobAlertBinding) {
            if !journal.isFirstDayAccess, !subscription.isUnlimited, let failed = journal.firstFailedJob,
               isQuotaError(code: failed.code, message: failed.message) {
                Button("Upgrade") {
                    subscription.presentPaywall(placement: "no-scans-fortune")
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(journal.firstFailedJob?.message ?? String(localized: "Please try again."))
        }
        .onChange(of: journal.activePreviewJob?.job.id) { id in
            if id != nil { selectedDayKey = journal.todayKey }
        }
    }

    // MARK: - Dashboard header

    @ViewBuilder
    private var nativeModeDropdown: some View {
        if #available(iOS 26.0, *) {
            Menu {
                modeMenuItems
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: journal.scanMode.symbolName)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(journal.scanMode.accentColor)
                    Text(modePillTitle)
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .opacity(0.6)
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .tint(.primary)
            .accessibilityLabel("Scan mode \(journal.scanMode.label)")
        } else {
            Menu {
                modeMenuItems
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: journal.scanMode.symbolName)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(journal.scanMode.accentColor)
                    Text(modePillTitle)
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .opacity(0.6)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .macroSurface(in: Capsule())
            }
            .tint(.primary)
        }
    }

    @ViewBuilder
    private var modeMenuItems: some View {
        Picker("Scan Mode", selection: Binding(
            get: { journal.scanMode },
            set: { newMode in
                Haptics.selection()
                journal.setScanMode(newMode)
            }
        )) {
            ForEach(ScanMode.allCases) { mode in
                Label(mode.label, systemImage: mode.symbolName).tag(mode)
            }
        }

        if !subscription.isUnlimited && !journal.isFirstDayAccess {
            Divider()
            Button {
                Haptics.selection()
                subscription.presentPaywall(placement: "mode-menu")
            } label: {
                Label("Unlock Unlimited", systemImage: "plus.circle")
            }
        }
    }

    private var modePillTitle: String {
        if showScanQuotaInPill {
            return "\(journal.scanMode.shortLabel) · \(remainingScansCount)"
        }
        return journal.scanMode.shortLabel
    }

    @ViewBuilder
    private var streakPill: some View {
        if #available(iOS 26.0, *) {
            Button {
                Haptics.selection()
                showStreakSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MacroPalette.flame)
                    Text("\(journal.streak)")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .opacity : .numericText())
                        .foregroundStyle(.primary)
                }
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .tint(.primary)
            .accessibilityLabel(String(localized: "Day streak"))
            .accessibilityValue(journal.streak.formatted())
        } else {
            Button {
                Haptics.selection()
                showStreakSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MacroPalette.flame)
                    Text("\(journal.streak)")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(reduceMotion ? .opacity : .numericText())
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .macroSurface(in: Capsule())
            }
            .buttonStyle(ResponsivePress())
        }
    }

    // MARK: - Week at a Glance (Cal AI Style 7-Day Strip)

    private var weekAtAGlanceStrip: some View {
        HStack(spacing: 4) {
            ForEach(weekDays) { day in
                let isSelected = selectedDayKey == day.dateKey
                Button {
                    guard !isSelected, !day.isFuture else { return }
                    Haptics.tick(major: day.isToday)
                    withAnimation(motion.control) {
                        selectedDayKey = day.dateKey
                    }
                } label: {
                    VStack(spacing: 5) {
                        Text(day.weekdayLabel)
                            .font(.system(size: 11.5, weight: isSelected ? .bold : .medium, design: .rounded))
                            .foregroundStyle(isSelected ? Color.primary : MacroPalette.caption)

                        ZStack {
                            if day.hasMeals {
                                MacroRingView(
                                    progress: day.ratio,
                                    size: 36,
                                    lineWidth: 2.5,
                                    color: .primary
                                ) {
                                    Text(day.dayNumber)
                                        .font(.system(size: 13.5, weight: isSelected ? .bold : .semibold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(.primary)
                                }
                            } else {
                                Circle()
                                    .stroke(
                                        Color.primary.opacity(isSelected ? 0.85 : (colorScheme == .dark ? 0.32 : 0.16)),
                                        style: StrokeStyle(
                                            lineWidth: isSelected ? 2.0 : 1.25,
                                            dash: isSelected ? [] : [3, 3]
                                        )
                                    )
                                    .frame(width: 36, height: 36)

                                Text(day.dayNumber)
                                    .font(.system(size: 13.5, weight: isSelected ? .bold : .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(isSelected ? Color.primary : MacroPalette.caption)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background {
                        if isSelected {
                            Color.clear
                                .macroSurface(in: RoundedRectangle(cornerRadius: 14),
                                              fallback: Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.06),
                                              tint: .white.opacity(0.14))
                                .matchedGeometryEffect(id: "day", in: weekdayHighlight)
                        }
                    }
                }
                .buttonStyle(ResponsivePress())
                .disabled(day.isFuture)
                .accessibilityLabel(day.date.formatted(.dateTime.weekday(.wide).month().day()))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    // MARK: - Calories

    private var calorieSummary: some View {
        let calories = eatenCalories + (projecting ? previewMeal?.calories ?? 0 : 0)
        let showRemaining = hasCalorieGoal && (projecting || !activeDayMeals.isEmpty)
        let primaryNumber = showRemaining ? abs(calorieGoal - calories) : calories
        let caption = showRemaining
            ? (calories > calorieGoal ? String(localized: "calories over") : String(localized: "calories left"))
            : (projecting ? String(localized: "calories") : String(localized: "calories logged"))

        return CalorieReadout(
            label: projecting ? String(localized: "This meal") : selectedDayLabel,
            amount: primaryNumber, goal: calorieGoal, caption: caption,
            progress: calorieRatio,
            readoutOpacity: readoutOpacity,
            impact: previewMeal.map { MealImpact(goal: calorieGoal, before: eatenCalories, meal: $0.calories, after: 0) }
        )
        .padding(.leading, 16)
    }

    // MARK: - Nutrient cards

    private var eatenFiber: Int {
        activeDayMeals.reduce(0) { $0 + $1.fiber }
    }

    private var eatenSodium: Int {
        activeDayMeals.reduce(0) { $0 + $1.sodium }
    }

    private var macroPaginatedSection: some View {
        NutrientPages(selection: $macroPage, height: 126) {
            HStack(spacing: 8) {
                macroCard(
                    name: String(localized: "Protein"),
                    icon: MacroPalette.proteinIcon,
                    color: MacroPalette.protein,
                    eaten: eatenProtein,
                    previewAdd: previewMeal?.protein ?? 0,
                    goal: journal.goals?.proteins ?? 0
                )
                macroCard(
                    name: String(localized: "Carbs"),
                    icon: MacroPalette.carbsIcon,
                    color: MacroPalette.carbs,
                    eaten: eatenCarbs,
                    previewAdd: previewMeal?.carbs ?? 0,
                    goal: journal.goals?.carbohydrates ?? 0
                )
                macroCard(
                    name: String(localized: "Fat"),
                    icon: MacroPalette.fatIcon,
                    color: MacroPalette.fat,
                    eaten: eatenFat,
                    previewAdd: previewMeal?.fat ?? 0,
                    goal: journal.goals?.fats ?? 0
                )
            }
        } secondary: {
            HStack(spacing: 8) {
                let count = activeDayMeals.count
                let fiber = eatenFiber + (previewMeal?.fiber ?? 0)
                let sodium = eatenSodium + (previewMeal?.sodium ?? 0)
                metricCard(
                    valueText: String(localized: "\(projecting ? fiber : eatenFiber)g"),
                    caption: String(localized: "Fiber"), icon: "leaf.arrow.circlepath", color: MacroPalette.protein,
                    ratio: Double(eatenFiber) / 30, preview: Double(fiber) / 30
                )
                metricCard(
                    valueText: String(localized: "\(Self.formatNumber(projecting ? sodium : eatenSodium))mg"),
                    caption: String(localized: "Sodium"), icon: "drop.triangle.fill", color: MacroPalette.fat,
                    ratio: Double(eatenSodium) / 2300, preview: Double(sodium) / 2300
                )
                let displayedCount = count + (projecting ? 1 : 0)
                metricCard(
                    valueText: displayedCount.formatted(),
                    caption: displayedCount == 1 ? String(localized: "Meal") : String(localized: "Meals"),
                    icon: "fork.knife", color: .primary,
                    ratio: Double(count) / 3, preview: previewMeal == nil ? nil : Double(count + 1) / 3
                )
            }
        }
    }

    private func macroCard(
        name: String,
        icon: String,
        color: Color,
        eaten: Int,
        previewAdd: Int,
        goal: Int
    ) -> some View {
        let hasGoal = goal > 0
        let amount = eaten + (projecting ? previewAdd : 0)
        let isOver = hasGoal && amount > goal
        let displayValue = hasGoal ? abs(goal - amount) : amount
        let labelText = hasGoal ? (isOver ? String(localized: "\(name) over") : String(localized: "\(name) left")) : name
        let ratio = hasGoal ? max(0.0, Double(eaten) / Double(goal)) : (eaten > 0 ? 0.35 : 0.0)
        let previewProg: Double? = previewAdd > 0
            ? (hasGoal ? Double(eaten + previewAdd) / Double(goal) : ratio + 0.35)
            : nil

        return metricCard(valueText: String(localized: "\(displayValue)g"), caption: labelText, icon: icon,
                          color: color, ratio: ratio, preview: previewProg)
    }

    private func metricCard(
        valueText: String,
        caption: String,
        icon: String,
        color: Color,
        ratio: Double,
        preview: Double? = nil
    ) -> some View {
        VStack(spacing: 8) {
            MacroRingView(
                progress: ratio,
                previewProgress: preview,
                size: 48,
                lineWidth: 5.2,
                color: color
            ) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(color)
            }

            VStack(spacing: 1) {
                Text(valueText)
                    .opacity(readoutOpacity)
                    .contentTransition(previewMeal != nil || reduceMotion ? .opacity : .numericText())
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Text(caption)
                    .contentTransition(.opacity)
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(MacroPalette.caption)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 4)
                    .frame(height: 30, alignment: .top)
            }
        }
        .padding(.top, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .macroCard(24)
        .accessibilityElement(children: .combine)
    }

    private var pendingTray: some View {
        let jobs = journal.pendingJobs
        let featured = jobs.first(where: { $0.mode != .fast }) ?? jobs.first
        let label = jobs.count == 1 ? String(localized: "Analyzing meal") : String(localized: "Analyzing \(jobs.count) meals")
        return VStack(spacing: 0) {
            Button {
                Haptics.play(expandedQueue ? .settle : .unfold)
                withAnimation(motion.handoff) {
                    expandedQueue.toggle()
                }
            } label: {
                HStack(spacing: 11) {
                    if let featured {
                        ScanActivityIcon(job: featured)
                            .id(featured.id)
                            .transition(motion.blurFade)
                        ScanTrail(job: featured, count: jobs.count)
                            .id("trail-" + featured.id)
                    }
                    Image(systemName: "chevron.up")
                        .font(.caption.bold()).foregroundStyle(MacroPalette.caption)
                        .rotationEffect(.degrees(expandedQueue ? 180 : 0))
                }
                .padding(.leading, 8).padding(.trailing, 17)
                .frame(maxWidth: !expandedQueue ? 304 : nil,
                       minHeight: 62)
                .contentShape(Capsule())
            }
            .buttonStyle(ResponsivePress())
            .accessibilityLabel(featured.map { [$0.mode.label, $0.currentStage.title, jobs.count > 1 ? label : ""].filter { !$0.isEmpty }.joined(separator: ", ") } ?? label)
            .accessibilityHint(expandedQueue ? String(localized: "Hide scans") : String(localized: "Show scans and cancellation controls"))

            if expandedQueue {
                Divider().padding(.horizontal, 16)
                ScrollView(showsIndicators: jobs.count > 3) {
                    VStack(spacing: 0) {
                        ForEach(jobs) { job in
                            HStack(spacing: 12) {
                                ScanActivityIcon(job: job, size: 36, animate: job.id != featured?.id)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(job.label).font(.subheadline).lineLimit(1)
                                    Text(job.currentStage.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Button {
                                    Haptics.impact(.soft)
                                    withAnimation(motion.control) { journal.cancelJob(id: job.id) }
                                } label: {
                                    Image(systemName: "xmark.circle.fill").font(.title3)
                                        .foregroundStyle(MacroPalette.caption).frame(width: 44, height: 44)
                                }
                                .buttonStyle(ResponsivePress())
                                .accessibilityLabel("Cancel scan for \(job.label)")
                            }
                            .padding(.horizontal, 12).frame(height: 52)
                            .transition(motion.row)
                        }
                    }
                }
                .frame(height: CGFloat(min(3, jobs.count)) * 52)
                .padding(.bottom, 4)
                .transition(motion.blurFade)
            }
        }
        .macroSurface(in: RoundedRectangle(cornerRadius: 26), fallback: Color(uiColor: .systemBackground))
        .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
    }

    private func resumePreviewBanner(job: ScanJob, meal: MealEntry) -> some View {
        Button {
            withAnimation(motion.handoff) { dismissedPreviewJobId = nil }
        } label: {
            HStack(spacing: 10) {
                HomeMealThumb(meal: meal, fallback: job.thumbnail, size: 46, cornerRadius: 11)

                VStack(alignment: .leading, spacing: 2) {
                    Text(meal.displayTitle)
                        .font(.system(size: 14.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .allowsTightening(true)
                    Text("Tap to review \(Self.formatNumber(meal.calories)) calories")
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }

                Spacer()

                Text("Review")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(colorScheme == .dark ? .black : .white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.primary))
            }
            .padding(10)
            .macroCard(18)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Recently uploaded

    private func compactMealCard(meal: MealEntry) -> some View {
        let isAutoLogged = journal.recentAutoLoggedId == meal.scanId

        return Button {
            Haptics.selection()
            detailPresentation = MealDetailPresentation(
                meal: meal,
                previewJobId: nil,
                isPreview: false,
                autoLogged: isAutoLogged
            )
        } label: {
            HStack(spacing: 13) {
                HomeMealThumb(meal: meal, fallback: journal.thumbnail(for: meal.scanId), size: 78, cornerRadius: 16)
                VStack(alignment: .leading, spacing: 7) {
                    Text(meal.displayTitle)
                        .font(.system(.headline, design: .rounded))
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .allowsTightening(true)
                        .multilineTextAlignment(.leading)
                    MealMacroAmounts(meal: meal)
                    Text(Self.formatTime(meal.parsedDate))
                        .font(.system(.caption, design: .rounded, weight: .medium))
                        .foregroundStyle(MacroPalette.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .padding(.trailing, 6)
            .macroCard(24)
            .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(ResponsivePress(scale: 0.984))
    }

    // MARK: - Clean Empty Container ("History will appear here")

    private var emptyHistoryPlaceholderCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.54) : Color.secondary.opacity(0.55))

            Text("History will appear here")
                .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                .foregroundStyle(MacroPalette.caption)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .aspectRatio(2.65, contentMode: .fit)
        .macroCard(22)
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(MacroPalette.cardBorder(for: colorScheme), lineWidth: 0.5)
        )
    }

    // MARK: - Fix Estimate Actions

    private func scheduleFixPrompt(for meal: MealEntry, previewJobId: String?) {
        mealToFix = meal
        fixPreviewJobId = previewJobId
        fixHintText = ""
    }

    private func submitFixEstimate() {
        let hint = fixHintText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let meal = mealToFix, !hint.isEmpty else {
            clearFixState()
            return
        }

        let targetPreviewJobId = fixPreviewJobId
        clearFixState()

        let input = meal.correctionInput(hint: hint, mode: journal.scanMode, preview: targetPreviewJobId != nil)
        journal.enqueueMeal(input, subscription: subscription,
                            replacesId: targetPreviewJobId == nil ? meal.scanId : nil,
                            correctingPreviewID: targetPreviewJobId)
        Haptics.impact(.medium)
    }

    private func clearFixState() {
        mealToFix = nil
        fixPreviewJobId = nil
        fixHintText = ""
    }

    private func isQuotaError(code: String?, message: String) -> Bool {
        let normalizedCode = (code ?? "").lowercased()
        if normalizedCode.contains("limit") || normalizedCode.contains("quota") || normalizedCode.contains("paywall") {
            return true
        }
        let lower = message.lowercased()
        return lower.contains("daily limit") || lower.contains("scan limit") || lower.contains("upgrade")
    }

    private static let numberFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    private static let shortWeekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE")
        return f
    }()

    private static let dayNumberFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("d")
        return f
    }()

    private static func formatNumber(_ value: Int) -> String {
        numberFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private static func formatTime(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }
}

// Keep a single stable footprint as tools change and repeat. Only actual activity
// enters the trail. The clock also works against an older, single-response Worker.
private struct ScanTrail: View {
    let job: ScanJob
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize

    private func breadcrumbs(limit: Int) -> some View {
        HStack(spacing: 5) {
            Text(job.mode.shortLabel)
                .font(.system(.caption2, design: .rounded, weight: .semibold))
            ForEach(Array(job.trail.indices.suffix(limit)), id: \.self) { index in
                Image(systemName: "chevron.forward")
                    .font(.system(size: 7, weight: .bold))
                    .opacity(0.65)
                Image(systemName: job.trail[index].symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(index == job.trail.indices.last ? Color.primary : .secondary)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            if count > 1 {
                Text(verbatim: "+\(count - 1)").font(.caption2.bold())
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: limit > 0, vertical: true)
    }

    private var stepTransition: AnyTransition {
        if reduced { return .identity }
        let soften = AppMotion(false).blurFade
        return .asymmetric(insertion: .offset(y: 8).combined(with: soften),
                           removal: .offset(y: -8).combined(with: soften))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(job.currentStage.title)
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.8)
                .id(job.currentStage)
                .transition(stepTransition)
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    breadcrumbs(limit: 3)
                    breadcrumbs(limit: 2)
                }
                breadcrumbs(limit: 0)
            }
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduced ? nil : .spring(response: 0.32, dampingFraction: 0.92), value: job.trail)
        if !typeSize.isAccessibilitySize {
            Text(job.startedAt, style: .timer)
                .monospacedDigit()
                .font(.system(.caption, design: .rounded, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 40, alignment: .trailing)
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct ScanActivityIcon: View {
    let job: ScanJob
    var size: CGFloat = 46
    var animate = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
        ZStack {
            if let image = job.thumbnail {
                photo(image)
                if animate && !reduceMotion && scenePhase == .active {
                    // One continuous pass reveals the evidence, the return pass
                    // restores the original. Stage and thumbnail changes keep phase.
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { clock in
                        let elapsed = max(0, clock.date.timeIntervalSince(job.startedAt))
                        let fraction = 0.5 - 0.5 * cos(elapsed * 2 * .pi / 3.2)
                        let edge = (size + 12) * CGFloat(fraction) - 6
                        ZStack {
                            Group {
                                if let relief = job.scanRelief {
                                    photo(relief).opacity(0.9)
                                } else if let cutout = job.cutout {
                                    photo(cutout)
                                } else {
                                    photo(image).saturation(0).contrast(1.5)
                                        .colorMultiply(Color(red: 0.63, green: 0.94, blue: 1))
                                }
                            }
                            .mask(Rectangle().offset(x: edge - size))
                            Rectangle()
                                .fill(.white)
                                .frame(width: 1.25, height: size)
                                .shadow(color: .cyan, radius: 3)
                                .offset(x: edge - size / 2)
                        }
                        .transaction { $0.animation = nil }
                    }
                }
            } else {
                Color.secondary.opacity(0.1)
                Image(systemName: job.currentStage.symbol).font(.body.weight(.medium))
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.09), lineWidth: 0.75))
        .accessibilityHidden(true)
    }

    private func photo(_ image: UIImage) -> some View {
        Image(uiImage: image).resizable().scaledToFill()
            .frame(width: size, height: size).clipped()
    }
}

// MARK: - Meal review

struct MealPreviewSheet: View {
    @EnvironmentObject var journal: JournalStore

    let job: ScanJob
    let meal: MealEntry
    let onConfirm: () -> Void
    let onDiscard: () -> Void
    let onFix: () -> Void
    let onInspectDetails: () -> Void
    let paused: Bool
    var onDismiss: (() -> Void)? = nil

    @GestureState private var dragOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var calorieGoal: Int { journal.goals?.calories ?? 0 }
    private var eatenCalories: Int { Int(round(journal.todayTotals.calories)) }

    var body: some View {
        VStack(spacing: 16) {
            Capsule().fill(.tertiary).frame(width: 36, height: 5)
                .accessibilityHidden(true)

            HStack(spacing: 8) {
                Button {
                    Haptics.selection()
                    onInspectDetails()
                } label: {
                    HStack(spacing: 14) {
                        HomeMealThumb(meal: meal, fallback: job.thumbnail, size: 76, cornerRadius: 20)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(meal.displayTitle)
                                .roundedFont(19, weight: .bold)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                                .minimumScaleFactor(0.85)
                                .allowsTightening(true)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 5) {
                                Text("\(meal.calories.formatted()) calories")
                                    .roundedFont(16, weight: .semibold)
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                Image(systemName: "chevron.forward").font(.caption2.bold())
                            }
                            .foregroundStyle(MacroPalette.caption)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityHint("View ingredients and nutrition. Pauses auto-add.")

                Button {
                    Haptics.selection()
                    onFix()
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44)
                        .macroSurface(in: Circle(), fallback: Color(uiColor: .tertiarySystemFill))
                }
                .accessibilityLabel("Fix estimate")
            }
            .buttonStyle(ResponsivePress())

            HStack(spacing: 8) {
                nutrient(String(localized: "Protein"), meal.protein, MacroPalette.proteinIcon, MacroPalette.protein)
                nutrient(String(localized: "Carbs"), meal.carbs, MacroPalette.carbsIcon, MacroPalette.carbs)
                nutrient(String(localized: "Fat"), meal.fat, MacroPalette.fatIcon, MacroPalette.fat)
            }

            if calorieGoal > 0 {
                let before = calorieGoal - eatenCalories
                let after = before - meal.calories
                HStack(spacing: 8) {
                    Text(after < 0 ? String(localized: "Over goal") : String(localized: "Calories left"))
                        .foregroundStyle(MacroPalette.caption)
                    Spacer(minLength: 0)
                    if before >= 0 && after >= 0 {
                        Text(before.formatted()).foregroundStyle(MacroPalette.caption)
                        Image(systemName: "arrow.forward").font(.footnote).foregroundStyle(MacroPalette.caption)
                    }
                    Text(after < 0 ? String(localized: "\(abs(after).formatted()) cal") : after.formatted())
                        .fontWeight(.bold)
                }
                .roundedFont(16, weight: .medium)
                .monospacedDigit()
                .padding(.horizontal, 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(after < 0 ? String(localized: "\(abs(after)) calories over goal after adding") : String(localized: "\(before) calories left now, \(after) after adding"))
            }

            HStack(spacing: 10) {
                Button {
                    Haptics.play(.settle)
                    onDiscard()
                } label: {
                    Text("Not now")
                        .roundedFont(16, weight: .semibold)
                        .lineLimit(1)
                        .padding(.horizontal, 20)
                        .frame(height: AutoAddCountdownButton.height)
                        .macroSurface(in: Capsule(), fallback: Color(uiColor: .tertiarySystemFill),
                                      tint: .white.opacity(0.12))
                }
                .accessibilityHint("Closes this estimate without adding it to your journal.")
                AutoAddCountdownButton(jobId: job.id, paused: paused || dragOffset > 0, onConfirm: onConfirm)
            }
            .buttonStyle(ResponsivePress())
            .padding(.top, 2)
        }
        .padding(.top, 10)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .macroFloatingSheetSurface()
        .offset(y: dragOffset)
        .animation(reduceMotion || dragOffset > 0 ? nil : .spring(response: 0.32, dampingFraction: 0.85), value: dragOffset)
        .gesture(
            DragGesture()
                .updating($dragOffset) { value, offset, _ in
                    offset = max(0, value.translation.height)
                }
                .onEnded { value in
                    if value.translation.height > 90 || value.predictedEndTranslation.height > 180 {
                        Haptics.impact(.soft)
                        onDismiss?()
                    }
                }
        )
        .accessibilityAction(.escape) { onDismiss?() }
    }

    private func nutrient(_ name: String, _ grams: Int, _ icon: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(color)
                Text("\(grams)g").monospacedDigit()
            }
            .roundedFont(17, weight: .bold)
            Text(name).roundedFont(13, weight: .medium).foregroundStyle(MacroPalette.caption)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .macroSurface(in: RoundedRectangle(cornerRadius: 17), fallback: Color.primary.opacity(0.055))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(grams) grams")
    }
}

// MARK: - Type a Meal Pop-Up Sheet

struct TypeMealSheet: View {
    @Binding var text: String
    @Binding var scanMode: ScanMode
    let onSubmit: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool

    private let suggestions = [
        String(localized: "2 eggs & avocado toast"),
        String(localized: "Chicken burrito bowl"),
        String(localized: "Iced oat latte"),
        String(localized: "Greek yogurt & berries")
    ]

    private var canSubmit: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Log a meal").font(.title2.bold())
                    Spacer()
                    Menu {
                        Picker("Scan mode", selection: $scanMode) {
                            ForEach(ScanMode.allCases) { mode in
                                Label(mode.label, systemImage: mode.symbolName).tag(mode)
                            }
                        }
                    } label: {
                        Label(scanMode.shortLabel, systemImage: scanMode.symbolName)
                            .font(.subheadline.bold()).padding(.horizontal, 12)
                            .frame(height: 34).macroSurface(in: Capsule(), fallback: Color.primary.opacity(0.06))
                    }
                    PanelCloseButton()
                }
                TextField("What did you eat?", text: $text, prompt: Text("What did you eat?")
                        .foregroundColor(MacroPalette.caption), axis: .vertical)
                    .font(.body).lineLimit(3...4).focused($isFocused)
                    .padding(16)
                    .padding(.trailing, 22)
                    .macroSurface(in: RoundedRectangle(cornerRadius: 20), fallback: Color.primary.opacity(0.055), tint: .white.opacity(0.09))
                    .overlay(alignment: .bottomTrailing) {
                        if !text.isEmpty {
                            Button { text = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(MacroPalette.caption)
                                    .frame(width: 40, height: 40)
                            }
                            .accessibilityLabel("Clear description")
                        }
                    }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions, id: \.self) { sample in
                            Button {
                                Haptics.tick()
                                text = sample
                            } label: {
                                Text(sample).font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 12).frame(height: 36)
                                    .macroSurface(in: Capsule(),
                                                  fallback: Color.primary.opacity(text == sample ? 0.12 : 0.05),
                                                  tint: .white.opacity(text == sample ? 0.18 : 0.08))
                            }
                            .buttonStyle(ResponsivePress())
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.horizontal, -20)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                onSubmit(text)
            } label: {
                Label("Estimate meal", systemImage: "sparkles")
                    .font(.headline)
                    .foregroundStyle(canSubmit ? Color(uiColor: .systemBackground) : .secondary)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(canSubmit ? Color.primary : Color.primary.opacity(0.08), in: Capsule())
            }
            .buttonStyle(ResponsivePress())
            .disabled(!canSubmit)
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
        }
        .animation(AppMotion(reduceMotion).control, value: canSubmit)
        .animation(AppMotion(reduceMotion).control, value: scanMode)
        .onAppear { isFocused = true }
    }
}

struct PanelCloseButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark").font(.system(size: 14, weight: .bold))
                .frame(width: 34, height: 34)
                .macroSurface(in: Circle(), fallback: Color.primary.opacity(0.07))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress()).accessibilityLabel("Close")
    }
}

private struct HomeStreakSheet: View {
    @EnvironmentObject var journal: JournalStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let dayLabels = Calendar.autoupdatingCurrent.veryShortStandaloneWeekdaySymbols
        let completed = journal.weekCompleted
        let weekday = Calendar.current.component(.weekday, from: Date())
        let todayIndex = (weekday + 5) % 7

        VStack(spacing: 18) {
            HStack {
                Text("Streak")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(MacroPalette.caption)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(ResponsivePress())
            }
            .padding(.top, 20)

            HStack(spacing: 14) {
                Image(systemName: "flame.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(.primary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(journal.streak == 1 ? String(localized: "Day streak") + " · 1" : String(localized: "\(journal.streak) day streak"))
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text(verbatim: [String(localized: "Meals logged") + " " + journal.entries.count.formatted(),
                                    String(localized: "Unique foods") + " " + journal.uniqueFoodCount.formatted()]
                            .joined(separator: " · "))
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                ForEach(0..<7, id: \.self) { idx in
                    let done = idx < completed.count ? completed[idx] : false
                    let isToday = idx == todayIndex
                    VStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(done ? Color.primary : Color.primary.opacity(0.07))
                                .frame(width: 34, height: 34)
                            if done {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(colorScheme == .dark ? .black : .white)
                            } else if isToday {
                                Circle()
                                    .strokeBorder(Color.primary, lineWidth: 1.75)
                                    .frame(width: 34, height: 34)
                            }
                        }
                        Text(dayLabels[(idx + 1) % dayLabels.count])
                            .font(.system(size: 12, weight: isToday ? .bold : .medium, design: .rounded))
                            .foregroundStyle(isToday ? Color.primary : MacroPalette.caption)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(14)
            .macroCard(20)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)

    }
}

struct MealMacroAmounts: View {
    let meal: MealEntry

    var body: some View {
        HStack(spacing: 12) {
            macroAmount(String(localized: "Protein"), MacroPalette.proteinIcon, MacroPalette.protein, meal.protein)
            macroAmount(String(localized: "Carbs"), MacroPalette.carbsIcon, MacroPalette.carbs, meal.carbs)
            macroAmount(String(localized: "Fat"), MacroPalette.fatIcon, MacroPalette.fat, meal.fat)
        }
    }

    private func macroAmount(_ name: String, _ symbol: String, _ color: Color, _ grams: Int) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(color)
            Text("\(grams)g").monospacedDigit()
        }
        .font(.system(.subheadline, design: .rounded, weight: .semibold))
        .lineLimit(1).minimumScaleFactor(0.72)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(grams) grams")
    }
}

// MARK: - Cached Meal Thumbnail

struct HomeMealThumb: View {
    let meal: MealEntry
    let fallback: UIImage?
    let size: CGFloat
    let cornerRadius: CGFloat

    @State private var decoded: UIImage?

    var body: some View {
        Group {
            if let img = decoded ?? fallback {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.primary.opacity(0.06)
                    Image(systemName: meal.hadBarcode == true ? "barcode.viewfinder" : "fork.knife")
                        .font(.system(size: size * 0.34, weight: .medium))
                        .foregroundStyle(MacroPalette.caption)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: meal.scanId + (meal.artwork?.selected == true ? "-alternate" : "")) {
            guard fallback == nil, meal.nutrients.details?.isTextDescription != true,
                  let uri = meal.imageUri, !uri.isEmpty else {
                decoded = nil
                return
            }
            let entry = meal
            let image = await Task.detached(priority: .userInitiated) {
                entry.decodedImage()?.preparingThumbnail(of: CGSize(width: 360, height: 360))
            }.value
            if !Task.isCancelled { decoded = image }
        }
    }
}
