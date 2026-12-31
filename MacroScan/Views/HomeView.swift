import PhotosUI
import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject var journal: JournalStore
    @EnvironmentObject var subscription: SubscriptionManager
    @Binding var selectedTab: AppTab
    let arrivingFromSetup: Bool
    let reviewMeal: MealEntry?
    let reviewPaused: Bool
    let canPresentScanResponse: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var dimProjection = false
    private var motion: AppMotion { AppMotion(reduceMotion) }
    let onOpenCamera: () -> Void
    let onOpenManual: () -> Void
    let onOpenCircle: (UIImage) -> Void
    let onOpenHistory: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    @State private var detailPresentation: MealDetailPresentation?
    @State private var inspectedDebugID: String?
    @Binding var dismissedPreviewJobId: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var weekdayHighlight
    @State private var showStreakSheet = false
    @Binding var selectedDayKey: String
    @State private var macroPage: Int = 0
    @State private var expandedQueue = false
    @State private var pendingFix: MealCorrection?
    @State private var correction: MealCorrection?

    init(
        selectedTab: Binding<AppTab>,
        arrivingFromSetup: Bool = false,
        selectedDayKey: Binding<String>,
        reviewMeal: MealEntry?,
        reviewPaused: Bool,
        canPresentScanResponse: Bool,
        dismissedPreviewJobId: Binding<String?>,
        onOpenCamera: @escaping () -> Void,
        onOpenManual: @escaping () -> Void = {},
        onOpenCircle: @escaping (UIImage) -> Void,
        onOpenHistory: @escaping () -> Void = {}
    ) {
        self._selectedTab = selectedTab
        self.arrivingFromSetup = arrivingFromSetup
        self._selectedDayKey = selectedDayKey
        self.reviewMeal = reviewMeal
        self.reviewPaused = reviewPaused
        self.canPresentScanResponse = canPresentScanResponse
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
        !subscription.isUnlimited
    }

    private var availableForResponse: Bool {
        canPresentScanResponse && detailPresentation == nil && inspectedDebugID == nil && correction == nil &&
            pendingFix == nil && !showStreakSheet
    }

    private var failedJobAlertBinding: Binding<Bool> {
        let id = journal.firstFailedJob?.id
        return Binding(get: { availableForResponse && journal.pendingQuestion == nil && id != nil },
                       set: { if !$0, let id { journal.cancelJob(id: id) } })
    }

    private var questionBinding: Binding<Bool> {
        let id = journal.pendingQuestion?.id
        return Binding(get: { availableForResponse && id != nil },
                       set: { if !$0, let id { journal.cancelJob(id: id) } })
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
        let offset = AppDateKey.indexInWeek(today, calendar: cal)
        guard let weekStart = cal.date(byAdding: .day, value: -offset, to: today) else { return [] }
        let goal = Double(max(1, calorieGoal))

        return (0..<7).compactMap { offset in
            guard let d = cal.date(byAdding: .day, value: offset, to: weekStart) else { return nil }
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
                if subscription.scanDebugEnabled {
                    debugHeaderButton(record: journal.latestDebugRecord)
                }
                nativeModeDropdown
                streakPill
            }
            .animation(motion.control, value: journal.scanMode)
            .animation(motion.control, value: journal.streak)
            .setupEntrance(0, enabled: arrivingFromSetup)
            VStack(alignment: .leading, spacing: 0) {
                weekAtAGlanceStrip.padding(.top, 14)
                    .setupEntrance(1, enabled: arrivingFromSetup)
                calorieSummary.padding(.top, 10)
                    .setupEntrance(2, enabled: arrivingFromSetup)
                macroPaginatedSection.padding(.top, 25)
                    .setupEntrance(3, enabled: arrivingFromSetup)
                if !canStartFirstMeal {
                    Text("Recently uploaded")
                        .font(.system(size: 17.5, weight: .bold, design: .rounded))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 25)
                        .padding(.bottom, 12)
                        .setupEntrance(4, enabled: arrivingFromSetup)
                }

                LazyVStack(spacing: 12) {
                    if canStartFirstMeal {
                        FirstMealAction(openCamera: onOpenCamera)
                            .padding(.top, 10)
                            .transition(motion.blurFade)
                    } else if activeDayMeals.isEmpty {
                        emptyHistoryPlaceholderCard.transition(motion.blurFade)
                    }
                    ForEach(activeDayMeals) { meal in
                        compactMealCard(meal: meal)
                            .transition(motion.row)
                    }
                }
                .setupEntrance(5, enabled: arrivingFromSetup)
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
                if journal.pendingJobs.contains(where: { !$0.inlineEdit }) {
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
            correction = pendingFix
            pendingFix = nil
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
                    pendingFix = MealCorrection(meal: target, previewID: ctx.previewJobId)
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
        .sheet(isPresented: Binding(
            get: { inspectedDebugID != nil },
            set: { if !$0 { inspectedDebugID = nil } }
        )) {
            if let id = inspectedDebugID {
                ScanDebugSheet(recordID: id)
                    .environmentObject(journal)
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(32)
            }
        }
        .mealCorrectionSheet($correction)
        .sheet(isPresented: questionBinding) { MealQuestionSheet() }
        .alert("Scan Couldn't Finish", isPresented: failedJobAlertBinding, presenting: journal.firstFailedJob) { failed in
            if !subscription.isUnlimited, isQuotaError(code: failed.code, message: failed.message) {
                Button("Upgrade") { subscription.presentPaywall(placement: "no-scans-fortune") }
            }
            Button("OK", role: .cancel) {}
        } message: { failed in
            Text(verbatim: failed.message)
        }
        .onChange(of: journal.activePreviewJob?.job.id) { id in
            if id != nil { selectedDayKey = journal.todayKey }
        }
    }

    // MARK: - Dashboard header

    private func debugHeaderButton(record: ScanDebugRecord?) -> some View {
        Button {
            Haptics.selection()
            inspectedDebugID = record?.id ?? ""
        } label: {
            Image(systemName: "cube.transparent")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(record?.hasAnyDepthVisual == true ? MacroPalette.protein : .primary)
                .frame(width: 36, height: 36)
                .macroGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(ResponsivePress())
        .accessibilityLabel("Scan Inspector")
        .accessibilityIdentifier("home.debug")
    }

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
                journal.chooseMode(newMode, subscription: subscription)
            }
        )) {
            ForEach(ScanMode.allCases) { mode in
                Label(mode.label, systemImage: subscription.menuSymbol(for: mode)).tag(mode)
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
            return "\(journal.scanMode.shortLabel) · \(remainingScansCount.formatted())"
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
        let caption = projecting ? String(localized: "If added") : String(localized: "calories logged")

        return CalorieReadout(
            label: projecting ? String(localized: "This meal") : selectedDayLabel,
            amount: calories, goal: calorieGoal, caption: caption,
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
        let jobs = journal.pendingJobs.filter { !$0.inlineEdit }
        let featured = jobs.first(where: { $0.mode != .fast }) ?? jobs.first
        let label = jobs.count == 1 ? String(localized: "Analyzing meal") : String(localized: "Analyzing \(jobs.count) meals")
        return VStack(spacing: 0) {
            Button {
                Haptics.play(expandedQueue ? .settle : .unfold)
                withAnimation(motion.handoff) {
                    expandedQueue.toggle()
                }
            } label: {
                if let featured {
                    ScanProgressHeader(job: featured, count: jobs.count, expanded: expandedQueue)
                }
            }
            .buttonStyle(ResponsivePress())
            .accessibilityLabel(featured.map { [$0.provisionalTitle ?? "", $0.mode.label, $0.currentStage.title, jobs.count > 1 ? label : ""].filter { !$0.isEmpty }.joined(separator: ", ") } ?? label)
            .accessibilityHint(expandedQueue ? String(localized: "Hide scans") : String(localized: "Show scans and cancellation controls"))

            if expandedQueue {
                Divider().padding(.horizontal, 16)
                ScrollView(showsIndicators: jobs.count > 3) {
                    VStack(spacing: 0) {
                        ForEach(jobs) { job in
                            HStack(spacing: 12) {
                                ScanActivityIcon(job: job, size: 36, showsRing: false)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(job.provisionalTitle ?? job.label).font(.subheadline).lineLimit(1)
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
                                .accessibilityLabel("Cancel scan for \(job.provisionalTitle ?? job.label)")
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
        .scanTraySurface()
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

    private var canStartFirstMeal: Bool {
        isViewingToday && journal.entries.isEmpty && journal.pendingJobs.isEmpty && reviewMeal == nil &&
            journal.activePreviewJob == nil
    }

    private var emptyHistoryPlaceholderCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.54) : Color.secondary.opacity(0.55))

            Text("No meals logged yet")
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

extension View {
    func scanTraySurface() -> some View {
        self
            .macroSurface(in: RoundedRectangle(cornerRadius: 26), fallback: Color(uiColor: .systemBackground))
            .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
    }
}

// Practice uses the same compact progress view, without a queue to expand.
struct ScanProgressHeader: View {
    let job: ScanJob
    var count = 1
    var expanded: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                ScanActivityIcon(job: job)
                    .id(job.id)
                    .transition(AppMotion(reduced).blurFade)
            }
            .frame(width: 40, height: 40)
            ScanTrail(job: job, count: count)
                .id("trail-" + job.id)
            if let expanded {
                Image(systemName: "chevron.up")
                    .font(.caption.bold()).foregroundStyle(MacroPalette.caption)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
        }
        .padding(.leading, 8).padding(.trailing, 17)
        .frame(maxWidth: expanded == true ? nil : 268, minHeight: 62)
        .multilineTextAlignment(.leading)
        .contentShape(Capsule())
    }
}

// Keep a single stable footprint as tools change and repeat. Only actual activity
// enters the trail. Give each new action time to read before returning to the name.
private struct ScanTrail: View {
    let job: ScanJob
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var showingAction = true

    private var headline: String {
        showingAction ? job.currentStage.title : (job.provisionalTitle ?? job.currentStage.title)
    }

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
                Text((count - 1).formatted(.number.sign(strategy: .always()))).font(.caption2.bold())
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
            Text(verbatim: headline)
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.8)
                .id(headline)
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
        .animation(reduced ? nil : AppMotion(false).control, value: headline)
        .animation(reduced ? nil : .spring(response: 0.32, dampingFraction: 0.92), value: job.trail)
        .task(id: job.trail) {
            showingAction = true
            do { try await Task.sleep(for: .milliseconds(1250)) } catch { return }
            showingAction = false
        }
    }
}

private struct ScanActivityIcon: View {
    let job: ScanJob
    var size: CGFloat = 40
    var showsRing = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var spinning = false

    private var shouldSpin: Bool {
        showsRing && !reduceMotion && scenePhase == .active
    }

    var body: some View {
        let side = showsRing ? size - 8 : size
        ZStack {
            if let image = job.thumbnail {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: side, height: side)
                    .clipShape(Circle())
            } else {
                Image(systemName: job.currentStage.symbol).font(.body.weight(.medium))
            }
            if showsRing {
                Circle().strokeBorder(Color.secondary.opacity(0.18), lineWidth: 2)
                Circle().inset(by: 1).trim(from: 0, to: 0.32)
                    .stroke(Color.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(spinning ? 360 : 0))
                    .animation(spinning ? .linear(duration: 1.2).repeatForever(autoreverses: false) : nil,
                               value: spinning)
            }
        }
        .frame(width: size, height: size)
        .onAppear { spinning = shouldSpin }
        .onChange(of: shouldSpin) { spinning = $0 }
        .accessibilityHidden(true)
    }
}

// MARK: - Meal review

struct MealPreviewSheet: View {
    let job: ScanJob
    let meal: MealEntry
    let onConfirm: () -> Void
    let onDiscard: () -> Void
    let onFix: () -> Void
    let onInspectDetails: () -> Void
    let paused: Bool
    var impact: MealImpact? = nil
    var debugRecord: ScanDebugRecord? = nil
    var onInspectDebug: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @GestureState private var dragOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                    Text("Edit")
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .padding(.horizontal, 14)
                        .frame(minWidth: 54, minHeight: 44)
                        .macroSurface(in: Capsule(), fallback: Color(uiColor: .tertiarySystemFill))
                }
                .accessibilityLabel("Fix estimate")
            }
            .buttonStyle(ResponsivePress())

            HStack(spacing: 8) {
                nutrient(String(localized: "Protein"), meal.protein, MacroPalette.proteinIcon, MacroPalette.protein)
                nutrient(String(localized: "Carbs"), meal.carbs, MacroPalette.carbsIcon, MacroPalette.carbs)
                nutrient(String(localized: "Fat"), meal.fat, MacroPalette.fatIcon, MacroPalette.fat)
            }

            if let impact, impact.goal > 0 {
                previewBalance(impact)
            }

            if let debugRecord, let onInspectDebug {
                Button {
                    Haptics.selection()
                    onInspectDebug()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "cube.transparent")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(debugRecord.hasAnyDepthVisual ? MacroPalette.protein : MacroPalette.fat)
                        Text(verbatim: "Depth & Inputs")
                            .roundedFont(13.5, weight: .bold)
                        Text(verbatim: "· \(debugRecord.shortDepthBadge)")
                            .roundedFont(13, weight: .semibold)
                            .foregroundStyle(MacroPalette.caption)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward")
                            .font(.caption2.bold())
                            .foregroundStyle(MacroPalette.caption)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .macroSurface(in: Capsule(), fallback: Color.primary.opacity(0.06))
                }
                .buttonStyle(ResponsivePress())
                .accessibilityIdentifier("preview.debug")
                .accessibilityHint("Inspect depth map and prediction inputs. Pauses auto-add.")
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

    private func previewBalance(_ impact: MealImpact) -> some View {
        let remaining = impact.remaining
        let result = remaining < 0
            ? String(localized: "\(abs(remaining).formatted()) calories over")
            : String(localized: "\(remaining.formatted()) calories left")
        return ViewThatFits(in: .horizontal) {
            if remaining >= 0 {
                HStack(spacing: 8) {
                    Text("Calories left").foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text((impact.goal - impact.before - impact.after).formatted()).foregroundStyle(.secondary)
                    Image(systemName: "arrow.forward").font(.footnote.bold()).foregroundStyle(.secondary)
                    Text(remaining.formatted()).font(.system(.title3, design: .rounded, weight: .bold))
                }
                .lineLimit(1)
            }
            Text(result).multilineTextAlignment(.center)
        }
        .font(.system(.body, design: .rounded, weight: .semibold))
        .monospacedDigit()
        .padding(.horizontal, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("If added"))
        .accessibilityValue(Text(result))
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

// One sheet handles a batch in order. Preserve the original image or phrase
// so a follow-up can never feel detached from the meal it belongs to.
private struct MealQuestionSheet: View {
    @EnvironmentObject private var journal: JournalStore
    @EnvironmentObject private var subscription: SubscriptionManager
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var focused: Bool
    @State private var reply = ""
    @State private var answeringID: String?
    // Removing a job is synchronous. Keep just the visible content and its
    // detent until UIKit finishes dismissing the sheet above the keyboard.
    @State private var displayed: ScanJob?

    private var answer: String { reply.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func finish(_ id: String, cancel: Bool = false) {
        guard answeringID == id, journal.pendingQuestion?.id == id, cancel || !answer.isEmpty else { return }
        let submitted = answer
        answeringID = nil
        if cancel {
            journal.cancelJob(id: id)
        } else {
            Haptics.tick()
            journal.answerQuestion(id, answer: submitted, subscription: subscription)
        }
    }

    var body: some View {
        Group {
            if let item = journal.pendingQuestion ?? displayed, case let .failed(message, _) = item.status {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top, spacing: 12) {
                            if let image = item.thumbnail ?? journal.thumbnail(for: item.id) {
                                Image(uiImage: image).resizable().scaledToFill()
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .accessibilityHidden(true)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: message)
                                    .font(.system(.title3, design: .rounded, weight: .bold))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityAddTraits(.isHeader)
                                if let text = item.originalDescription ?? item.followUp?.description {
                                    Text(verbatim: text).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            Spacer(minLength: 0)
                            Button { finish(item.id, cancel: true) } label: {
                                Image(systemName: "xmark").font(.subheadline.bold())
                                    .frame(width: 34, height: 34)
                                    .background(.primary.opacity(0.07), in: Circle())
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(ResponsivePress())
                            .accessibilityLabel("Cancel")
                            .accessibilityIdentifier("question.cancel")
                        }
                        TextField("Add another detail", text: $reply)
                            .font(.system(.body, design: .rounded))
                            .focused($focused)
                            .submitLabel(.go)
                            .onSubmit { finish(item.id) }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 52)
                            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .accessibilityIdentifier("question.reply")
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 24)
                }
                .scrollBounceBehavior(.basedOnSize)
                .safeAreaInset(edge: .bottom) {
                    let enabled = answeringID == item.id && !answer.isEmpty
                    Button { finish(item.id) } label: {
                        Text("Estimate meal").font(.system(.headline, design: .rounded))
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(enabled ? MacroPalette.actionInk : MacroPalette.caption)
                            .background(enabled ? MacroPalette.actionFill : Color.primary.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(ResponsivePress())
                    .disabled(!enabled)
                    .accessibilityIdentifier("question.submit")
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
                }
                .task(id: item.id) {
                    var visible = item
                    visible.originalDescription = item.originalDescription ?? item.followUp?.description
                    visible.thumbnail = item.thumbnail ?? journal.thumbnail(for: item.id)
                    visible.originalImageBase64 = nil
                    visible.followUp = nil
                    displayed = visible
                    reply = ""
                    answeringID = item.id
                    focused = true
                }
                // A second large detent makes iOS expand even a one-line
                // question to full screen when the keyboard first appears.
                .macroPanel(typeSize >= .xxLarge ? [.large] : [.height(message.count > 46 ? 304 : 244)])
            }
        }
    }
}

// MARK: - Type a Meal Pop-Up Sheet

// Use the existing suggestion row. No second sheet or delay before the
// user can disambiguate a serving, or opt out of matching this note.
struct ServingMatchRow: View {
    let options: [MealReference]
    let selected: MealReference?
    var showQuestion = false
    let select: (MealReference?) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if showQuestion {
                    Text("Which one?").font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(options) { item in
                    Button {
                        Haptics.tick()
                        select(selected == nil ? item : nil)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: selected == nil ? "clock.arrow.circlepath" : (item.removing ? "minus" : "plus"))
                                .font(.subheadline.weight(.medium))
                            Text(verbatim: item.label).font(.subheadline.weight(.medium))
                            if selected != nil {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                        }
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.primary.opacity(0.065), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text(verbatim: (item.removing ? "− " : "") + item.label))
                    .accessibilityHint(selected == nil ? Text("Log again") : Text("Ignore this match"))
                    .accessibilityIdentifier(selected == nil ? "context.choice" : "context.match")
                    .buttonStyle(ResponsivePress())
                }
            }
        }
        .frame(minHeight: 44)
    }
}

