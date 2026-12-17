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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var motion: AppMotion { AppMotion(reduceMotion) }
    @State private var nutrientPage = 0
    @State private var advancing = true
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

        var localizedLabel: String {
            switch self {
            case .nutrition: return String(localized: "Nutrition")
            case .ingredients: return String(localized: "Ingredients")
            case .details: return String(localized: "Details")
            }
        }

        var id: String { rawValue }
    }

    // MARK: - Computed Impact Metrics

    private var mealDayKey: String {
        AppDateKey.key(for: meal.parsedDate)
    }

    private var isTodayMeal: Bool {
        isPreview || mealDayKey == journal.todayKey
    }

    private var baseCalories: Int {
        let day = isPreview ? journal.todayTotals : journal.totalsByDay[mealDayKey] ?? MacroTotals()
        let logged = Int(day.calories.rounded())
        guard !isPreview, journal.entries.contains(where: { $0.scanId == meal.scanId }) else { return logged }
        return max(0, logged - meal.calories)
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

    private var hasPhoto: Bool {
        meal.nutrients.details?.isTextDescription != true && meal.imageUri?.isEmpty == false
    }

    private var status: String {
        if isPreview { return String(localized: "Preview · Auto-add paused") }
        let date = isTodayMeal ? String(localized: "Today") : Self.shortDateLabel(meal.parsedDate)
        let time = Self.formatTime(meal.parsedDate)
        return autoLogged ? String(localized: "Auto-logged · \(date) · \(time)") : String(localized: "\(date) · \(time)")
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                heroHeader
                VStack(alignment: .leading, spacing: 19) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(status)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(MacroPalette.caption)
                        Text(meal.displayTitle)
                            .font(.system(.title, design: .rounded, weight: .bold))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                    }

                    energySummary

                    Picker("Meal Section", selection: Binding(
                        get: { selectedSection },
                        set: { section in
                            let order = DetailSection.allCases
                            advancing = (order.firstIndex(of: section) ?? 0) > (order.firstIndex(of: selectedSection) ?? 0)
                            selectedSection = section
                        }
                    )) {
                        ForEach(DetailSection.allCases) { section in
                            Text(section.localizedLabel).tag(section)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedSection) { _ in Haptics.tick() }

                    ZStack(alignment: .topLeading) {
                        Group {
                            switch selectedSection {
                            case .nutrition: nutritionSection
                            case .ingredients: ingredientsSection
                            case .details: detailsSection
                            }
                        }
                        .id(selectedSection)
                        .transition(motion.page(forward: advancing))
                    }
                    .animation(motion.control, value: selectedSection)

                    if !isPreview, (onRepeat != nil || onDelete != nil) {
                        inlineActionRow
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 20)
                .padding(.bottom, 26)
                .macroSurface(in: RoundedRectangle(cornerRadius: 28),
                              fallback: MacroPalette.canvas(for: colorScheme), tint: .black.opacity(0.6))
                .background(MacroPalette.canvas(for: colorScheme), in: RoundedRectangle(cornerRadius: 28))
                .padding(.top, hasPhoto ? -28 : 0)
            }
        }
        .background(MacroPalette.canvas(for: colorScheme).ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isPreview { stickyBottomDock }
        }
        .task(id: meal.scanId) {
            guard hasPhoto else { decodedHeroImage = nil; return }
            let entry = meal
            let image = await Task.detached(priority: .userInitiated) {
                entry.decodedImage()?.preparingForDisplay()
            }.value
            guard !Task.isCancelled else { return }
            withAnimation(motion.fade) { decodedHeroImage = image }
        }
    }

    // Reserve the crop before decoding, so neither the title nor the controls move.
    private var heroHeader: some View {
        ZStack(alignment: .top) {
            if hasPhoto {
                Color.primary.opacity(0.06)
                    .frame(height: 239)
                    .overlay {
                        if let image = decodedHeroImage ?? journal.thumbnail(for: previewJobId ?? meal.scanId) {
                            Image(uiImage: image).resizable().scaledToFill()
                        }
                    }
                    .clipped()
            }
            HStack(spacing: 10) {
                Button {
                    Haptics.selection()
                    dismiss()
                } label: {
                    Image(systemName: "xmark").font(.headline)
                        .frame(width: 44, height: 44)
                        .background { MacroSurface(shape: Circle()) { _ in Circle().fill(.regularMaterial) } }
                }
                .accessibilityLabel("Close")
                Spacer()
                if let onFix {
                    Button {
                        Haptics.selection()
                        onFix(meal)
                        dismiss()
                    } label: {
                        Label("Fix estimate", systemImage: "pencil")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).frame(minHeight: 44)
                            .background { MacroSurface(shape: Capsule()) { _ in Capsule().fill(.regularMaterial) } }
                    }
                }
            }
            .buttonStyle(ResponsivePress())
            .padding(.horizontal, 16)
            .padding(.top, 16)
        }
    }

    private var energySummary: some View {
        let goal = journal.goals?.calories ?? 0
        let ratio = goal > 0 ? Double(meal.calories) / Double(goal) : (meal.calories > 0 ? 1.0 : 0)
        return CalorieReadout(label: String(localized: "This meal"), amount: meal.calories, goal: goal,
                              caption: String(localized: "calories"), progress: ratio)
            .environment(\.planRingNamespace, nil)
    }

    // MARK: - Nutrition Tab

    private var nutritionSection: some View {
        let macroCals = Double(meal.protein * 4 + meal.carbs * 4 + meal.fat * 9)
        let proShare = macroCals > 0 ? Double(meal.protein * 4) / macroCals : 0
        let carbShare = macroCals > 0 ? Double(meal.carbs * 4) / macroCals : 0
        let fatShare = macroCals > 0 ? Double(meal.fat * 9) / macroCals : 0

        let serving = meal.nutrients.details?.servingSize?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return VStack(spacing: 16) {
            NutrientPages(selection: $nutrientPage, height: 134) {
                HStack(spacing: 8) {
                    macroPillCard(
                        title: String(localized: "Protein"),
                        grams: meal.protein,
                        share: proShare,
                        goal: journal.goals?.proteins ?? 0,
                        icon: MacroPalette.proteinIcon,
                        color: MacroPalette.protein
                    )
                    macroPillCard(
                        title: String(localized: "Carbs"),
                        grams: meal.carbs,
                        share: carbShare,
                        goal: journal.goals?.carbohydrates ?? 0,
                        icon: MacroPalette.carbsIcon,
                        color: MacroPalette.carbs
                    )
                    macroPillCard(
                        title: String(localized: "Fat"),
                        grams: meal.fat,
                        share: fatShare,
                        goal: journal.goals?.fats ?? 0,
                        icon: MacroPalette.fatIcon,
                        color: MacroPalette.fat
                    )
                }
            } secondary: {
                HStack(spacing: 8) {
                    nutrientTile(String(localized: "Fiber"), value: meal.nutrients.fiber?.amount == nil ? String(localized: "—") : String(localized: "\(meal.fiber) g"),
                                 icon: "leaf.fill", color: MacroPalette.protein)
                    nutrientTile(String(localized: "Sodium"), value: meal.nutrients.sodium?.amount == nil ? String(localized: "—") : String(localized: "\(meal.sodium.formatted()) mg"),
                                 icon: "drop.triangle.fill", color: MacroPalette.fat)
                    nutrientTile(String(localized: "Serving size"), value: serving.isEmpty ? String(localized: "—") : serving,
                                 icon: "scalemass.fill", color: MacroPalette.carbs)
                }
            }

            if let goal = journal.goals?.calories, goal > 0 {
                let left = goal - baseCalories - meal.calories
                HStack {
                    Text(isPreview ? String(localized: "If added") : String(localized: "Daily goal")).foregroundStyle(MacroPalette.caption)
                    Spacer(minLength: 6)
                    Text(left < 0
                         ? String(localized: "\(abs(left).formatted()) calories over")
                         : String(localized: "\(left.formatted()) calories left"))
                        .monospacedDigit()
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 4)
            }
        }
    }

    private func nutrientTile(_ title: String, value: String, icon: String, color: Color) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 44, height: 44)
                .background(color.opacity(0.11), in: Circle())
            VStack(spacing: 2) {
                Text(value)
                    .roundedFont(17, weight: .bold)
                    .monospacedDigit().lineLimit(2).minimumScaleFactor(0.72)
                    .multilineTextAlignment(.center)
                Text(title).roundedFont(12, weight: .semibold).foregroundStyle(MacroPalette.caption)
            }
        }
        .accessibilityElement(children: .combine)
        .padding(.horizontal, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .macroCard(20)
    }

    private func macroPillCard(
        title: String,
        grams: Int,
        share: Double,
        goal: Int,
        icon: String,
        color: Color
    ) -> some View {
        let ratio = goal > 0 ? Double(grams) / Double(goal) : share
        let percent = Int((ratio * 100).rounded())

        return VStack(spacing: 8) {
            MacroRingView(progress: ratio, size: 44, lineWidth: 4.5, color: color) {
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
                    .foregroundStyle(MacroPalette.caption)
                Text(goal > 0 ? String(localized: "\(percent)% of goal") : String(localized: "\(percent)% of energy"))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                    .foregroundStyle(MacroPalette.caption)
            }
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 8)
        .macroCard(20)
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
                .foregroundStyle(MacroPalette.caption)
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
                        .foregroundStyle(MacroPalette.caption)
                    Text("No ingredients listed")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text("Try Accurate or Ultra Accurate mode for a fuller ingredient breakdown.")
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .padding(.horizontal, 20)
                .macroCard(20)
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
                                        .foregroundStyle(MacroPalette.caption)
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
                                .buttonStyle(ResponsivePress())
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)

                        if index < items.count - 1 {
                            Divider().padding(.leading, 36)
                        }
                    }
                }
                .macroCard(20)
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
                        .foregroundStyle(MacroPalette.caption)
                    Text(summary)
                        .font(.system(size: 15, weight: .regular, design: .rounded))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .macroCard(20)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.75)
                )
            }

            VStack(spacing: 0) {
                metricRow(
                    icon: meal.modeEnum.symbolName,
                    iconColor: .primary,
                    title: String(localized: "Scan Mode"),
                    value: meal.modeEnum.label
                )
                if meal.hadBarcode == true {
                    Divider().padding(.leading, 44)
                    metricRow(icon: "barcode", iconColor: .secondary, title: String(localized: "Source"), value: String(localized: "Barcode"))
                }
                if !serving.isEmpty {
                    Divider().padding(.leading, 44)
                    metricRow(icon: "scalemass.fill", iconColor: .secondary, title: String(localized: "Serving"), value: serving)
                }
                if !prepTime.isEmpty {
                    Divider().padding(.leading, 44)
                    metricRow(icon: "clock.fill", iconColor: MacroPalette.carbs, title: String(localized: "Prep Time"), value: prepTime)
                }
                if let elapsed = meal.scanMetadata?.processingTime, !elapsed.isEmpty {
                    Divider().padding(.leading, 44)
                    let duration = Double(elapsed)?.formatted(.number.precision(.fractionLength(1))) ?? elapsed
                    metricRow(icon: "timer", iconColor: .secondary, title: String(localized: "Analysis Time"), value: String(localized: "\(duration)s"))
                }
                if let category = meal.nutrients.type ?? meal.nutrients.foodClass, !category.isEmpty {
                    Divider().padding(.leading, 44)
                    metricRow(icon: "tag.fill", iconColor: MacroPalette.protein, title: String(localized: "Category"), value: category.localizedCapitalized)
                }
                if meal.hasDrawing == true {
                    Divider().padding(.leading, 44)
                    metricRow(icon: "lasso", iconColor: MacroPalette.fat, title: String(localized: "Selection"), value: String(localized: "Circle to Scan"))
                }
            }
            .macroCard(20)
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.05), lineWidth: 0.75)
            )

            if wikiURL != nil || !sources.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Sources & References")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 8)

                    if let wikiURL {
                        sourceRow(title: String(localized: "Wikipedia · \(meal.productName)"), subtitle: String(localized: "Encyclopedia reference"), url: wikiURL, icon: "book.closed.fill")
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
                .macroCard(20)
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
                        .foregroundStyle(MacroPalette.caption)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MacroPalette.caption)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress(scale: 0.985))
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
                        Text("Undo log")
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
                .buttonStyle(ResponsivePress())
            }

            if let onRepeat {
                Button {
                    onRepeat(meal)
                    dismiss()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                        Text(Calendar.current.isDateInToday(meal.parsedDate) ? String(localized: "Log again") : String(localized: "Add to Today"))
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .macroSurface(in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(MacroPalette.cardBorder(for: colorScheme), lineWidth: 0.75)
                    )
                }
                .buttonStyle(ResponsivePress())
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
                    Text("Not now")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 20)
                        .frame(height: AutoAddCountdownButton.height)
                        .macroSurface(in: Capsule(), fallback: Color(.tertiarySystemFill), tint: .white.opacity(0.12))
                }
                .buttonStyle(ResponsivePress())
                .accessibilityHint("Closes this estimate without adding it to your journal.")

                Button {
                    onConfirm?()
                    dismiss()
                } label: {
                    Text("Add to Today")
                        .roundedFont(16, weight: .bold)
                        .frame(maxWidth: .infinity, minHeight: AutoAddCountdownButton.height)
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .background(Color(uiColor: .label), in: Capsule())
                }
                .buttonStyle(ResponsivePress())
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 14)
        }
        .background { MacroSurface(shape: Rectangle()) { _ in Rectangle().fill(.ultraThinMaterial) } }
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
        f.setLocalizedDateFormatFromTemplate("MMMd")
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
