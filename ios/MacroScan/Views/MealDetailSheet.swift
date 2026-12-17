import SwiftUI
import UIKit

struct MealDetailSheet: View {
    let meal: MealEntry
    var previewJobId: String? = nil
    var isPreview: Bool = false
    var autoLogged: Bool = false
    var onConfirm: (() -> Void)? = nil
    var onDiscard: (() -> Void)? = nil
    var onFix: ((MealEntry) -> Void)? = nil
    var onDelete: ((MealEntry) -> Void)? = nil
    var onRepeat: ((MealEntry) -> Void)? = nil

    @EnvironmentObject var journal: JournalStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL

    @State private var selectedSection: DetailSection = .nutrition
    @State private var decodedHeroImage: UIImage?

    init(
        meal: MealEntry,
        previewJobId: String? = nil,
        isPreview: Bool = false,
        autoLogged: Bool = false,
        onConfirm: (() -> Void)? = nil,
        onDiscard: (() -> Void)? = nil,
        onFix: ((MealEntry) -> Void)? = nil,
        onDelete: ((MealEntry) -> Void)? = nil,
        onRepeat: ((MealEntry) -> Void)? = nil
    ) {
        self.meal = meal
        self.previewJobId = previewJobId
        self.isPreview = isPreview
        self.autoLogged = autoLogged
        self.onConfirm = onConfirm
        self.onDiscard = onDiscard
        self.onFix = onFix
        self.onDelete = onDelete
        self.onRepeat = onRepeat
    }

    private enum DetailSection: String, CaseIterable, Identifiable {
        case nutrition = "Nutrition"
        case ingredients = "Ingredients"
        case details = "Details"

        var id: String { rawValue }
    }

    // MARK: - Computed Impact Metrics

    private var mealDayKey: String {
        AppDateKey.key(for: meal.parsedDate)
    }

    private var isTodayMeal: Bool {
        isPreview || mealDayKey == journal.todayKey
    }

    private var baseTotals: MacroTotals {
        let dayTotals = isPreview ? journal.todayTotals : (journal.totalsByDay[mealDayKey] ?? MacroTotals())
        if isPreview {
            return dayTotals
        }
        let alreadyIncluded = journal.entries.contains { $0.scanId == meal.scanId }
        guard alreadyIncluded else { return dayTotals }
        return MacroTotals(
            calories: max(0, dayTotals.calories - Double(meal.calories)),
            proteins: max(0, dayTotals.proteins - Double(meal.protein)),
            carbohydrates: max(0, dayTotals.carbohydrates - Double(meal.carbs)),
            fats: max(0, dayTotals.fats - Double(meal.fat)),
            fiber: max(0, dayTotals.fiber - Double(meal.fiber)),
            sodium: max(0, dayTotals.sodium - Double(meal.sodium))
        )
    }

    private var mergedSources: [MealSource] {
        var seen = Set<String>()
        var result: [MealSource] = []
        let combined = (meal.sources ?? []) + (meal.nutrients.details?.sources ?? [])
        for src in combined {
            let key = (src.url ?? src.displayTitle).lowercased()
            if !key.isEmpty && !seen.contains(key) {
                seen.insert(key)
                result.append(src)
            }
        }
        return result
    }