struct TypeMealSheet: View {
    @EnvironmentObject private var subscription: SubscriptionManager
    @Binding var text: String
    @Binding var scanMode: ScanMode
    let onSubmit: (String, MealReference?, Bool) -> Void
    @EnvironmentObject private var journal: JournalStore
    @Environment(\.dismiss) private var dismiss
    @State private var result: MealIntent = .estimate
    @State private var settledResult: MealIntent = .estimate
    @State private var selection: (text: String, item: MealReference?)?

    // “One more serving” can become “one more serving of rice” on the
    // next keystroke. Let that prefix settle before offering the whole
    // plate or asking which item. Named sides and taps stay immediate.
    private var presentedResult: MealIntent {
        guard selection == nil, result != settledResult else { return result }
        switch result {
        case .clarify: return .estimate
        case .reuse(let item) where item.index == nil: return .estimate
        default: return result
        }
    }

    private var title: LocalizedStringKey {
        if case let .clarify(options) = presentedResult { return options.isEmpty ? "What did you eat?" : "Which one?" }
        if case .preference = result { return "For future meals" }
        return "Log a meal"
    }

    private var actionTitle: LocalizedStringKey {
        if case let .preference(rules) = result { return rules.allSatisfy(\.revoked) ? "Reset" : "Save preference" }
        return presentedResult.match == nil ? "Estimate meal" : "Log again"
    }

