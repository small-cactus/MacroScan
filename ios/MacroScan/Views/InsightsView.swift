import Charts
import SwiftUI
import UIKit

enum InsightsSection: String, CaseIterable, Identifiable {
    case analytics = "Overview"
    case history = "History"

    var id: String { rawValue }
}

private enum InsightsTimeframe: Int, CaseIterable, Identifiable {
    case week = 7
    case month = 30

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .week: return "7D"
        case .month: return "30D"
        }
    }
}

private enum HistoryFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case photos = "Photos"
    case typed = "Typed"
    case barcode = "Barcode"
    case usda = "USDA"

    var id: String { rawValue }

    func matches(_ meal: MealEntry) -> Bool {
        switch self {
        case .all:
            return true
        case .photos:
            return meal.nutrients.details?.isTextDescription != true && !(meal.imageUri ?? "").isEmpty
        case .typed:
            return meal.nutrients.details?.isTextDescription == true
        case .barcode:
            return meal.hadBarcode == true || meal.scanMetadata?.usedBarcode == true
        case .usda:
            return meal.modeEnum == .search
        }
    }
}

private struct DayBucket: Identifiable, Equatable {
    let date: Date
    let dateKey: String
    let calories: Double
    let protein: Double
    let carbs: Double
    let fat: Double
    let mealCount: Int

    var id: String { dateKey }
    var isLogged: Bool { mealCount > 0 || calories > 0 }
}

private struct HistoryDayGroup: Identifiable {
    let dateKey: String
    let dayDate: Date
    let meals: [MealEntry]

    var id: String { dateKey }
    var totalCalories: Int { meals.reduce(0) { $0 + $1.calories } }
}

// MARK: - InsightsView (Calm, Visual, Monochrome, Zero Drop Shadows)

struct InsightsView: View {
    @EnvironmentObject var journal: JournalStore
    @EnvironmentObject var subscription: SubscriptionManager
    @Binding var initialSection: InsightsSection

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var rangeNS
    @State private var pendingFix: MealEntry?
    private var motion: AppMotion { AppMotion(reduceMotion) }
    @State private var timeframe: InsightsTimeframe = .week
    @State private var selectedDayKey: String?
    @State private var showGoalsSheet = false

    // History state
    @State private var searchText = ""
    @State private var selectedFilter: HistoryFilter = .all
    @State private var selectedFilterDate: Date?
    @State private var showDatePickerSheet = false
    @State private var showClearAllAlert = false

    // Detail & Fix state
    @State private var selectedMealForDetail: MealEntry?
    @State private var fixTargetMeal: MealEntry?
    @State private var fixNote = ""
    @State private var fixMode: ScanMode = .accurate

    @Environment(\.colorScheme) private var colorScheme

    private var activeGoals: DailyGoals {
        journal.goals ?? .default
    }

    private var calGoal: Int {
        activeGoals.calories
    }