    // MARK: - Body

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 16) {
                heroHeader

                VStack(spacing: 16) {
                    impactCard

                    Picker("Meal Section", selection: $selectedSection) {
                        ForEach(DetailSection.allCases) { section in
                            Text(section.rawValue).tag(section)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedSection) { _ in
                        Haptics.selection()
                    }

                    Group {
                        switch selectedSection {
                        case .nutrition:
                            nutritionSection
                        case .ingredients:
                            ingredientsSection
                        case .details:
                            detailsSection
                        }
                    }
                    .animation(.easeInOut(duration: 0.2), value: selectedSection)

                    if !isPreview, (onRepeat != nil || onDelete != nil) {
                        inlineActionRow
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 28)
            }
        }
        .background(MacroPalette.canvas(for: colorScheme).ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isPreview {
                stickyBottomDock
            }
        }
        .onAppear {
            decodedHeroImage = meal.decodedImage()
        }
        .onChange(of: meal.scanId) { _ in
            decodedHeroImage = meal.decodedImage()
        }
    }

    // MARK: - Hero Header

    private var heroHeader: some View {
        let hasPhoto = decodedHeroImage != nil
        let heroHeight: CGFloat = hasPhoto ? 295 : 210

        return ZStack(alignment: .bottomLeading) {
            if let image = decodedHeroImage {
                Color.clear
                    .frame(height: heroHeight)
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
            } else {
                ZStack {
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color(red: 0.14, green: 0.15, blue: 0.19), Color(red: 0.09, green: 0.10, blue: 0.13)]
                            : [Color(red: 0.18, green: 0.20, blue: 0.25), Color(red: 0.10, green: 0.12, blue: 0.16)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "fork.knife")
                        .font(.system(size: 72, weight: .ultraLight))
                        .foregroundStyle(Color.white.opacity(0.08))
                        .offset(x: 90, y: -12)
                }
                .frame(maxWidth: .infinity)
                .frame(height: heroHeight)
            }

            // Top & bottom cinematic scrims
            LinearGradient(
                colors: [
                    Color.black.opacity(0.45),
                    Color.black.opacity(0.04),
                    Color.black.opacity(0.12),
                    Color.black.opacity(0.76)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: heroHeight)

            // Floating Liquid Glass top controls
            VStack {
                HStack(spacing: 8) {
                    MacroGlassContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                Haptics.selection()
                                dismiss()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 36, height: 36)
                            }
                            .buttonStyle(.plain)
                            .macroGlass(in: Circle(), interactive: true, tint: .black, fallbackOpacity: 0.35)
                            .accessibilityLabel("Close")

                            statusPill
                        }
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 8) {
                        if !isPreview, let onDelete {
                            Button {
                                Haptics.warning()
                                onDelete(meal)
                                dismiss()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.system(size: 12, weight: .bold))
                                    Text("Undo")
                                        .font(.system(size: 13, weight: .bold, design: .rounded))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                            }
                            .buttonStyle(.plain)
                            .macroGlass(in: Capsule(), interactive: true, tint: .black, fallbackOpacity: 0.45)
                            .accessibilityLabel("Undo and remove meal")
                        }

                        if let onFix {
                            Button {
                                Haptics.selection()
                                dismiss()
                                onFix(meal)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text("Fix")
                                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                            }
                            .buttonStyle(.plain)
                            .macroGlass(in: Capsule(), interactive: true, tint: .black, fallbackOpacity: 0.35)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)

                Spacer()
            }
            .frame(height: heroHeight)

            // Bottom title & energy summary
            VStack(alignment: .leading, spacing: 6) {
                Text(meal.displayTitle)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("\(Self.formatNumber(meal.calories)) calories")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }

                    HStack(spacing: 4) {
                        Image(systemName: meal.modeEnum.symbolName)
                            .font(.system(size: 10, weight: .semibold))
                        Text(meal.modeEnum.label)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(Color.white.opacity(0.9))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.16)))

                    if meal.hadBarcode == true {
                        Label("Barcode", systemImage: "barcode")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.16)))
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity)
        .frame(height: heroHeight)
    }

    private var statusPill: some View {
        let icon: String
        let text: String

        if isPreview {
            icon = "timer"
            text = "Goal Preview"
        } else if autoLogged {
            icon = "checkmark.circle.fill"
            text = "Looked eaten · Logged"
        } else {
            icon = "checkmark.circle.fill"
            text = "Logged · \(Self.formatTime(meal.parsedDate))"
        }

        return HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
            Text(text)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .frame(height: 36)
        .macroGlass(in: Capsule(), interactive: false, tint: .black, fallbackOpacity: 0.42)
    }

    // MARK: - "If you eat this" / "Impact on today" Card

    private var impactCard: some View {
        let title: String = if isPreview {
            "If you eat this"
        } else if isTodayMeal {
            "Impact on today"
        } else {
            "Impact on \(Self.shortDateLabel(meal.parsedDate))"
        }

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                Spacer()
                Text("+\(Self.formatNumber(meal.calories)) cal")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }

            if let goals = journal.goals, goals.hasCalorieGoal {
                let beforeCal = Int(round(baseTotals.calories))
                let afterCal = beforeCal + meal.calories
                let beforeLeft = goals.calories - beforeCal
                let afterLeft = goals.calories - afterCal

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(deltaCalorieText(beforeLeft: beforeLeft, afterLeft: afterLeft))
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("\(Self.formatNumber(afterCal)) / \(Self.formatNumber(goals.calories))")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    // Monochrome progress bar
                    segmentedProgressBar(
                        beforeValue: Double(beforeCal),
                        addedValue: Double(meal.calories),
                        goalValue: Double(goals.calories),
                        addedColor: .primary
                    )
                }

                // Sleek single-line remaining macro summary (zero duplication with Nutrition tab rings)
                HStack(spacing: 12) {
                    compactRemainingPill(
                        label: "P",
                        color: MacroPalette.protein,
                        afterLeft: goals.proteins - (Int(round(baseTotals.proteins)) + meal.protein),
                        hasGoal: goals.proteins > 0
                    )
                    compactRemainingPill(
                        label: "C",
                        color: MacroPalette.carbs,
                        afterLeft: goals.carbohydrates - (Int(round(baseTotals.carbohydrates)) + meal.carbs),
                        hasGoal: goals.carbohydrates > 0
                    )
                    compactRemainingPill(
                        label: "F",
                        color: MacroPalette.fat,
                        afterLeft: goals.fats - (Int(round(baseTotals.fats)) + meal.fat),
                        hasGoal: goals.fats > 0
                    )
                    Spacer(minLength: 0)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Adds \(Self.formatNumber(meal.calories)) calories · \(meal.protein)g P · \(meal.carbs)g C · \(meal.fat)g F")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text("Set a daily calorie goal in Insights to preview remaining calories before you eat.")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(MacroPalette.cardSurface(for: colorScheme))
        )
    }

    private func compactRemainingPill(label: String, color: Color, afterLeft: Int, hasGoal: Bool) -> some View {
        let isOver = hasGoal && afterLeft < 0
        return HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            if hasGoal {
                Text(isOver ? "\(abs(afterLeft))g \(label) over" : "\(afterLeft)g \(label) left")
                    .font(.system(size: 12.5, weight: isOver ? .bold : .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isOver ? .primary : .secondary)
            } else {
                Text("\(label) tracked")
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func deltaCalorieText(beforeLeft: Int, afterLeft: Int) -> String {
        let beforeText = beforeLeft >= 0 ? Self.formatNumber(beforeLeft) : "-\(Self.formatNumber(abs(beforeLeft)))"
        if afterLeft >= 0 {
            return "\(beforeText) → \(Self.formatNumber(afterLeft)) calories left"
        } else {
            return "\(beforeText) → \(Self.formatNumber(abs(afterLeft))) calories over"
        }
    }

    private func segmentedProgressBar(
        beforeValue: Double,
        addedValue: Double,
        goalValue: Double,
        addedColor: Color
    ) -> some View {
        let safeGoal = max(1, goalValue)
        let beforeFrac = min(1.0, max(0.0, beforeValue / safeGoal))
        let totalFrac = min(1.0, max(0.0, (beforeValue + addedValue) / safeGoal))

        return GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))

                // Existing intake + meal contribution layered cleanly
                if totalFrac > 0 {
                    Capsule()
                        .fill(addedColor)
                        .frame(width: max(8, width * CGFloat(totalFrac)))
                }

                if beforeFrac > 0.015 {
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.42 : 0.25))
                        .frame(width: max(8, width * CGFloat(beforeFrac)))
                }
            }
        }
        .frame(height: 10)
    }

    private func macroDeltaChip(
        name: String,
        icon: String,
        color: Color,
        added: Int,
        before: Int,
        goal: Int
    ) -> some View {
        let afterLeft = goal - (before + added)
        let isOver = goal > 0 && afterLeft < 0

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(color)
                Text(name)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text("+\(added)g")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)

            if goal > 0 {
                Text(isOver ? "\(abs(afterLeft))g over" : "\(afterLeft)g left")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isOver ? Color.red : .secondary)
                    .lineLimit(1)
            } else {
                Text("\(before + added)g total")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.tertiarySystemGroupedBackground))
        )
    }

    // MARK: - Nutrition Tab

    private var nutritionSection: some View {
        let macroCals = Double(meal.protein * 4 + meal.carbs * 4 + meal.fat * 9)
        let proShare = macroCals > 0 ? Double(meal.protein * 4) / macroCals : 0
        let carbShare = macroCals > 0 ? Double(meal.carbs * 4) / macroCals : 0
        let fatShare = macroCals > 0 ? Double(meal.fat * 9) / macroCals : 0

        return VStack(spacing: 12) {
            HStack(spacing: 10) {
                macroPillCard(
                    title: "Protein",
                    grams: meal.protein,
                    share: proShare,
                    goal: journal.goals?.proteins ?? 0,
                    icon: MacroPalette.proteinIcon,
                    color: MacroPalette.protein
                )
                macroPillCard(
                    title: "Carbs",
                    grams: meal.carbs,
                    share: carbShare,
                    goal: journal.goals?.carbohydrates ?? 0,
                    icon: MacroPalette.carbsIcon,
                    color: MacroPalette.carbs
                )
                macroPillCard(
                    title: "Fat",
                    grams: meal.fat,
                    share: fatShare,
                    goal: journal.goals?.fats ?? 0,
                    icon: MacroPalette.fatIcon,
                    color: MacroPalette.fat
                )
            }

            VStack(spacing: 0) {
                metricRow(
                    icon: "flame.fill",
                    iconColor: .primary,
                    title: "Calories",
                    value: "\(Self.formatNumber(meal.calories)) calories"
                )
                Divider().padding(.leading, 44)
                metricRow(
                    icon: "leaf.fill",
                    iconColor: .secondary,
                    title: "Fiber",
                    value: "\(meal.fiber) g"
                )
                Divider().padding(.leading, 44)
                metricRow(
                    icon: "drop.triangle.fill",
                    iconColor: .secondary,
                    title: "Sodium",
                    value: "\(Self.formatNumber(meal.sodium)) mg"
                )
                if let serving = meal.nutrients.details?.servingSize?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !serving.isEmpty {
                    Divider().padding(.leading, 44)
                    metricRow(
                        icon: "scalemass.fill",
                        iconColor: .secondary,
                        title: "Serving Size",
                        value: serving
                    )
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(MacroPalette.cardSurface(for: colorScheme))
            )
        }
    }

    private func macroPillCard(
        title: String,
        grams: Int,
        share: Double,
        goal: Int,
        icon: String,
        color: Color
    ) -> some View {
        let pctOfGoal: String? = goal > 0 ? "\(Int(round(Double(grams) / Double(goal) * 100)))% goal" : nil

        return VStack(spacing: 8) {
            MacroRingView(progress: share, size: 44, lineWidth: 4.5, color: color) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(color)
            }

            VStack(spacing: 2) {
                Text("\(grams)g")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                Text(title)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                Text(pctOfGoal ?? "\(Int(round(share * 100)))% cal")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(color)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(MacroPalette.cardSurface(for: colorScheme))
        )
    }

    private func metricRow(icon: String, iconColor: Color, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 24)
            Text(title)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(.primary)
            Spacer()
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    // MARK: - Ingredients Tab

    private var ingredientsSection: some View {
        let items = meal.nutrients.ingredients ?? []

        return Group {
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("No ingredients listed")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text("Try Accurate or Deep Search mode for a fuller ingredient breakdown.")
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .padding(.horizontal, 20)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        HStack(alignment: .top, spacing: 12) {
                            Circle()
                                .fill(MacroPalette.protein.opacity(0.2))
                                .frame(width: 8, height: 8)
                                .padding(.top, 7)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name)
                                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.primary)
                                if let desc = item.description?.trimmingCharacters(in: .whitespacesAndNewlines),
                                   !desc.isEmpty {
                                    Text(desc)
                                        .font(.system(size: 13, weight: .regular, design: .rounded))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }

                            Spacer(minLength: 8)

                            if let raw = item.wikipediaLink, let url = URL(string: raw) {
                                Button {
                                    Haptics.selection()
                                    openURL(url)
                                } label: {
                                    HStack(spacing: 4) {
                                        Text("Wiki")
                                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                                        Image(systemName: "arrow.up.right")
                                            .font(.system(size: 10, weight: .bold))
                                    }
                                    .foregroundStyle(MacroPalette.fat)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(MacroPalette.fat.opacity(0.12)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)

                        if index < items.count - 1 {
                            Divider().padding(.leading, 36)
                        }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.75)
                )
            }
        }
    }

    // MARK: - Details Tab

    private var detailsSection: some View {
        let summary = meal.nutrients.details?.bestSummary.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prepTime = meal.nutrients.details?.prepTime?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let serving = meal.nutrients.details?.servingSize?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let wikiURL: URL? = meal.nutrients.details?.wikipediaLink.flatMap { URL(string: $0) }
        let sources = mergedSources

        return VStack(spacing: 12) {
            if !summary.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Summary")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(.secondary)
                    Text(summary)
                        .font(.system(size: 15, weight: .regular, design: .rounded))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.75)
                )
            }

            VStack(spacing: 0) {
                metricRow(
                    icon: meal.modeEnum.symbolName,
                    iconColor: .primary,
                    title: "Scan Mode",
                    value: meal.modeEnum.label
                )
                if !serving.isEmpty {
                    Divider().padding(.leading, 44)
                    metricRow(icon: "scalemass.fill", iconColor: .secondary, title: "Serving", value: serving)
                }
                if !prepTime.isEmpty {
                    Divider().padding(.leading, 44)
                    metricRow(icon: "clock.fill", iconColor: MacroPalette.carbs, title: "Prep Time", value: prepTime)
                }
                if let elapsed = meal.scanMetadata?.processingTime, !elapsed.isEmpty {
                    Divider().padding(.leading, 44)
                    metricRow(icon: "timer", iconColor: .secondary, title: "Analysis Time", value: "\(elapsed)s")
                }
                if let category = meal.nutrients.type ?? meal.nutrients.foodClass, !category.isEmpty {
                    Divider().padding(.leading, 44)
                    metricRow(icon: "tag.fill", iconColor: MacroPalette.protein, title: "Category", value: category.capitalized)
                }
                if meal.hasDrawing == true {
                    Divider().padding(.leading, 44)
                    metricRow(icon: "lasso", iconColor: MacroPalette.fat, title: "Selection", value: "Circle to Scan")
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.75)
            )

            if wikiURL != nil || !sources.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Sources & References")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 8)

                    if let wikiURL {
                        sourceRow(title: "Wikipedia · \(meal.productName)", subtitle: "Encyclopedia reference", url: wikiURL, icon: "book.closed.fill")
                        if !sources.isEmpty {
                            Divider().padding(.leading, 44)
                        }
                    }

                    ForEach(Array(sources.enumerated()), id: \.element.id) { index, src in
                        if let raw = src.url, let url = URL(string: raw) {
                            sourceRow(
                                title: src.displayTitle,
                                subtitle: url.host ?? "USDA FoodData Central",
                                url: url,
                                icon: "checkmark.seal.fill"
                            )
                        } else {
                            HStack(spacing: 12) {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(MacroPalette.protein)
                                    .frame(width: 24)
                                Text(src.displayTitle)
                                    .font(.system(size: 14.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                        }

                        if index < sources.count - 1 {
                            Divider().padding(.leading, 44)
                        }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.75)
                )
            }
        }
    }

    private func sourceRow(title: String, subtitle: String, url: URL, icon: String) -> some View {
        Button {
            Haptics.selection()
            openURL(url)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(MacroPalette.fat)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(subtitle)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Inline Bottom Actions (Logged View)

    private var inlineActionRow: some View {
        HStack(spacing: 10) {
            if let onDelete {
                Button {
                    Haptics.warning()
                    onDelete(meal)
                    dismiss()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 13.5, weight: .bold))
                        Text("Undo Log")
                            .font(.system(size: 14.5, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                    )
                }
                .buttonStyle(.plain)
            }

            if let onRepeat {
                Button {
                    Haptics.impact(.medium)
                    onRepeat(meal)
                    dismiss()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Log Again")
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(
                        Capsule()
                            .fill(MacroPalette.cardSurface(for: colorScheme))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(MacroPalette.cardBorder(for: colorScheme), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 4)
    }

    // MARK: - Sticky Bottom Dock (Preview Mode Only)

    private var stickyBottomDock: some View {
        VStack(spacing: 0) {
            Divider()
                .opacity(0.45)

            HStack(spacing: 10) {
                Button {
                    Haptics.impact(.light)
                    onDiscard?()
                    dismiss()
                } label: {
                    Text("Discard")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 20)
                        .frame(height: 48)
                        .background(
                            Capsule()
                                .fill(Color(.tertiarySystemFill))
                        )
                }
                .buttonStyle(.plain)

                Button {
                    Haptics.play(.saved)
                    onConfirm?()
                    dismiss()
                } label: {
                    Text("Add to Today")
                        .roundedFont(16, weight: .bold)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .background(Color.primary, in: Capsule())
                }
                .buttonStyle(ResponsivePress())
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 14)
        }
        .background(.ultraThinMaterial)
    }

    // MARK: - Formatting Helpers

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

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return f
    }()

    private static func formatNumber(_ value: Int) -> String {
        numberFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private static func formatTime(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }

    private static func shortDateLabel(_ date: Date) -> String {
        shortDateFormatter.string(from: date)
    }
}
