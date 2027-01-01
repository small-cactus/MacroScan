import Charts
import SwiftUI
import UIKit

enum InsightsSection: String, CaseIterable, Identifiable {
    case analytics = "Overview"
    case history = "History"

    var localizedLabel: String {
        switch self {
        case .analytics: return String(localized: "Overview")
        case .history: return String(localized: "History")
        }
    }

    var id: String { rawValue }
}

private enum InsightsTimeframe: Int, CaseIterable, Identifiable {
    case week = 7
    case month = 30

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .week: return String(localized: "7D")
        case .month: return String(localized: "30D")
        }
    }
}

private enum HistoryFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case photos = "Photos"
    case typed = "Typed"
    case barcode = "Barcode"
    case usda = "USDA"

    var localizedLabel: String {
        switch self {
        case .all: return String(localized: "All")
        case .photos: return String(localized: "Photos")
        case .typed: return String(localized: "Typed")
        case .barcode: return String(localized: "Barcode")
        case .usda: return String(localized: "USDA")
        }
    }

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
            return meal.usedUSDA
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

private struct NutritionPeriod {
    let days: [DayBucket]
    let focused: DayBucket?
    let logged: [DayBucket]

    init(days: [DayBucket], selection: String?) {
        self.days = days
        focused = days.first { $0.dateKey == selection }
        logged = days.filter(\.isLogged)
    }

    func amount(_ key: KeyPath<DayBucket, Double>) -> Int {
        if let focused { return Int(focused[keyPath: key].rounded()) }
        guard !logged.isEmpty else { return 0 }
        let total = logged.reduce(0.0) { $0 + $1[keyPath: key] }
        return Int((total / Double(logged.count)).rounded())
    }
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
    @FocusState private var searchingMeals: Bool
    @State private var searchText = ""
    @State private var selectedFilter: HistoryFilter = .all
    @State private var selectedFilterDate: Date?
    @State private var showDatePickerSheet = false
    @State private var showClearAllAlert = false

    // Detail & Fix state
    @State private var selectedMealForDetail: MealEntry?
    @State private var correction: MealCorrection?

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

    private var filteredHistoryMeals: [MealEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filterKey = selectedFilterDate.map { AppDateKey.key(for: $0) }

        return journal.entries.filter { meal in
            if !selectedFilter.matches(meal) { return false }
            if let filterKey, AppDateKey.key(for: meal.parsedDate) != filterKey { return false }
            if !query.isEmpty {
                let nameMatch = meal.productName.localizedStandardContains(query)
                let summaryMatch = (meal.nutrients.details?.bestSummary ?? "").localizedStandardContains(query)
                let ingredientMatch = (meal.nutrients.ingredients ?? []).contains { $0.name.localizedStandardContains(query) }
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
                    } else if !canStartFirstMeal || hasHistoryFilters {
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
                            Text(section.localizedLabel).tag(section)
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
            .animation(motion.control, value: selectedFilter)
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
                    correction = MealCorrection(meal: target)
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
            .mealCorrectionSheet($correction)
            .alert("Clear Meal History?", isPresented: $showClearAllAlert) {
                Button("Clear All", role: .destructive) {
                    journal.clearJournal()
                    selectedDayKey = nil
                    clearHistoryFilters()
                    Haptics.warning()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes all logged meals from this iPhone. Your daily goals will be kept.")
            }
            .onChange(of: selectedFilter) { _ in
                searchingMeals = false
                Haptics.selection()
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
        let period = NutritionPeriod(days: timeframeDays, selection: selectedDayKey)
        return VStack(spacing: 14) {
            WeightTrend()
            if !canStartFirstMeal { calorieSummaryCard(period) }
            dailyMacros(period)
        }
        .padding(.horizontal, 18)
    }

    private func calorieSummaryCard(_ period: NutritionPeriod) -> some View {
        let headerValue = InsightsFormatters.number(period.amount(\.calories))
        let headerCaption = period.focused.map { InsightsFormatters.calloutDate($0.date) } ?? String(localized: "Daily average")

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
                        .buttonStyle(ResponsivePress())
                    }
                }
                .padding(3)
                .macroSurface(in: Capsule(), fallback: Color.primary.opacity(0.06))
            }

            if period.logged.isEmpty {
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
                simpleCalorieChart(period.days)
                    .frame(height: 175)
            }
        }
        .padding(16)
        .macroCard(22)
    }