    private var timeframeDays: [DayBucket] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())

        var mealsByKey: [String: [MealEntry]] = [:]
        for meal in journal.entries {
            let k = AppDateKey.key(for: meal.parsedDate)
            mealsByKey[k, default: []].append(meal)
        }

        let dates = (0..<timeframe.rawValue).reversed().compactMap {
            cal.date(byAdding: .day, value: -$0, to: today)
        }

        return dates.map { d in
            let key = AppDateKey.key(for: d)
            let dayMeals = mealsByKey[key] ?? []
            var cals = 0.0, pro = 0.0, carb = 0.0, fat = 0.0
            for m in dayMeals {
                cals += Double(m.calories)
                pro += Double(m.protein)
                carb += Double(m.carbs)
                fat += Double(m.fat)
            }
            return DayBucket(
                date: d,
                dateKey: key,
                calories: cals,
                protein: pro,
                carbs: carb,
                fat: fat,
                mealCount: dayMeals.count
            )
        }
    }

    private var loggedDays: [DayBucket] {
        timeframeDays.filter(\.isLogged)
    }

    private var dailyAvgCalories: Int {
        guard !loggedDays.isEmpty else { return 0 }
        let sum = loggedDays.reduce(0.0) { $0 + $1.calories }
        return Int(round(sum / Double(loggedDays.count)))
    }

    private var avgProtein: Int {
        guard !loggedDays.isEmpty else { return 0 }
        return Int(round(loggedDays.reduce(0.0) { $0 + $1.protein } / Double(loggedDays.count)))
    }

    private var avgCarbs: Int {
        guard !loggedDays.isEmpty else { return 0 }
        return Int(round(loggedDays.reduce(0.0) { $0 + $1.carbs } / Double(loggedDays.count)))
    }

    private var avgFat: Int {
        guard !loggedDays.isEmpty else { return 0 }
        return Int(round(loggedDays.reduce(0.0) { $0 + $1.fat } / Double(loggedDays.count)))
    }

    private var focusedDay: DayBucket? {
        guard let selectedDayKey else { return nil }
        return timeframeDays.first { $0.dateKey == selectedDayKey }
    }

    private var chartYMax: Double {
        let maxDay = timeframeDays.map(\.calories).max() ?? 0
        let baseline = max(maxDay, Double(calGoal), 800)
        return ceil((baseline * 1.24) / 500.0) * 500.0
    }

    private var filteredHistoryMeals: [MealEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filterKey = selectedFilterDate.map { AppDateKey.key(for: $0) }

        return journal.entries.filter { meal in
            if !selectedFilter.matches(meal) { return false }
            if let filterKey, AppDateKey.key(for: meal.parsedDate) != filterKey { return false }
            if !query.isEmpty {
                let nameMatch = meal.productName.lowercased().contains(query)
                let summaryMatch = (meal.nutrients.details?.bestSummary ?? "").lowercased().contains(query)
                let ingredientMatch = (meal.nutrients.ingredients ?? []).contains { $0.name.lowercased().contains(query) }
                if !nameMatch && !summaryMatch && !ingredientMatch { return false }
            }
            return true
        }
    }

    private var groupedHistoryDays: [HistoryDayGroup] {
        var bucket: [String: [MealEntry]] = [:]
        for meal in filteredHistoryMeals {
            let key = AppDateKey.key(for: meal.parsedDate)
            bucket[key, default: []].append(meal)
        }

        return bucket.compactMap { key, meals in
            let sorted = meals.sorted { $0.parsedDate > $1.parsedDate }
            guard let firstDate = sorted.first?.parsedDate else { return nil }
            let dayStart = Calendar.current.startOfDay(for: firstDate)
            return HistoryDayGroup(dateKey: key, dayDate: dayStart, meals: sorted)
        }
        .sorted { $0.dayDate > $1.dayDate }
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                MacroHeader {
                    if initialSection == .analytics {
                        Button {
                            Haptics.selection()
                            showGoalsSheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "target")
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text("Goals")
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                            }
                            .padding(.horizontal, 15).frame(height: 38)
                            .macroGlass(in: Capsule(), interactive: true)
                        }
                        .buttonStyle(ResponsivePress())
                    } else {
                        Menu {
                            Button {
                                Haptics.selection()
                                showDatePickerSheet = true
                            } label: {
                                Label("Filter by Date", systemImage: "calendar")
                            }
                            if selectedFilterDate != nil {
                                Button {
                                    selectedFilterDate = nil
                                } label: {
                                    Label("Clear Date Filter", systemImage: "xmark.circle")
                                }
                            }
                            Divider()
                            Button(role: .destructive) {
                                Haptics.warning()
                                showClearAllAlert = true
                            } label: {
                                Label("Clear All History", systemImage: "trash")
                            }
                            .disabled(journal.entries.isEmpty)
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 17, weight: .semibold))
                                .frame(width: 40, height: 40).macroGlass(in: Circle(), interactive: true)
                        }
                        .tint(.primary)
                    }
                }
                VStack(spacing: 16) {
                    Picker("Section", selection: $initialSection) {
                        ForEach(InsightsSection.allCases) { section in
                            Text(section.rawValue).tag(section)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 18)
                    .padding(.top, 2)

                    if initialSection == .analytics {
                        overviewContent.transition(motion.page(forward: false))
                    } else {
                        historyContent.transition(motion.page(forward: true))
                    }
                }
                .padding(.bottom, 100)
            }
            .animation(motion.handoff, value: initialSection)
            .animation(motion.control, value: journal.goals)
            .animation(motion.handoff, value: journal.entries.map(\.scanId))
            .animation(motion.control, value: selectedFilterDate)
            .scrollDismissesKeyboard(.interactively)
            .background(MacroCanvasBackground())
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showGoalsSheet) {
                DailyGoalsPanel(initialGoals: journal.goals ?? .default) { updated in
                    journal.saveGoals(updated)
                    Haptics.success()
                }
            }
            .sheet(isPresented: $showDatePickerSheet) {
                InsightsDateFilterSheet(selectedDate: $selectedFilterDate)
                    .macroPanel([.height(420), .large])
            }
            .sheet(item: $selectedMealForDetail, onDismiss: {
                if let target = pendingFix {
                    pendingFix = nil
                    fixNote = ""
                    fixMode = target.modeEnum == .fast ? .accurate : target.modeEnum
                    fixTargetMeal = target
                }
            }) { meal in
                MealDetailSheet(
                    meal: meal,
                    onFix: { target in
                        pendingFix = target
                        selectedMealForDetail = nil
                    },
                    onDelete: { target in
                        selectedMealForDetail = nil
                        journal.removeMeal(target)
                        Haptics.warning()
                    },
                    onRepeat: { target in
                        selectedMealForDetail = nil
                        journal.repeatMeal(target)
                    }
                )
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
            }
            .alert("Fix Estimate", isPresented: Binding(
                get: { fixTargetMeal != nil },
                set: { if !$0 { fixTargetMeal = nil } }
            )) {
                TextField("e.g., half portion, no dressing", text: $fixNote)
                Button("Re-scan") {
                    if let target = fixTargetMeal {
                        let cleaned = fixNote.trimmingCharacters(in: .whitespacesAndNewlines)
                        let isText = target.nutrients.details?.isTextDescription == true
                        let input = ScanInput(
                            base64JPEG: isText ? nil : target.imageUri,
                            description: isText ? target.productName : nil,
                            hint: cleaned.isEmpty ? "Recheck serving size and nutrition values." : cleaned,
                            selection: target.scanMetadata?.selection ?? "all",
                            mode: fixMode,
                            preview: false
                        )
                        journal.enqueueMeal(input, subscription: subscription, replacesId: target.scanId)
                        Haptics.impact(.medium)
                    }
                    fixTargetMeal = nil
                }
                Button("Cancel", role: .cancel) { fixTargetMeal = nil }
            } message: {
                Text("Tell MacroScan what to adjust for \(fixTargetMeal?.displayTitle ?? "this meal").")
            }
            .alert("Clear Meal History?", isPresented: $showClearAllAlert) {
                Button("Clear All", role: .destructive) {
                    journal.clearJournal()
                    selectedDayKey = nil
                    selectedFilterDate = nil
                    searchText = ""
                    Haptics.warning()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes all logged meals from this iPhone. Your daily goals will be kept.")
            }
            .onChange(of: initialSection) { _ in
                Haptics.selection()
            }
            .onChange(of: timeframe) { _ in
                selectedDayKey = nil
                Haptics.selection()
            }
        }
    }

    // MARK: - Overview (Calm, Simple, Glanceable)

    private var overviewContent: some View {
        VStack(spacing: 14) {
            WeightTrend()
            calorieSummaryCard
            macroSplitCard
        }
        .padding(.horizontal, 18)
    }

    private var calorieSummaryCard: some View {
        let headerValue: String = if let focused = focusedDay {
            focused.isLogged ? InsightsFormatters.number(Int(round(focused.calories))) : "0"
        } else {
            loggedDays.isEmpty ? "0" : InsightsFormatters.number(dailyAvgCalories)
        }

        let headerCaption: String = if let focused = focusedDay {
            InsightsFormatters.calloutDate(focused.date)
        } else {
            "Daily average"
        }

        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(headerCaption)
                        .font(.system(size: 16.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)

                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(headerValue)
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(.primary)
                        Text("calories")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundStyle(MacroPalette.caption)
                    }
                }

                Spacer()

                // Compact monochrome 7D | 30D toggle
                HStack(spacing: 2) {
                    ForEach(InsightsTimeframe.allCases) { tf in
                        let selected = timeframe == tf
                        Button {
                            withAnimation(motion.control) {
                                timeframe = tf
                            }
                        } label: {
                            Text(tf.label)
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .foregroundStyle(selected ? (colorScheme == .dark ? .black : .white) : .secondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background {
                                    if selected {
                                        Capsule().fill(Color.primary)
                                            .matchedGeometryEffect(id: "range", in: rangeNS)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .macroSurface(in: Capsule(), fallback: Color.primary.opacity(0.06))
            }

            if loggedDays.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "chart.bar")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.54) : Color.secondary.opacity(0.6))
                    Text("No meals logged yet")
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 150)
            } else {
                simpleCalorieChart
                    .frame(height: 175)
            }
        }
        .padding(16)
        .macroCard(22)
    }

    private var simpleCalorieChart: some View {
        Chart {
            if calGoal > 0 {
                RuleMark(y: .value("Goal", Double(calGoal)))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(Color.primary.opacity(0.24))
                    .annotation(position: .top, alignment: .leading) {
                        Text("Goal \(InsightsFormatters.number(calGoal))")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(MacroPalette.caption)
                            .padding(.leading, 6)
                    }
            }

            ForEach(timeframeDays) { day in
                let isSelected = selectedDayKey == day.dateKey
                let isDimmed = selectedDayKey != nil && !isSelected
                BarMark(
                    x: .value("Day", day.date, unit: .day),
                    y: .value("Calories", day.calories),
                    width: .ratio(timeframe == .week ? 0.52 : 0.65)
                )
                .foregroundStyle(Color.primary.opacity(isDimmed ? 0.25 : 0.90))
                .cornerRadius(6)
            }
        }
        .chartYScale(domain: 0...chartYMax)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(InsightsFormatters.compactCalories(Int(round(v))))
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(MacroPalette.caption)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: timeframe == .week ? 1 : 7)) { value in
                AxisValueLabel(centered: timeframe == .week) {
                    if let d = value.as(Date.self) {
                        Text(timeframe == .week ? InsightsFormatters.shortWeekday(d) : InsightsFormatters.monthDay(d))
                            .font(.system(size: 10.5, weight: Calendar.current.isDateInToday(d) ? .bold : .medium, design: .rounded))
                            .foregroundStyle(Calendar.current.isDateInToday(d) ? .primary : .secondary)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        let originX: CGFloat
                        if #available(iOS 17.0, *), let anchor = proxy.plotFrame {
                            originX = geo[anchor].origin.x
                        } else {
                            originX = geo[proxy.plotAreaFrame].origin.x
                        }
                        let relX = location.x - originX
                        guard relX >= 0, let date: Date = proxy.value(atX: relX, as: Date.self) else { return }
                        guard Calendar.current.startOfDay(for: date) <= Calendar.current.startOfDay(for: Date()) else { return }
                        let key = AppDateKey.key(for: date)
                        withAnimation(motion.control) {
                            selectedDayKey = (selectedDayKey == key) ? nil : key
                        }
                        Haptics.selection()
                    }
            }
        }
    }

    private var macroSplitCard: some View {
        let pCal = Double(avgProtein * 4)
        let cCal = Double(avgCarbs * 4)
        let fCal = Double(avgFat * 9)
        let total = pCal + cCal + fCal
        let pShare = total > 0 ? pCal / total : 0
        let cShare = total > 0 ? cCal / total : 0
        let fShare = total > 0 ? fCal / total : 0

        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Daily macros")
                    .font(.system(size: 16.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(loggedDays.count) logged \(loggedDays.count == 1 ? "day" : "days")")
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(MacroPalette.caption)
            }

            // Single clean proportional bar
            GeometryReader { geo in
                let w = max(0, geo.size.width - 8)
                HStack(spacing: 4) {
                    if total > 0 {
                        if pShare > 0 {
                            Capsule().fill(MacroPalette.protein).frame(width: max(6, w * pShare))
                        }
                        if cShare > 0 {
                            Capsule().fill(MacroPalette.carbs).frame(width: max(6, w * cShare))
                        }
                        if fShare > 0 {
                            Capsule().fill(MacroPalette.fat).frame(width: max(6, w * fShare))
                        }
                    } else {
                        Capsule().fill(Color.primary.opacity(0.08))
                    }
                }
            }
            .frame(height: 10)

            // 3 crisp spacious columns (zero dense progress-bar rows)
            HStack(spacing: 10) {
                macroSummaryColumn(
                    title: "Protein",
                    icon: MacroPalette.proteinIcon,
                    color: MacroPalette.protein,
                    grams: avgProtein,
                    goal: activeGoals.proteins
                )
                macroSummaryColumn(
                    title: "Carbs",
                    icon: MacroPalette.carbsIcon,
                    color: MacroPalette.carbs,
                    grams: avgCarbs,
                    goal: activeGoals.carbohydrates
                )
                macroSummaryColumn(
                    title: "Fat",
                    icon: MacroPalette.fatIcon,
                    color: MacroPalette.fat,
                    grams: avgFat,
                    goal: activeGoals.fats
                )
            }
        }
        .padding(16)
        .macroCard(22)
    }

    private func macroSummaryColumn(title: String, icon: String, color: Color, grams: Int, goal: Int) -> some View {
        let pct = goal > 0 ? Int(round(Double(grams) / Double(goal) * 100)) : 0
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(MacroPalette.caption)
            }

            Text("\(grams)g")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)

            if goal > 0 {
                Text("\(pct)% of \(goal)g")
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.62) : .secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .macroSurface(in: RoundedRectangle(cornerRadius: 16), fallback: colorScheme == .dark
            ? Color.white.opacity(0.06) : MacroPalette.canvas(for: colorScheme))
    }

    // MARK: - History Section (Same Flush-Left Compact Food Cards as Home!)

    private var historyContent: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(MacroPalette.caption)
                    TextField("Search meals", text: $searchText, prompt: Text("Search meals").foregroundColor(MacroPalette.caption))
                        .font(.system(size: 15, weight: .regular, design: .rounded))
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(MacroPalette.caption)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 42)
                .macroSurface(in: Capsule())

                Button {
                    Haptics.selection()
                    showDatePickerSheet = true
                } label: {
                    Image(systemName: selectedFilterDate != nil ? "calendar.badge.checkmark" : "calendar")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 42, height: 42)
                        .macroSurface(in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)

            // Monochrome filter strip with soft trailing fade
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(HistoryFilter.allCases) { filter in
                        let selected = selectedFilter == filter
                        Button {
                            withAnimation(motion.control) {
                                selectedFilter = filter
                            }
                            Haptics.selection()
                        } label: {
                            Text(filter.rawValue)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundStyle(selected ? (colorScheme == .dark ? .black : .white) : .primary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background {
                                    if selected {
                                        Capsule().fill(Color.primary)
                                    } else {
                                        Color.clear.macroSurface(in: Capsule())
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }
            .mask(
                HStack(spacing: 0) {
                    Rectangle().fill(Color.black)
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 24)
                }
            )

            if let date = selectedFilterDate {
                HStack {
                    Text("Filtered to \(InsightsFormatters.calloutDate(date))")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                    Spacer()
                    Button("Clear") { selectedFilterDate = nil }
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .macroCard(14)
                .padding(.horizontal, 18)
            }

            if groupedHistoryDays.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.54) : Color.secondary.opacity(0.6))
                    Text("No meals logged yet")
                        .font(.system(size: 15.5, weight: .bold, design: .rounded))
                    Text("Meals you scan or log will appear here.")
                        .font(.system(size: 13.5, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .macroCard(20)
                .padding(.horizontal, 18)
            } else {
                LazyVStack(spacing: 16) {
                    ForEach(groupedHistoryDays) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(InsightsFormatters.daySectionTitle(group.dayDate))
                                    .font(.system(size: 15.5, weight: .bold, design: .rounded))
                                Spacer()
                                Text("\(InsightsFormatters.number(group.totalCalories)) calories")
                                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(MacroPalette.caption)
                            }
                            .padding(.horizontal, 4)

                            VStack(spacing: 10) {
                                ForEach(group.meals) { meal in
                                    historyCompactMealCard(meal).transition(motion.row)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func historyCompactMealCard(_ meal: MealEntry) -> some View {
        let goals = journal.goals
        return Button {
            Haptics.selection()
            selectedMealForDetail = meal
        } label: {
            HStack(spacing: 0) {
                HomeMealThumb(meal: meal, fallback: journal.thumbnail(for: meal.scanId), size: 88, cornerRadius: 0)

                VStack(alignment: .leading, spacing: 5) {
                    Text(meal.displayTitle)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("\(InsightsFormatters.number(meal.calories)) calories")
                            .font(.system(size: 15.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                        Spacer(minLength: 4)
                        Text(InsightsFormatters.time(meal.parsedDate))
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(MacroPalette.caption)
                    }

                    HStack(spacing: 14) {
                        historyMacroPct(icon: MacroPalette.proteinIcon, color: MacroPalette.protein, grams: meal.protein, goal: goals?.proteins ?? 0)
                        historyMacroPct(icon: MacroPalette.carbsIcon, color: MacroPalette.carbs, grams: meal.carbs, goal: goals?.carbohydrates ?? 0)
                        historyMacroPct(icon: MacroPalette.fatIcon, color: MacroPalette.fat, grams: meal.fat, goal: goals?.fats ?? 0)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .macroCard(20)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(ResponsivePress())
        .contextMenu {
            Button {
                journal.repeatMeal(meal)
            } label: {
                Label("Log Again Today", systemImage: "arrow.counterclockwise")
            }
            Button {
                fixTargetMeal = meal
                fixNote = ""
                fixMode = meal.modeEnum == .fast ? .accurate : meal.modeEnum
            } label: {
                Label("Fix Estimate", systemImage: "pencil")
            }
            Button(role: .destructive) {
                journal.removeMeal(meal)
                Haptics.warning()
            } label: {
                Label("Delete Meal", systemImage: "trash")
            }
        }
    }

    private func historyMacroPct(icon: String, color: Color, grams: Int, goal: Int) -> some View {
        let text = goal > 0 ? "\(Int(round(Double(grams) / Double(goal) * 100)))%" : "\(grams)g"
        return HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(MacroPalette.caption)
        }
    }
}

// MARK: - Weight history

private struct WeightPoint: Identifiable {
    let date: Date
    let value: Double
    var id: Date { date }
}

private struct WeightTrend: View {
    @EnvironmentObject private var journal: JournalStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var span = 30
    @State private var selected: Date?
    private struct EditDay: Identifiable {
        let date: Date
        var id: Date { date }
    }
    @State private var editor: EditDay?
    @State private var deleting: WeightPoint?
    @Environment(\.scenePhase) private var scenePhase
    @State private var today = Calendar.current.startOfDay(for: Date())

    private var unit: WeightUnit { journal.weightUnit }
    private var points: [WeightPoint] {
        journal.weights.compactMap { key, kg in
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                  let date = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                  date <= today else { return nil }
            return WeightPoint(date: date, value: unit.display(kg))
        }.sorted { $0.date < $1.date }
    }

    var body: some View {
        let all = points
        let start = span == 0 ? min(all.first?.date ?? today, day(-6)) : day(1 - span)
        let visible = all.filter { $0.date >= start }
        let focused = visible.first(where: { $0.date == selected }) ?? visible.last
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Weight").font(.system(.headline, design: .rounded))
                Spacer()
                let recorded = all.last?.date == today
                Button {
                    Haptics.play(.unfold)
                    editor = EditDay(date: Calendar.current.startOfDay(for: Date()))
                } label: {
                    Label(recorded ? "Edit today" : "Log weight", systemImage: recorded ? "pencil" : "plus")
                        .font(.subheadline.bold())
                        .foregroundStyle(MacroPalette.actionInk)
                        .padding(.horizontal, 14).frame(minHeight: 38)
                        .background(MacroPalette.actionFill, in: Capsule())
                }
                .buttonStyle(ResponsivePress())
            }
            if let focused {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(formatted(focused.value))
                                .roundedFont(36, weight: .bold)
                                .monospacedDigit().contentTransition(.numericText())
                            Text(unit.rawValue).font(.headline).foregroundStyle(MacroPalette.caption)
                        }
                        Text(InsightsFormatters.calloutDate(focused.date))
                            .font(.caption.weight(.medium)).foregroundStyle(MacroPalette.caption)
                    }
                    .contextMenu {
                        Button("Delete measurement", role: .destructive) { deleting = focused }
                    }
                    Spacer(minLength: 0)
                    if let first = visible.first, first.date != focused.date {
                        let delta = focused.value - first.value
                        VStack(alignment: .trailing, spacing: 6) {
                            HStack(spacing: 4) {
                                Image(systemName: abs(delta) < 0.05 ? "arrow.right" : delta > 0 ? "arrow.up.right" : "arrow.down.right")
                                Text("\(formatted(abs(delta))) \(unit.rawValue)")
                            }
                            .font(.system(.subheadline, design: .rounded, weight: .bold))
                            .foregroundStyle(ink)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(ink.opacity(0.12), in: Capsule())
                            Text("since \(InsightsFormatters.monthDay(first.date))")
                                .font(.caption).foregroundStyle(MacroPalette.caption)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Change since \(InsightsFormatters.monthDay(first.date)), \(formatted(delta)) \(unit.rawValue)")
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                plot(visible, from: start, focus: focused)
                    .frame(height: visible.count == 1 ? 96 : 156)
                    .accessibilityAction(named: "Previous measurement") { step(-1, from: focused, in: visible) }
                    .accessibilityAction(named: "Next measurement") { step(1, from: focused, in: visible) }
                if visible.count == 1 {
                    Text("Your trend starts with the next weigh-in.")
                        .font(.footnote).foregroundStyle(MacroPalette.caption)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "scalemass.fill").font(.title2).foregroundStyle(ink)
                        .frame(width: 48, height: 48).background(ink.opacity(0.10), in: Circle())
                    Text(all.isEmpty ? "Log your first weight to start your graph." : "No weights in this period. Try All.")
                        .font(.subheadline).multilineTextAlignment(.center)
                }
                .foregroundStyle(MacroPalette.caption)
                .frame(maxWidth: .infinity, minHeight: 125)
            }
            Picker("Weight history", selection: $span) {
                Text("7D").tag(7)
                Text("30D").tag(30)
                Text("90D").tag(90)
                Text("All").tag(0)
            }
            .pickerStyle(.segmented)
            .onChange(of: span) { _ in selected = nil; Haptics.tick() }
        }
        .animation(AppMotion(reduceMotion).control, value: span)
        .animation(AppMotion(reduceMotion).handoff, value: journal.weights)
        .padding(17)
        .macroCard(26)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            today = Calendar.current.startOfDay(for: Date())
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { today = Calendar.current.startOfDay(for: Date()) }
        }
        .confirmationDialog("Delete this measurement?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { point in
            Button("Delete weight", role: .destructive) {
                journal.removeWeight(on: point.date)
                selected = nil
            }
        }
        .sheet(item: $editor) { point in
            WeightEditor(date: point.date, unit: unit) { date in
                if let date, date < start { span = 0 }
                selected = date
            }
            .macroPanel([.height(journal.weights[AppDateKey.key(for: point.date)] == nil ? 235 : 278), .large])
        }
    }

    private func day(_ offset: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: offset, to: today) ?? today
    }

    private func formatted(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)).grouping(.never))
    }

    private func step(_ offset: Int, from point: WeightPoint, in data: [WeightPoint]) {
        guard let index = data.firstIndex(where: { $0.date == point.date }),
              data.indices.contains(index + offset) else { return }
        selected = data[index + offset].date
        Haptics.tick()
    }

    private var ink: Color {
        scheme == .dark ? Color(red: 0.32, green: 0.87, blue: 0.77) : Color(red: 0.0, green: 0.48, blue: 0.43)
    }

    private func plot(_ data: [WeightPoint], from start: Date, focus: WeightPoint) -> some View {
        let values = data.map(\.value)
        let low = values.min() ?? 0
        let high = values.max() ?? 0
        let pad = max(1, (high - low) * 0.22)
        let bottom = max(0, low - pad)
        return Chart {
            if data.count > 1 {
                ForEach(data) { point in
                    AreaMark(x: .value("Date", point.date), yStart: .value("Baseline", bottom),
                             yEnd: .value("Weight", point.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [ink.opacity(0.28), ink.opacity(0.015)],
                                                        startPoint: .top, endPoint: .bottom))
                        .accessibilityHidden(true)
                    LineMark(x: .value("Date", point.date), y: .value(unit.rawValue, point.value))
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(ink)
                }
            }
            if selected != nil && focus.date != data.last?.date {
                RuleMark(x: .value("Selected", focus.date))
                    .foregroundStyle(ink.opacity(0.42))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .accessibilityHidden(true)
            }
            PointMark(x: .value("Date", focus.date), y: .value(unit.rawValue, focus.value))
                .symbol {
                    Circle().fill(ink)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 2))
                        .frame(width: 21, height: 21)
                        .background(ink.opacity(0.2), in: Circle())
                }
        }
        .chartXScale(domain: start...today, range: .plotDimension(padding: 12))
        .chartYScale(domain: bottom...(high + pad))
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) {
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                    .foregroundStyle(Color.primary.opacity(0.09))
                AxisValueLabel().font(.caption2.monospacedDigit())
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisValueLabel {
                    if let date = value.as(Date.self) { Text(InsightsFormatters.monthDay(date)) }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { point in
                        select(point.x, data: data, proxy: proxy, geo: geo)
                    }
                    .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { drag in
                        guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                        select(drag.location.x, data: data, proxy: proxy, geo: geo)
                    })
            }
        }
    }

    private func select(_ x: CGFloat, data: [WeightPoint], proxy: ChartProxy, geo: GeometryProxy) {
        let frame: CGRect
        if #available(iOS 17, *), let plot = proxy.plotFrame { frame = geo[plot] }
        else { frame = geo[proxy.plotAreaFrame] }
        guard let date = proxy.value(atX: max(0, min(frame.width, x - frame.minX)), as: Date.self),
              let nearest = data.min(by: { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }),
              nearest.date != selected else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { selected = nearest.date }
        Haptics.tick()
    }
}

