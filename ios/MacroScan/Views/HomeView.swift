import PhotosUI
import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject var journal: JournalStore
    @EnvironmentObject var subscription: SubscriptionManager
    @Binding var selectedTab: AppTab
    let reviewMeal: MealEntry?
    let reviewPaused: Bool
    let mealNS: Namespace.ID
    @Namespace private var detailNS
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
    @State private var selectedDayKey: String = AppDateKey.key(for: Date())
    @State private var macroPage: Int = 0
    @State private var expandedQueue = false
    @State private var mealToFix: MealEntry?
    @State private var fixPreviewJobId: String?
    @State private var fixHintText = ""
    @State private var showFixAlert = false

    init(
        selectedTab: Binding<AppTab>,
        reviewMeal: MealEntry?,
        reviewPaused: Bool,
        mealNS: Namespace.ID,
        dismissedPreviewJobId: Binding<String?>,
        onOpenCamera: @escaping () -> Void,
        onOpenManual: @escaping () -> Void = {},
        onOpenCircle: @escaping (UIImage) -> Void,
        onOpenHistory: @escaping () -> Void = {}
    ) {
        self._selectedTab = selectedTab
        self.reviewMeal = reviewMeal
        self.reviewPaused = reviewPaused
        self.mealNS = mealNS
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
        if isViewingToday { return "Today" }
        let cal = Calendar.current
        if let yesterday = cal.date(byAdding: .day, value: -1, to: Date()),
           AppDateKey.key(for: yesterday) == selectedDayKey {
            return "Yesterday"
        }
        if let match = weekDays.first(where: { $0.dateKey == selectedDayKey }) {
            return Self.shortWeekdayFormatter.string(from: match.date)
        }
        return "Today"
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
        guard hasCalorieGoal else { return eatenCalories > 0 ? 1.0 : 0.0 }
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
        dimProjection && projectionCycleID != nil ? 0.54 : 1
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

    private var caloriePreviewProgress: Double? {
        guard let preview = previewMeal, preview.calories > 0 else { return nil }
        guard hasCalorieGoal else { return calorieRatio + 0.35 }
        return max(0.0, Double(eatenCalories + preview.calories) / Double(calorieGoal))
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
                }
            )
            .zoomFrom(ctx.meal.scanId, in: detailNS, reduced: reduceMotion)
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
            if let failed = journal.firstFailedJob,
               isQuotaError(code: failed.code, message: failed.message) {
                Button("Upgrade") {
                    journal.cancelJob(id: failed.id)
                    subscription.presentPaywall(placement: "no-scans-fortune")
                }
            }
            Button("OK", role: .cancel) {
                if let failed = journal.firstFailedJob {
                    journal.cancelJob(id: failed.id)
                }
            }
        } message: {
            Text(journal.firstFailedJob?.message ?? "Please try again.")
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
                .background(Capsule().fill(MacroPalette.cardSurface(for: colorScheme)))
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

        if !subscription.isUnlimited {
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
            .accessibilityLabel("\(journal.streak) day streak")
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
                .background(Capsule().fill(MacroPalette.cardSurface(for: colorScheme)))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Week at a Glance (Cal AI Style 7-Day Strip)

    private var weekAtAGlanceStrip: some View {
        HStack(spacing: 4) {
            ForEach(weekDays) { day in
                let isSelected = selectedDayKey == day.dateKey
                Button {
                    guard !isSelected else { return }
                    Haptics.tick(major: day.isToday)
                    withAnimation(motion.control) {
                        selectedDayKey = day.dateKey
                    }
                } label: {
                    VStack(spacing: 5) {
                        Text(day.weekdayLabel)
                            .font(.system(size: 11.5, weight: isSelected ? .bold : .medium, design: .rounded))
                            .foregroundStyle(isSelected ? .primary : .secondary)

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
                                        Color.primary.opacity(isSelected ? 0.85 : 0.16),
                                        style: StrokeStyle(
                                            lineWidth: isSelected ? 2.0 : 1.25,
                                            dash: isSelected ? [] : [3, 3]
                                        )
                                    )
                                    .frame(width: 36, height: 36)

                                Text(day.dayNumber)
                                    .font(.system(size: 13.5, weight: isSelected ? .bold : .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(isSelected ? .primary : .secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                                .matchedGeometryEffect(id: "day", in: weekdayHighlight)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Calories

    private var calorieSummary: some View {
        let calories = eatenCalories + (projecting ? previewMeal?.calories ?? 0 : 0)
        let showRemaining = hasCalorieGoal && (projecting || !activeDayMeals.isEmpty)
        let primaryNumber = showRemaining ? abs(calorieGoal - calories) : calories
        let caption = showRemaining
            ? (calories > calorieGoal ? "calories over" : "calories left")
            : (projecting ? "calories" : "calories logged")

        return CalorieReadout(
            label: projecting ? "If added" : selectedDayLabel,
            amount: primaryNumber, goal: calorieGoal, caption: caption,
            progress: calorieRatio, preview: caloriePreviewProgress,
            readoutOpacity: readoutOpacity
        )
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
                    name: "Protein",
                    icon: MacroPalette.proteinIcon,
                    color: MacroPalette.protein,
                    eaten: eatenProtein,
                    previewAdd: previewMeal?.protein ?? 0,
                    goal: journal.goals?.proteins ?? 0
                )
                macroCard(
                    name: "Carbs",
                    icon: MacroPalette.carbsIcon,
                    color: MacroPalette.carbs,
                    eaten: eatenCarbs,
                    previewAdd: previewMeal?.carbs ?? 0,
                    goal: journal.goals?.carbohydrates ?? 0
                )
                macroCard(
                    name: "Fat",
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
                    valueText: "\(projecting ? fiber : eatenFiber)g",
                    caption: "Fiber", icon: "leaf.arrow.circlepath", color: MacroPalette.protein,
                    ratio: Double(eatenFiber) / 30, preview: Double(fiber) / 30
                )
                metricCard(
                    valueText: "\(Self.formatNumber(projecting ? sodium : eatenSodium))mg",
                    caption: "Sodium", icon: "drop.triangle.fill", color: MacroPalette.fat,
                    ratio: Double(eatenSodium) / 2300, preview: Double(sodium) / 2300
                )
                let displayedCount = count + (projecting ? 1 : 0)
                metricCard(
                    valueText: "\(displayedCount)",
                    caption: displayedCount == 1 ? "Meal" : "Meals",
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
        let labelText = hasGoal ? (isOver ? "\(name) over" : "\(name) left") : name
        let ratio = hasGoal ? max(0.0, Double(eaten) / Double(goal)) : (eaten > 0 ? 0.35 : 0.0)
        let previewProg: Double? = previewAdd > 0
            ? (hasGoal ? Double(eaten + previewAdd) / Double(goal) : ratio + 0.35)
            : nil

        return metricCard(valueText: "\(displayValue)g", caption: labelText, icon: icon,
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
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MacroPalette.cardSurface(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var pendingTray: some View {
        let jobs = journal.pendingJobs
        let label = jobs.count == 1 ? "Analyzing meal" : "Analyzing \(jobs.count) meals"
        return VStack(spacing: 0) {
            Button {
                Haptics.play(expandedQueue ? .settle : .unfold)
                withAnimation(motion.handoff) {
                    expandedQueue.toggle()
                }
            } label: {
                HStack(spacing: 11) {
                    if let first = jobs.first {
                        ScanActivityIcon(job: first)
                            .mealTransfer(first.id, in: mealNS, reduced: reduceMotion)
                            .id(first.id)
                            .transition(motion.blurFade)
                    }
                    Text(label).font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .contentTransition(.numericText())
                    if expandedQueue { Spacer(minLength: 0) }
                    Image(systemName: "chevron.up")
                        .font(.caption.bold()).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expandedQueue ? 180 : 0))
                }
                .padding(.leading, 8).padding(.trailing, 17)
                .frame(minHeight: 52).contentShape(Capsule())
            }
            .buttonStyle(ResponsivePress())
            .accessibilityLabel(label)
            .accessibilityHint(expandedQueue ? "Hide scans" : "Show scans and cancellation controls")

            if expandedQueue {
                Divider().padding(.horizontal, 16)
                ScrollView(showsIndicators: jobs.count > 3) {
                    VStack(spacing: 0) {
                        ForEach(jobs) { job in
                            HStack(spacing: 12) {
                                if let image = job.thumbnail {
                                    Image(uiImage: image).resizable().scaledToFill().grayscale(1)
                                        .frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 11))
                                } else {
                                    Image(systemName: "text.alignleft").frame(width: 36)
                                }
                                Text(job.label).font(.subheadline).lineLimit(1)
                                Spacer(minLength: 0)
                                Button {
                                    Haptics.impact(.soft)
                                    withAnimation(motion.control) { journal.cancelJob(id: job.id) }
                                } label: {
                                    Image(systemName: "xmark.circle.fill").font(.title3)
                                        .foregroundStyle(.secondary).frame(width: 44, height: 44)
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
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 26))
        .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
    }

    private func resumePreviewBanner(job: ScanJob, meal: MealEntry) -> some View {
        Button {
            Haptics.selection()
            withAnimation(motion.handoff) { dismissedPreviewJobId = nil }
        } label: {
            HStack(spacing: 10) {
                HomeMealThumb(meal: meal, fallback: job.thumbnail, size: 46, cornerRadius: 11)
                    .mealTransfer(job.id, in: mealNS, reduced: reduceMotion)

                VStack(alignment: .leading, spacing: 2) {
                    Text(meal.displayTitle)
                        .font(.system(size: 14.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("Tap to review \(Self.formatNumber(meal.calories)) calories")
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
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
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(MacroPalette.cardSurface(for: colorScheme))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Recently uploaded

    private func compactMealCard(meal: MealEntry) -> some View {
        let isAutoLogged = journal.recentAutoLoggedId == meal.scanId
        let goals = journal.goals

        return Button {
            Haptics.selection()
            detailPresentation = MealDetailPresentation(
                meal: meal,
                previewJobId: nil,
                isPreview: false,
                autoLogged: isAutoLogged
            )
        } label: {
            HStack(spacing: 0) {
                HomeMealThumb(meal: meal, fallback: journal.thumbnail(for: meal.scanId), size: 108, cornerRadius: 0)
                    .mealTransfer(meal.scanId, in: mealNS, reduced: reduceMotion)

                VStack(alignment: .leading, spacing: 7) {
                    Text(meal.displayTitle)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(MacroPalette.flame)
                        Text("\(Self.formatNumber(meal.calories)) calories")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)

                        Spacer(minLength: 4)

                        Text(Self.formatTime(meal.parsedDate))
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    // % of each daily goal this meal took up
                    HStack(spacing: 14) {
                        macroShareChip(
                            icon: MacroPalette.proteinIcon,
                            color: MacroPalette.protein,
                            grams: meal.protein,
                            goal: goals?.proteins ?? 0
                        )
                        macroShareChip(
                            icon: MacroPalette.carbsIcon,
                            color: MacroPalette.carbs,
                            grams: meal.carbs,
                            goal: goals?.carbohydrates ?? 0
                        )
                        macroShareChip(
                            icon: MacroPalette.fatIcon,
                            color: MacroPalette.fat,
                            grams: meal.fat,
                            goal: goals?.fats ?? 0
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
            }
            .frame(minHeight: 108)
            .background(MacroPalette.cardSurface(for: colorScheme))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(ResponsivePress())
        .zoomSource(meal.scanId, in: detailNS)
    }

    private func macroShareChip(icon: String, color: Color, grams: Int, goal: Int) -> some View {
        let label: String = if goal > 0 {
            "\(Int(round(Double(grams) / Double(goal) * 100)))%"
        } else {
            "\(grams)g"
        }

        return HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
            Text(label)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Clean Empty Container ("History will appear here")

    private var emptyHistoryPlaceholderCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.secondary.opacity(0.55))

            Text("History will appear here")
                .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 205)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(MacroPalette.cardSurface(for: colorScheme))
        )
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

        let decodedImage = meal.decodedImage()
        let isTextOnly = decodedImage == nil || meal.nutrients.details?.isTextDescription == true
        let input = ScanInput(
            image: isTextOnly ? nil : decodedImage,
            description: isTextOnly ? meal.productName : nil,
            hint: hint,
            selection: meal.scanMetadata?.selection ?? "all",
            mode: journal.scanMode,
            preview: targetPreviewJobId != nil ? journal.previewBeforeLogging : false
        )

        if let targetPreviewJobId {
            journal.discardPreview(jobId: targetPreviewJobId)
            journal.enqueueMeal(input, subscription: subscription, replacesId: nil)
        } else {
            journal.enqueueMeal(input, subscription: subscription, replacesId: meal.scanId)
        }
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
        f.dateFormat = "EEE"
        return f
    }()

    private static let dayNumberFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "d"
        return f
    }()

    private static func formatNumber(_ value: Int) -> String {
        numberFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private static func formatTime(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }
}

private extension View {
    @ViewBuilder
    func mealTransfer(_ id: String, in namespace: Namespace.ID, reduced: Bool) -> some View {
        if reduced { self }
        else { matchedGeometryEffect(id: id, in: namespace, properties: .position) }
    }
}

private struct ScanActivityIcon: View {
    let job: ScanJob
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false

    var body: some View {
        ZStack {
            if let image = job.thumbnail {
                Image(uiImage: image).resizable().scaledToFill().grayscale(1)
                    .frame(width: 28, height: 28).clipShape(Circle())
            } else {
                Image(systemName: "fork.knife").font(.footnote.bold())
            }
            Circle().stroke(Color.secondary.opacity(0.18), lineWidth: 2)
            Circle().trim(from: 0, to: 0.32)
                .stroke(Color.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(rotating && !reduceMotion ? 360 : 0))
                .animation(reduceMotion ? nil : .linear(duration: 1.2).repeatForever(autoreverses: false), value: rotating)
        }
        .frame(width: 34, height: 34)
        .onAppear { rotating = true }
        .accessibilityHidden(true)
    }
}

// MARK: - Meal review

struct MealPreviewSheet: View {
    @EnvironmentObject var journal: JournalStore

    let mealNS: Namespace.ID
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
                            .mealTransfer(job.id, in: mealNS, reduced: reduceMotion)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(meal.displayTitle)
                                .roundedFont(19, weight: .bold)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 5) {
                                Text("\(meal.calories.formatted()) calories")
                                    .roundedFont(16, weight: .semibold)
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                Image(systemName: "chevron.right").font(.caption2.bold())
                            }
                            .foregroundStyle(.secondary)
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
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                }
                .accessibilityLabel("Fix estimate")
            }
            .buttonStyle(ResponsivePress())

            HStack(spacing: 8) {
                nutrient("Protein", meal.protein, MacroPalette.proteinIcon, MacroPalette.protein)
                nutrient("Carbs", meal.carbs, MacroPalette.carbsIcon, MacroPalette.carbs)
                nutrient("Fat", meal.fat, MacroPalette.fatIcon, MacroPalette.fat)
            }

            if calorieGoal > 0 {
                let before = calorieGoal - eatenCalories
                let after = before - meal.calories
                HStack(spacing: 8) {
                    Text(after < 0 ? "Over goal" : "Calories left")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if before >= 0 && after >= 0 {
                        Text(before.formatted()).foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").font(.footnote).foregroundStyle(.secondary)
                    }
                    Text(after < 0 ? "\(abs(after).formatted()) cal" : after.formatted())
                        .fontWeight(.bold)
                }
                .roundedFont(16, weight: .medium)
                .monospacedDigit()
                .padding(.horizontal, 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(after < 0 ? "\(abs(after)) calories over goal after adding" : "\(before) calories left now, \(after) after adding")
            }

            HStack(spacing: 10) {
                Button {
                    Haptics.impact(.light)
                    onDiscard()
                } label: {
                    Text("Not now")
                        .roundedFont(16, weight: .semibold)
                        .lineLimit(1)
                        .padding(.horizontal, 20)
                        .frame(height: AutoAddCountdownButton.height)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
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
            Text(name).roundedFont(13, weight: .medium).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 17))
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
        "2 eggs & avocado toast",
        "Chicken burrito bowl",
        "Iced oat latte",
        "Greek yogurt & berries"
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
                            .frame(height: 34).background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    PanelCloseButton()
                }
                TextField("What did you eat?", text: $text, axis: .vertical)
                    .font(.body).lineLimit(3...4).focused($isFocused)
                    .padding(16)
                    .padding(.trailing, 22)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 20))
                    .overlay(alignment: .bottomTrailing) {
                        if !text.isEmpty {
                            Button { text = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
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
                                    .background(Color.primary.opacity(text == sample ? 0.12 : 0.05), in: Capsule())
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
                .background(Color.primary.opacity(0.07), in: Circle())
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
        let dayLabels = ["M", "T", "W", "T", "F", "S", "S"]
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
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 20)

            HStack(spacing: 14) {
                Image(systemName: "flame.fill")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(.primary)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(journal.streak) day streak")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("\(journal.entries.count) meals logged · \(journal.uniqueFoodCount) unique foods")
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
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
                        Text(dayLabels[idx])
                            .font(.system(size: 12, weight: isToday ? .bold : .medium, design: .rounded))
                            .foregroundStyle(isToday ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(MacroPalette.cardSurface(for: colorScheme))
            )

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)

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
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: meal.scanId) {
            guard fallback == nil, meal.nutrients.details?.isTextDescription != true,
                  let uri = meal.imageUri, !uri.isEmpty else {
                decoded = nil
                return
            }
            let entry = meal
            decoded = await Task.detached(priority: .userInitiated) {
                entry.decodedImage()?.preparingThumbnail(of: CGSize(width: 360, height: 360))
            }.value
        }
    }
}