    private func simpleCalorieChart(_ days: [DayBucket]) -> some View {
        let maximum = max(days.map(\.calories).max() ?? 0, Double(calGoal), 800)
        let chartYMax = ceil((maximum * 1.24) / 500.0) * 500.0
        return Chart {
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

            ForEach(days) { day in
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
                        let key = AppDateKey.key(for: date)
                        guard days.contains(where: { $0.dateKey == key }) else { return }
                        selectDay(key)
                    }
            }
        }
    }

    private func selectDay(_ key: String) {
        withAnimation(motion.control) {
            selectedDayKey = selectedDayKey == key ? nil : key
        }
        Haptics.selection()
    }

    private func dailyMacros(_ period: NutritionPeriod) -> some View {
        let subtitle = period.focused.map { InsightsFormatters.daySectionTitle($0.date) }
            ?? (period.logged.isEmpty ? String(localized: "No meals") :
                (period.logged.count == 1 ? String(localized: "Average · 1 day") : String(localized: "Average · \(period.logged.count) days")))
        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Daily macros").font(.system(.headline, design: .rounded))
                Spacer(minLength: 8)
                Text(subtitle).font(.subheadline.weight(.medium))
                    .foregroundStyle(MacroPalette.caption)
                    .multilineTextAlignment(.trailing)
            }
            macroRow(String(localized: "Protein"), MacroPalette.proteinIcon, MacroPalette.protein, \.protein, activeGoals.proteins, period)
            macroRow(String(localized: "Carbs"), MacroPalette.carbsIcon, MacroPalette.carbs, \.carbs, activeGoals.carbohydrates, period)
            macroRow(String(localized: "Fat"), MacroPalette.fatIcon, MacroPalette.fat, \.fat, activeGoals.fats, period)
        }
        .padding(16)
        .macroCard(22)
    }

    private func macroRow(_ title: String, _ icon: String, _ tint: Color, _ key: KeyPath<DayBucket, Double>,
                          _ goal: Int, _ period: NutritionPeriod) -> some View {
        let grams = period.amount(key)
        let peak = max(period.days.map { $0[keyPath: key] }.max() ?? 0, Double(goal), 1)
        return HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(.subheadline, design: .rounded, weight: .semibold))
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(grams)g").font(.system(.title3, design: .rounded, weight: .bold))
                        .contentTransition(.numericText())
                    if goal > 0 {
                        Text("/ \(goal)g").font(.system(.subheadline, design: .rounded))
                            .foregroundStyle(MacroPalette.caption)
                    }
                }
                .environment(\.layoutDirection, .leftToRight)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(minWidth: 116, alignment: .leading)
            .layoutPriority(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(goal > 0 ? String(localized: "\(grams) grams of \(goal)") : String(localized: "\(grams) grams"))
            GeometryReader { proxy in
                let step = proxy.size.width / CGFloat(period.days.count)
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(period.days) { day in
                        let selected = day.dateKey == selectedDayKey
                        let ratio = max(0, day[keyPath: key]) / peak
                        Capsule()
                            .fill(day.isLogged || selected ? tint : Color.secondary)
                            .opacity(selected ? 1 : !day.isLogged ? 0.28 : period.focused == nil ? 0.88 : 0.35)
                            .frame(width: min(10, step * 0.68), height: max(3, proxy.size.height * ratio))
                            .frame(width: step)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
                .contentShape(Rectangle())
                .onTapGesture { point in
                    guard step > 0 else { return }
                    let index = min(max(Int(point.x / step), 0), period.days.count - 1)
                    selectDay(period.days[index].dateKey)
                }
            }
            .frame(height: 36)
            .accessibilityHidden(true)
        }
    }

    // MARK: - History

    private var hasHistoryFilters: Bool {
        selectedFilterDate != nil || selectedFilter != .all
    }

    private func clearHistoryFilters() {
        searchingMeals = false
        searchText = ""
        selectedFilter = .all
        selectedFilterDate = nil
    }

    private var canStartFirstMeal: Bool {
        journal.entries.isEmpty && journal.pendingJobs.isEmpty && journal.activePreviewJob == nil
    }

    private var historyContent: some View {
        let groups = groupedHistoryDays
        let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let filtered = searching || hasHistoryFilters
        return VStack(spacing: 18) {
            if !canStartFirstMeal || filtered { historySearch }
            if hasHistoryFilters {
                HStack {
                    Text([selectedFilter == .all ? nil : selectedFilter.localizedLabel,
                          selectedFilterDate.map(InsightsFormatters.calloutDate)]
                        .compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(MacroPalette.caption)
                    Spacer()
                    Button("Clear filters") {
                        selectedFilter = .all
                        selectedFilterDate = nil
                    }
                    .buttonStyle(ResponsivePress())
                }
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .padding(.horizontal, 6)
            }
            if groups.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: filtered ? "magnifyingglass" : "clock.arrow.circlepath")
                        .font(.largeTitle.weight(.light))
                        .foregroundStyle(MacroPalette.caption)
                    Text(filtered ? String(localized: "No matching meals") : String(localized: "No meals logged yet"))
                        .font(.system(.headline, design: .rounded))
                    if filtered {
                        Button("Show all meals") { clearHistoryFilters() }
                            .buttonStyle(ResponsivePress())
                            .font(.subheadline.weight(.medium))
                    }
                }
                .padding(.vertical, 50)
            } else {
                LazyVStack(spacing: 24) {
                    ForEach(groups) { group in
                        VStack(spacing: 10) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(InsightsFormatters.daySectionTitle(group.dayDate))
                                    .font(.system(.title3, design: .rounded, weight: .bold))
                                    .accessibilityAddTraits(.isHeader)
                                Spacer(minLength: 6)
                                Text("\(InsightsFormatters.number(group.totalCalories)) cal")
                                    .font(.system(.subheadline, design: .rounded, weight: .medium))
                                    .foregroundStyle(MacroPalette.caption)
                                    .monospacedDigit()
                                    .accessibilityLabel(filtered
                                        ? String(localized: "\(group.totalCalories) calories in matching meals")
                                        : String(localized: "\(group.totalCalories) calories"))
                            }
                            .padding(.horizontal, 4)

                            VStack(spacing: 16) {
                                ForEach(group.meals) { meal in
                                    historyMealRow(meal).transition(motion.row)
                                }
                            }
                            .padding(12)
                            .macroCard(24)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 18)
    }

    private var historySearch: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(MacroPalette.caption)
                TextField("Search meals", text: $searchText, prompt: Text("Search meals").foregroundColor(MacroPalette.caption))
                    .focused($searchingMeals)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                        searchingMeals = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(MacroPalette.caption)
                            .frame(width: 38, height: 44)
                    }
                    .buttonStyle(ResponsivePress())
                    .accessibilityLabel("Clear search")
                }
            }
            .font(.system(.body, design: .rounded))
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .frame(minHeight: 46)
            .macroSurface(in: Capsule())

            Menu {
                Picker("Source", selection: $selectedFilter) {
                    ForEach(HistoryFilter.allCases) { filter in
                        Text(filter.localizedLabel).tag(filter)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Button {
                    searchingMeals = false
                    showDatePickerSheet = true
                } label: {
                    Label("Filter by date", systemImage: "calendar")
                }
            } label: {
                Image(systemName: hasHistoryFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                    .font(.body.weight(.semibold))
                    .frame(width: 46, height: 46)
                    .macroGlass(in: Circle(), interactive: true)
            }
            .tint(.primary)
            .accessibilityLabel("Filter meals")
        }
    }

    private func historyMealRow(_ meal: MealEntry) -> some View {
        Button {
            Haptics.selection()
            selectedMealForDetail = meal
        } label: {
            HStack(spacing: 12) {
                HomeMealThumb(meal: meal, fallback: journal.thumbnail(for: meal.scanId), size: 60, cornerRadius: 14)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(meal.displayTitle)
                            .font(.system(.body, design: .rounded, weight: .semibold))
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .allowsTightening(true)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Text(InsightsFormatters.time(meal.parsedDate))
                            .font(.system(.caption, design: .rounded, weight: .medium))
                            .foregroundStyle(MacroPalette.caption)
                            .fixedSize()
                    }
                    MealMacroAmounts(meal: meal)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress(scale: 0.984))
        .contextMenu {
            Button {
                journal.repeatMeal(meal)
            } label: {
                Label("Log Again Today", systemImage: "arrow.counterclockwise")
            }
            Button {
                correction = MealCorrection(meal: meal)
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
}

// MARK: - Weight history

private extension WeightUnit {
    var localizedSymbol: String {
        let formatter = MeasurementFormatter()
        formatter.unitStyle = .medium
        return formatter.string(from: self == .kg ? UnitMass.kilograms : UnitMass.pounds)
    }
}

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
    @State private var editingTarget = false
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
                    Label(recorded ? String(localized: "Edit today") : String(localized: "Log weight"), systemImage: recorded ? "pencil" : "plus")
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
                            Text(unit.localizedSymbol).font(.headline).foregroundStyle(MacroPalette.caption)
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
                                Image(systemName: abs(delta) < 0.05 ? "arrow.forward" : delta > 0 ? "arrow.up.right" : "arrow.down.right")
                                Text("\(formatted(abs(delta))) \(unit.localizedSymbol)")
                            }
                            .font(.system(.subheadline, design: .rounded, weight: .bold))
                            .foregroundStyle(ink)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(ink.opacity(0.12), in: Capsule())
                            Text("since \(InsightsFormatters.monthDay(first.date))")
                                .font(.caption).foregroundStyle(MacroPalette.caption)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Change since \(InsightsFormatters.monthDay(first.date)), \(formatted(delta)) \(unit.localizedSymbol)")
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
                    Text(all.isEmpty ? String(localized: "Log your first weight to start your graph.") : String(localized: "No weights in this period. Try All."))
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
            Button {
                Haptics.play(.unfold)
                editingTarget = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "target")
                    Text("Target weight")
                    Spacer(minLength: 2)
                    if let target = journal.targetWeightKg {
                        Text(unit.display(target).formatted(.number.precision(.fractionLength(0...2))) + " " + unit.localizedSymbol)
                            .monospacedDigit().bold()
                    }
                    Image(systemName: journal.targetWeightKg == nil ? "plus" : "chevron.forward")
                        .font(.caption.bold()).foregroundStyle(MacroPalette.caption)
                }
                .font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("weight.target")
            .buttonStyle(ResponsivePress())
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
        .sheet(isPresented: $editingTarget) {
            WeightEditor(date: nil, unit: unit) { _ in }
                .macroPanel([.height(journal.targetWeightKg == nil ? 235 : 278), .large])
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
                    LineMark(x: .value("Date", point.date), y: .value(unit.localizedSymbol, point.value))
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
            PointMark(x: .value("Date", focus.date), y: .value(unit.localizedSymbol, focus.value))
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
    // Only a weigh-in has a date. A target never creates or edits a graph point.
    let date: Date?
    @State var unit: WeightUnit
    var onChange: (Date?) -> Void
    @State private var input = ""
    @State private var confirming = false
    @State private var dayChanged = false
    @FocusState private var focused: Bool

    private var existing: Double? {
        guard let date else { return journal.targetWeightKg }
        return journal.weights[AppDateKey.key(for: date)]
    }

    private var title: String {
        if date == nil { return String(localized: "Target weight") }
        return existing == nil ? String(localized: "Log weight") : String(localized: "Update weight")
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    Text(title).font(.title2.bold())
                    Spacer()
                    PanelCloseButton()
                }
                HStack {
                    TextField(0.formatted(.number.precision(.fractionLength(1))), text: $input)
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .keyboardType(.decimalPad).focused($focused)
                        .accessibilityLabel(date == nil ? Text("Target weight") : Text("Weight"))
                    Picker("Units", selection: $unit) {
                        ForEach(WeightUnit.allCases, id: \.self) { Text($0.localizedSymbol).tag($0) }
                    }
                    .pickerStyle(.segmented).frame(width: 122)
                }
                .padding(12).macroSurface(in: RoundedRectangle(cornerRadius: 16), fallback: Color.primary.opacity(0.05))
                if !input.isEmpty && unit.parse(input) == nil {
                    Text("Enter a positive weight with up to two decimal places.").font(.footnote)
                }
                Button {
                    guard let amount = unit.parse(input) else { return }
                    if let date {
                        guard journal.logWeight(amount, in: unit, on: date) else {
                            dayChanged = true
                            return
                        }
                        onChange(Calendar.current.startOfDay(for: date))
                    } else {
                        journal.setWeightTarget(unit.kilograms(amount))
                    }
                    Haptics.play(.saved)
                    dismiss()
                } label: {
                    Text(existing == nil ? String(localized: "Save weight") : String(localized: "Update weight"))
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
                                if let date {
                                    journal.removeWeight(on: date)
                                    onChange(nil)
                                } else {
                                    journal.setWeightTarget(nil)
                                }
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
        f.setLocalizedDateFormatFromTemplate("EEE")
        return f
    }()

    private static let monthDayFmt: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return f
    }()

    private static let calloutFmt: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEMMMd")
        return f
    }()

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        return f
    }()

    static func number(_ v: Int) -> String { num.string(from: NSNumber(value: v)) ?? "\(v)" }

    static func compactCalories(_ v: Int) -> String {
        v.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }

    static func shortWeekday(_ d: Date) -> String { shortDayFmt.string(from: d) }
    static func monthDay(_ d: Date) -> String { monthDayFmt.string(from: d) }
    static func calloutDate(_ d: Date) -> String { calloutFmt.string(from: d) }
    static func time(_ d: Date) -> String { timeFmt.string(from: d) }

    static func daySectionTitle(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return String(localized: "Today") }
        if cal.isDateInYesterday(date) { return String(localized: "Yesterday") }
        return calloutFmt.string(from: date)
    }
}