private struct WeightEditor: View {
    @EnvironmentObject private var journal: JournalStore
    @Environment(\.dismiss) private var dismiss
    let date: Date
    @State var unit: WeightUnit
    var onChange: (Date?) -> Void
    @State private var input = ""
    @State private var confirming = false
    @State private var dayChanged = false
    @FocusState private var focused: Bool

    private var existing: Double? { journal.weights[AppDateKey.key(for: date)] }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    Text(existing == nil ? "Log weight" : "Update weight").font(.title2.bold())
                    Spacer()
                    PanelCloseButton()
                }
                HStack {
                    TextField("0.0", text: $input)
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .keyboardType(.decimalPad).focused($focused)
                        .accessibilityLabel("Weight")
                    Picker("Units", selection: $unit) {
                        ForEach(WeightUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).frame(width: 122)
                }
                .padding(12).macroSurface(in: RoundedRectangle(cornerRadius: 16), fallback: Color.primary.opacity(0.05))
                if !input.isEmpty && unit.parse(input) == nil {
                    Text("Enter a positive weight with up to two decimal places.").font(.footnote)
                }
                Button {
                    guard let amount = unit.parse(input) else { return }
                    guard journal.logWeight(amount, in: unit, on: date) else {
                        dayChanged = true
                        return
                    }
                    onChange(Calendar.current.startOfDay(for: date))
                    Haptics.play(.saved)
                    dismiss()
                } label: {
                    Text(existing == nil ? "Save weight" : "Update weight")
                        .font(.headline).foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color.primary, in: Capsule())
                }
                .buttonStyle(ResponsivePress()).disabled(unit.parse(input) == nil)
                .opacity(unit.parse(input) == nil ? 0.4 : 1)
                if existing != nil {
                    Button("Delete entry", role: .destructive) { confirming = true }
                        .font(.subheadline)
                        .confirmationDialog("Delete this weight?", isPresented: $confirming) {
                            Button("Delete weight", role: .destructive) {
                                journal.removeWeight(on: date)
                                onChange(nil)
                                dismiss()
                            }
                        }
                }
            }
            .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 24)
        }
        .onAppear {
            fill()
            focused = true
        }
        .alert("The day changed", isPresented: $dayChanged) {
            Button("Close") { dismiss() }
        } message: {
            Text("Open the weight editor again to log today’s weight.")
        }
        .onChange(of: unit) { next in
            let prior: WeightUnit = next == .kg ? .lb : .kg
            if let value = prior.parse(input) { input = display(prior.kilograms(value)) }
            Haptics.tick()
        }
    }

    private func display(_ kg: Double) -> String {
        unit.display(kg).formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
    }

    private func fill() {
        input = existing.map(display) ?? ""
    }
}