    private func interpret(entries: [MealEntry]? = nil) {
        if let selection, text == selection.text {
            result = selection.item.map(MealIntent.reuse) ?? .estimate
        } else {
            selection = nil
            result = MealIntent.resolve(text, entries: entries ?? journal.entries)
        }
    }

    private func select(_ item: MealReference?) {
        let value = item?.name ?? text
        selection = (value, item)
        text = value
        result = item.map(MealIntent.reuse) ?? .estimate
        isFocused = true
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var panelHeight: CGFloat = 280

    // Keep the illustration next to its localized dish, out of the editable text.
    private let suggestions: [(String, String)] = [
        String(localized: "🌯 Chicken burrito bowl"),
        String(localized: "🍳 2 eggs & avocado toast"),
        String(localized: "☕️ Iced oat latte"),
        String(localized: "🥣 Greek yogurt & berries")
    ].compactMap { value in
        let parts = value.split(separator: " ", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    private func appendSuggestion(_ sample: String) {
        let draft = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty, !result.needsAnswer else { text = sample; return }
        let separator: String
        switch Bundle.main.preferredLocalizations.first {
        case "ja", "zh-Hant": separator = "、"
        case "zh-Hans": separator = "，"
        case "ar", "ur": separator = "، "
        default: separator = ", "
        }
        let hasSeparator = [",", "،", "、", "，"].contains { draft.hasSuffix($0) }
        text = draft + (hasSeparator ? (separator.hasSuffix(" ") ? " " : "") : separator) + sample
    }

    private var canSubmit: Bool {
        !presentedResult.needsAnswer && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(title)
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    PanelCloseButton()
                }
                .padding(.trailing, -5)

                HStack(alignment: .top, spacing: 4) {
                    TextField("What did you eat?", text: $text,
                              prompt: Text("What did you eat?").foregroundColor(.secondary), axis: .vertical)
                        .font(.system(.title3, design: .rounded))
                        .lineLimit(3, reservesSpace: true)
                        .accessibilityIdentifier("typed.note")
                        .focused($isFocused)
                        .tint(.primary)
                    if !text.isEmpty {
                        Button {
                            Haptics.tick()
                            text = ""
                            isFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Clear description")
                        .padding(.top, -9)
                        .padding(.trailing, -6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { isFocused = true }

                if let item = presentedResult.match {
                    ServingMatchRow(options: [item], selected: item, select: select)
                } else if case let .clarify(options) = presentedResult, !options.isEmpty {
                    ServingMatchRow(options: options, selected: nil, select: select)
                } else if case let .preference(rules) = result {
                    Label {
                        let values = rules.map { $0.habit.name }.formatted(.list(type: .and))
                        Text(verbatim: values).lineLimit(2)
                            .strikethrough(rules.allSatisfy(\.revoked))
                    } icon: {
                        Image(systemName: "person.crop.circle.badge.checkmark")
                    }
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary).frame(minHeight: 44)
                } else {
                    examples
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 6)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 12) {
                Divider()
                if case .preference = result {
                    estimateButton
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) {
                            modeMenu.fixedSize()
                            estimateButton
                        }
                        VStack(spacing: 6) {
                            modeMenu
                            estimateButton
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
        }
        .animation(AppMotion(reduceMotion).control, value: scanMode)
        .onAppear { interpret(); isFocused = true }
        .onChange(of: text) { _ in interpret() }
        .task(id: result) {
            let candidate = result
            if presentedResult != candidate {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            if !Task.isCancelled, candidate == result { settledResult = candidate }
        }
        .onReceive(journal.$entries.dropFirst()) { updated in
            if let item = selection?.item, !updated.contains(where: { item.matches($0) }) {
                selection = nil
            }
            interpret(entries: updated)
        }
        .macroPanel(typeSize.isAccessibilitySize ? [.large] : [.height(max(276, panelHeight))])
    }

    private var examples: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if text.isEmpty {
                    ForEach(MealIntent.recent(journal.entries)) { item in
                        Button { Haptics.tick(); select(item) } label: {
                            Label(item.name, systemImage: "clock.arrow.circlepath")
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(.primary.opacity(0.055), in: Capsule())
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(ResponsivePress())
                        .accessibilityIdentifier("context.recent")
                    }
                }
                ForEach(suggestions, id: \.1) { icon, sample in
                    Button {
                        Haptics.tick()
                        appendSuggestion(sample)
                        isFocused = true
                    } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: icon).accessibilityHidden(true)
                            Text(verbatim: sample).font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.primary.opacity(0.055), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(ResponsivePress())
                    .accessibilityLabel(Text(verbatim: sample))
                }
            }
            .padding(.horizontal, 22)
        }
        .padding(.horizontal, -22)
    }

    private var modeMenu: some View {
        Menu {
            Picker("Scan mode", selection: $scanMode) {
                ForEach(ScanMode.allCases) { mode in
                    Label(mode.label, systemImage: subscription.menuSymbol(for: mode)).tag(mode)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: scanMode.symbolName).foregroundStyle(scanMode.accentColor)
                Text(scanMode.shortLabel).font(.headline)
                Image(systemName: "chevron.up.chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityLabel("Scan mode \(scanMode.label)")
        .accessibilityIdentifier("typed.scanMode")
    }

    private var estimateButton: some View {
        Button {
            // A quick tap should surface the question straight away, never
            // spend a scan on a partial reference while its choices settle.
            if result.needsAnswer {
                settledResult = result
            } else if case let .preference(rules) = result {
                journal.remember(rules)
                Haptics.play(.saved)
                dismiss()
            } else if canSubmit {
                onSubmit(text, result.match, selection != nil)
            }
        } label: {
            Text(actionTitle)
                .font(.system(.headline, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .foregroundStyle(canSubmit ? MacroPalette.actionInk : MacroPalette.caption)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(canSubmit ? MacroPalette.actionFill : Color.primary.opacity(0.08), in: Capsule())
        }
        .buttonStyle(ResponsivePress())
        .disabled(!canSubmit)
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
        let calendar = Calendar.current
        let dayLabels = calendar.veryShortStandaloneWeekdaySymbols
        let completed = journal.weekCompleted
        let todayIndex = AppDateKey.indexInWeek(Date(), calendar: calendar)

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
                    Text(journal.streak == 1 ? String(localized: "Day streak") + " · " + 1.formatted() : String(localized: "\(journal.streak) day streak"))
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
                        Text(dayLabels[(idx + calendar.firstWeekday - 1) % dayLabels.count])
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

struct FirstMealAction: View {
    var message: LocalizedStringKey = "Take a photo to see calories and macros."
    let openCamera: () -> Void

    var body: some View {
        Button {
            Haptics.selection()
            openCamera()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "camera.fill")
                    .font(.title3)
                    .foregroundStyle(MacroPalette.actionInk)
                    .frame(width: 48, height: 48)
                    .background(MacroPalette.actionFill, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Log a meal").font(.system(.headline, design: .rounded))
                    Text(message)
                        .font(.system(.subheadline, design: .rounded))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.subheadline.bold()).foregroundStyle(.secondary)
            }
            .padding(14)
            .macroCard(24)
            .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress())
        .accessibilityLabel("Log a meal")
        .accessibilityHint("Take Photo")
    }
}

struct MealMacroAmounts: View {
    let meal: MealEntry

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { amounts }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) { amounts }
        }
    }

    @ViewBuilder private var amounts: some View {
        macroAmount(String(localized: "Protein"), MacroPalette.proteinIcon, MacroPalette.protein, meal.protein)
        macroAmount(String(localized: "Carbs"), MacroPalette.carbsIcon, MacroPalette.carbs, meal.carbs)
        macroAmount(String(localized: "Fat"), MacroPalette.fatIcon, MacroPalette.fat, meal.fat)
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

    // NSCache can evict the fallback while this row is still mounted. Keep
    // one thumbnail for the displayed source and never reuse it for another.
    private var source: String { meal.scanId + (meal.artwork?.selected == true ? "-alternate" : "-original") }
    @State private var decoded: (source: String, image: UIImage)?

    var body: some View {
        Group {
            if let img = fallback ?? (decoded?.source == source ? decoded?.image : nil) {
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
        .task(id: source + (fallback == nil ? "-journal" : "-cached")) {
            let key = source
            if let fallback {
                decoded = (key, fallback)
                return
            }
            guard decoded?.source != key else { return }
            decoded = nil
            guard meal.nutrients.details?.isTextDescription != true else { return }
            let entry = meal
            let image = await Task.detached(priority: .userInitiated) {
                entry.decodedImage()?.preparingThumbnail(of: CGSize(width: 360, height: 360))
            }.value
            if !Task.isCancelled, let image { decoded = (key, image) }
        }
    }
}