// MARK: - Supporting Views & Formatters

private struct InsightsDateFilterSheet: View {
    @Binding var selectedDate: Date?
    @Environment(\.dismiss) private var dismiss
    @State private var draftDate: Date

    init(selectedDate: Binding<Date?>) {
        _selectedDate = selectedDate
        _draftDate = State(initialValue: selectedDate.wrappedValue ?? Date())
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                DatePicker("Select Day", selection: $draftDate, in: ...Date(), displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .padding(.horizontal)
            }
            .navigationTitle("Filter by Date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") {
                        selectedDate = nil
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        selectedDate = draftDate
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

private enum InsightsFormatters {
    private static let num: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    private static let shortDayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE"
        return f
    }()

    private static let monthDayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return f
    }()

    private static let calloutFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE, MMM d"
        return f
    }()

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        return f
    }()

    static func number(_ v: Int) -> String { num.string(from: NSNumber(value: v)) ?? "\(v)" }

    static func compactCalories(_ v: Int) -> String {
        if v >= 1000 {
            let k = Double(v) / 1000.0
            return k.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(k))k" : String(format: "%.1fk", k)
        }
        return "\(v)"
    }

    static func shortWeekday(_ d: Date) -> String { shortDayFmt.string(from: d) }
    static func monthDay(_ d: Date) -> String { monthDayFmt.string(from: d) }
    static func calloutDate(_ d: Date) -> String { calloutFmt.string(from: d) }
    static func time(_ d: Date) -> String { timeFmt.string(from: d) }

    static func daySectionTitle(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return calloutFmt.string(from: date)
    }
}
