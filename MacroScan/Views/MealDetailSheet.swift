import SwiftUI
import UIKit

struct MealDetailSheet: View {
    let meal: MealEntry
    var previewJobId: String? = nil
    var isPreview: Bool = false
    var practiceGoals: DailyGoals?
    var autoLogged: Bool = false
    var onConfirm: (() -> Void)? = nil
    var onDiscard: (() -> Void)? = nil
    var onFix: ((MealEntry) -> Void)? = nil
    var onDelete: ((MealEntry) -> Void)? = nil
    var onRepeat: ((MealEntry) -> Void)? = nil

    @EnvironmentObject var journal: JournalStore
    @EnvironmentObject var subscription: SubscriptionManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var motion: AppMotion { AppMotion(reduceMotion) }
    @State private var nutrientPage = 0
    @State private var advancing = true
    @State private var selectedSection: DetailSection = .nutrition
    @State private var decodedHeroImage: UIImage?
    @State private var selectedArtwork: Bool?
    @State private var showDebugInspector = false

    @State private var isExportingDebugZip = false
    @State private var exportedDebugZipURL: URL? = nil
    @State private var exportDebugError: String? = nil

    private var debugRecord: ScanDebugRecord? {
        guard subscription.scanDebugEnabled else { return nil }
        return journal.debugRecord(for: previewJobId ?? meal.scanId)
    }

    private var rawCaptureManifest: DebugCaptureStore.StoredManifest? {
        guard subscription.scanDebugEnabled else { return nil }
        return DebugCaptureStore.shared.manifest(for: previewJobId ?? meal.scanId)
    }

    private var canExportDebugHistoryScan: Bool {
        subscription.scanDebugEnabled && practiceGoals == nil
    }
    private var displayedMeal: MealEntry {
        var copy = meal
        if let selectedArtwork { copy.artwork?.selected = selectedArtwork }
        return copy
    }

    init(
        meal: MealEntry,
        previewJobId: String? = nil,
        isPreview: Bool = false,
        practiceGoals: DailyGoals? = nil,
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
        self.practiceGoals = practiceGoals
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

    private var mergedSources: [MealSource] {
        var seen = Set<String>()
        var result: [MealSource] = []
        let combined = (meal.sources ?? []) + (meal.nutrients.details?.sources ?? [])
        for src in combined {
            guard let key = src.webURL?.absoluteString else { continue }
            if !key.isEmpty && !seen.contains(key) {
                seen.insert(key)
                result.append(src)
            }
        }
        return result
    }

    private var hasPhoto: Bool {
        practiceGoals != nil || (meal.nutrients.details?.isTextDescription != true && meal.imageUri?.isEmpty == false)
    }

    private var status: String {
        if isPreview { return String(localized: "Preview · Auto-add paused") }
        let date = isTodayMeal ? String(localized: "Today") : Self.shortDateLabel(meal.parsedDate)
        let time = Self.formatTime(meal.parsedDate)
        return autoLogged ? String(localized: "Auto-logged · \(date) · \(time)") : String(localized: "\(date) · \(time)")
    }

    var body: some View {
        VStack(spacing: 0) {
            if isPreview {
                // Keep scroll content out of the action row. Fade the last few
                // points of content without drawing a panel over the buttons.
                mealContent.mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 22)
                    }
                }
                stickyBottomDock
            } else {
                mealContent
            }
        }
        .background(MacroPalette.canvas(for: colorScheme).ignoresSafeArea())
        .task(id: displayedMeal.artwork?.selected) {
            if practiceGoals != nil { decodedHeroImage = UIImage(named: "PracticeBowl"); return }
            guard hasPhoto else { decodedHeroImage = nil; return }
            let entry = displayedMeal
            let image = await Task.detached(priority: .userInitiated) {
                entry.decodedImage()?.preparingForDisplay()
            }.value
            guard !Task.isCancelled else { return }
            withAnimation(motion.fade) { decodedHeroImage = image }
        }
        .sheet(isPresented: $showDebugInspector) {
            if let record = debugRecord {
                ScanDebugSheet(recordID: record.id)
                    .environmentObject(journal)
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(32)
            }
        }
        .sheet(isPresented: Binding(
            get: { exportedDebugZipURL != nil },
            set: { if !$0 { exportedDebugZipURL = nil } }
        )) {
            if let url = exportedDebugZipURL {
                DebugShareSheet(items: [url])
                    .ignoresSafeArea()
            }
        }
        .alert("Export Failed", isPresented: Binding(
            get: { exportDebugError != nil },
            set: { if !$0 { exportDebugError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: exportDebugError ?? "")
        }
    }

    private func exportHistoryDebugArchive() {
        guard !isExportingDebugZip else { return }
        isExportingDebugZip = true
        let scanId = previewJobId ?? meal.scanId
        let mealSnapshot = meal
        let recordSnapshot = debugRecord
        Task {
            let result: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try DebugScanExporter.buildExportZip(
                        scanId: scanId,
                        meal: mealSnapshot,
                        debugRecord: recordSnapshot
                    ))
                } catch {
                    return .failure(error)
                }
            }.value
            isExportingDebugZip = false
            switch result {
            case .success(let url):
                Haptics.success()
                exportedDebugZipURL = url
            case .failure(let err):
                exportDebugError = err.localizedDescription
            }
        }
    }

    // The rounded details panel covers the bottom of the image. Keep the
    // entire 44-point photo control above that shared overlap.
    private let photoOverlap: CGFloat = 28

    private var mealContent: some View {
        let impact = practiceGoals.map { MealImpact(goal: $0.calories, before: 0, meal: meal.calories, after: 0) }
            ?? journal.impact(of: meal, preview: isPreview)
        return ScrollView(.vertical, showsIndicators: false) {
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

                    energySummary(impact)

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
                    .accessibilityIdentifier("meal.sections")
                    .onChange(of: selectedSection) { _ in Haptics.tick() }

                    ZStack(alignment: .topLeading) {
                        Group {
                            switch selectedSection {
                            case .nutrition: nutritionSection(impact)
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
                .padding(.top, hasPhoto ? -photoOverlap : 0)
            }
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
                    .overlay(alignment: .bottomTrailing) {
                        if let art = displayedMeal.artwork {
                            let alternative = String(localized: "Menu photo")
                            Menu {
                                Picker("Photo", selection: Binding(
                                    get: { displayedMeal.artwork?.selected == true },
                                    set: { value in
                                        Haptics.selection()
                                        selectedArtwork = value
                                        journal.chooseArtwork(for: meal.scanId, selected: value)
                                    }
                                )) {
                                    Text("Original").tag(false)
                                    Text(verbatim: alternative).tag(true)
                                }
                                if let source = art.source, let url = MealSource(url: source).webURL {
                                    Link(destination: url) { Label("Source", systemImage: "arrow.up.right") }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "photo.on.rectangle")
                                    Text(verbatim: art.selected ? alternative : String(localized: "Original"))
                                    Image(systemName: "chevron.up.chevron.down").font(.caption2.bold())
                                }
                                .font(.system(.caption, design: .rounded, weight: .semibold))
                                .padding(.horizontal, 12).frame(minHeight: 36)
                                .background(.regularMaterial, in: Capsule())
                                .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("detail.photo")
                            .padding(.horizontal, 14)
                            .padding(.bottom, photoOverlap + 10)
                        }
                    }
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
                if debugRecord != nil {
                    Button {
                        Haptics.selection()
                        showDebugInspector = true
                    } label: {
                        Image(systemName: "cube.transparent")
                            .font(.headline)
                            .frame(width: 44, height: 44)
                            .background { MacroSurface(shape: Circle()) { _ in Circle().fill(.regularMaterial) } }
                    }
                    .accessibilityLabel("Scan Inspector")
                    .accessibilityIdentifier("detail.debug")
                }
                if canExportDebugHistoryScan {
                    Button {
                        Haptics.selection()
                        exportHistoryDebugArchive()
                    } label: {
                        Group {
                            if isExportingDebugZip {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.headline)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .background { MacroSurface(shape: Circle()) { _ in Circle().fill(.regularMaterial) } }
                    }
                    .disabled(isExportingDebugZip)
                    .accessibilityLabel("Export Raw Scan & LiDAR")
                    .accessibilityIdentifier("detail.debug.export")
                }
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

    private func energySummary(_ impact: MealImpact) -> some View {
        CalorieReadout(label: String(localized: "This meal"), amount: meal.calories, goal: impact.goal,
                       caption: String(localized: "calories"), progress: impact.total, impact: impact)
    }

    // MARK: - Nutrition Tab

    private func nutritionSection(_ impact: MealImpact) -> some View {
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
                        goal: (practiceGoals ?? journal.goals)?.proteins ?? 0,
                        icon: MacroPalette.proteinIcon,
                        color: MacroPalette.protein
                    )
                    macroPillCard(
                        title: String(localized: "Carbs"),
                        grams: meal.carbs,
                        share: carbShare,
                        goal: (practiceGoals ?? journal.goals)?.carbohydrates ?? 0,
                        icon: MacroPalette.carbsIcon,
                        color: MacroPalette.carbs
                    )
                    macroPillCard(
                        title: String(localized: "Fat"),
                        grams: meal.fat,
                        share: fatShare,
                        goal: (practiceGoals ?? journal.goals)?.fats ?? 0,
                        icon: MacroPalette.fatIcon,
                        color: MacroPalette.fat
                    )
                }
            } secondary: {
                HStack(spacing: 8) {
                    nutrientTile(String(localized: "Fiber"), value: meal.nutrients.fiber?.amount == nil ? String(localized: "–") : String(localized: "\(meal.fiber) g"),
                                 icon: "leaf.fill", color: MacroPalette.protein)
                    nutrientTile(String(localized: "Sodium"), value: meal.nutrients.sodium?.amount == nil ? String(localized: "–") : String(localized: "\(meal.sodium.formatted()) mg"),
                                 icon: "drop.triangle.fill", color: MacroPalette.fat)
                    nutrientTile(String(localized: "Serving size"), value: serving.isEmpty ? String(localized: "–") : serving,
                                 icon: "scalemass.fill", color: MacroPalette.carbs)
                }
            }

            if impact.goal > 0 {
                let left = impact.remaining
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

    @Environment(\.dynamicTypeSize) private var dynamicType

    private var ingredientsSection: some View {
        let items = (meal.nutrients.ingredients ?? []).map(\.presentation).filter { !$0.name.isEmpty }
        let serving = MealCopy.clean(meal.nutrients.details?.servingSize)
        return Group {
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(MacroPalette.caption)
                    Text("No ingredients listed")
                        .font(.headline)
                    if meal.modeEnum == .fast {
                        Text("Try Accurate or Ultra Accurate mode for a fuller ingredient breakdown.")
                            .font(.subheadline)
                            .foregroundStyle(MacroPalette.caption)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .padding(.horizontal, 20)
                .macroCard(20)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if !serving.isEmpty {
                        Text(serving)
                            .font(.system(.subheadline, design: .rounded, weight: .medium))
                            .foregroundStyle(MacroPalette.caption)
                            .padding(.top, 14)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(Text("Serving") + Text(verbatim: ", " + serving))
                    }
                    ForEach(items.indices, id: \.self) { index in
                        let item = items[index]
                        if index > 0 { Divider() }
                        let horizontal = AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
                        let vertical = AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                        let layout = dynamicType.isAccessibilitySize ? vertical : horizontal
                        layout {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name)
                                    .font(.system(.body, design: .rounded, weight: .semibold))
                                if !item.note.isEmpty {
                                    Text(item.note)
                                        .font(.system(.subheadline, design: .rounded))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if let grams = item.grams {
                                Text("\(grams.formatted(.number.precision(.fractionLength(0...3)))) g")
                                    .font(.system(.body, design: .rounded, weight: .medium))
                                    .monospacedDigit()
                                    .fixedSize()
                            }
                        }
                        .padding(.vertical, 14)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("ingredient.\(index)")
                    }
                }
                .padding(.horizontal, 17)
                .macroCard(20)
            }
        }
    }

    // MARK: - Details Tab

    private var detailsSection: some View {
        let summary = meal.nutrients.details?.bestSummary.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prepTime = meal.nutrients.details?.prepTime?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let serving = meal.nutrients.details?.servingSize?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sources = mergedSources

        return VStack(spacing: 12) {
            if let record = debugRecord {
                let nr = record.outcome.depthDebug?.neuralReconcile
                let np = record.neuralPrior
                let vlmK = nr?.vlmKcal
                let nnK = nr?.neuralKcal ?? np.map { Int($0.calories.rounded()) }
                let volCM3 = record.highResVolume?.volAbove10mmCM3
                let topoImg = record.realityOverlayImage ?? record.saliencyHeatmapImage

                Button {
                    Haptics.selection()
                    showDebugInspector = true
                } label: {
                    HStack(spacing: 13) {
                        ZStack {
                            if let base = record.photoImage ?? decodedHeroImage {
                                Image(uiImage: base)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Color.black.opacity(0.85)
                            }
                            if let topoImg {
                                Image(uiImage: topoImg)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.16, green: 0.78, blue: 0.96).opacity(0.28),
                                        Color(red: 0.98, green: 0.56, blue: 0.22).opacity(0.24)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            }
                            Image(systemName: "mountain.2.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.65), radius: 3)
                        }
                        .frame(width: 58, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(Color(red: 0.22, green: 0.85, blue: 0.96).opacity(0.45), lineWidth: 1)
                        )

                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(verbatim: "SPATIAL TELEMETRY")
                                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                                    .tracking(0.8)
                                    .foregroundStyle(Color(red: 0.22, green: 0.85, blue: 0.96))
                                if nr?.documentedChain == true {
                                    Text(verbatim: "Chain")
                                        .font(.system(size: 10, weight: .bold, design: .rounded))
                                        .foregroundStyle(Color(red: 0.22, green: 0.78, blue: 0.56))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Color(red: 0.22, green: 0.78, blue: 0.56).opacity(0.14), in: Capsule())
                                }
                            }
                            Text(verbatim: record.shortDepthBadge)
                                .roundedFont(14.5, weight: .bold)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                if let vlmK {
                                    Text(verbatim: "VLM \(vlmK)")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundStyle(Color(red: 0.42, green: 0.56, blue: 0.98))
                                }
                                if let nnK {
                                    Text(verbatim: "NN \(nnK)")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundStyle(Color(red: 0.98, green: 0.56, blue: 0.22))
                                }
                                if let volCM3 {
                                    Text(verbatim: "\(volCM3) cm³")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundStyle(Color(red: 0.22, green: 0.82, blue: 0.54))
                                }
                            }
                        }
                        Spacer(minLength: 6)
                        Image(systemName: "chevron.forward")
                            .font(.footnote.bold())
                            .foregroundStyle(.tertiary)
                    }
                    .padding(12)
                    .macroCard(20)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.22, green: 0.85, blue: 0.96).opacity(0.28),
                                        Color(red: 0.98, green: 0.56, blue: 0.22).opacity(0.20)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.9
                            )
                    )
                }
                .buttonStyle(ResponsivePress(scale: 0.985))
                .accessibilityIdentifier("detail.debug.card")
            }

            if canExportDebugHistoryScan {
                let manifest = rawCaptureManifest
                let hasRawLiDAR = manifest?.hasFullLiDAR == true
                let subtitle: String = {
                    if let m = manifest {
                        if let w = m.rawDepthWidth, let h = m.rawDepthHeight, m.hasFullLiDAR {
                            return "Original \(m.originalFileName.split(separator: ".").last?.uppercased() ?? "photo") + full LiDAR \(w)×\(h) & calibration (.zip)"
                        }
                        return "Original \(m.originalFileName.split(separator: ".").last?.uppercased() ?? "photo") + EXIF metadata (.zip)"
                    }
                    return "Stored meal photo & JSON metadata (.zip)"
                }()

                Button {
                    Haptics.selection()
                    exportHistoryDebugArchive()
                } label: {
                    HStack(spacing: 12) {
                        Group {
                            if isExportingDebugZip {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(hasRawLiDAR ? MacroPalette.carbs : .primary)
                            }
                        }
                        .frame(width: 34, height: 34)
                        .background((hasRawLiDAR ? MacroPalette.carbs : Color.primary).opacity(0.12), in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: isExportingDebugZip ? "Preparing Export Archive…" : "Export Raw Capture & LiDAR")
                                .roundedFont(15, weight: .bold)
                                .foregroundStyle(.primary)
                            Text(verbatim: subtitle)
                                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                .foregroundStyle(MacroPalette.caption)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward")
                            .font(.footnote.bold())
                            .foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .macroCard(20)
                }
                .disabled(isExportingDebugZip)
                .buttonStyle(ResponsivePress(scale: 0.985))
                .accessibilityIdentifier("detail.debug.export.card")
            }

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
                if let category = [meal.nutrients.type, meal.nutrients.foodClass].map(MealCopy.clean).first(where: { !$0.isEmpty }) {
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

            if !sources.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Sources & References")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(MacroPalette.caption)
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 8)

                    ForEach(Array(sources.enumerated()), id: \.offset) { index, src in
                        if let url = src.webURL {
                            sourceRow(title: src.displayTitle, subtitle: url.host ?? "", url: url, icon: "link")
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
                    onRepeat(displayedMeal)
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
            .accessibilityIdentifier("detail.discard")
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
            .accessibilityIdentifier("detail.confirm")
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 14)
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

// MARK: - Meal corrections

private struct PortionGlyph: Shape {
    let fraction: Double

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        var sector = Path()
        sector.move(to: center)
        sector.addArc(center: center, radius: radius, startAngle: .degrees(-90),
                      endAngle: .degrees(360 * fraction - 90), clockwise: false)
        sector.closeSubpath()
        return sector
    }
}

/// Always offer three changes relative to this estimate. Only show counts for
/// recognizable individual items, never package rates or guessed weights.
struct ServingChoice: Equatable {
    let label: String
    let scale: Double
    var isCount = false

    private static let pieces: Set<String> = [
        "sandwich", "apple", "banana", "taco", "slice", "piece", "nugget", "wing",
        "egg", "cookie", "dumpling", "pancake", "roll", "burger", "wrap", "muffin",
        "bagel", "donut", "waffle", "bottle", "can", "croissant", "hotdog", "burrito",
        "meatball", "strawberry", "grape", "rib", "bar", "cracker", "drumstick"
    ]
    private static let containers: Set<String> = ["bowl", "plate", "drink", "cup", "serving"]
    private static let partialNouns: [String] = [
        "bowl", "plate", "sandwich", "burger", "burrito", "wrap", "pizza", "sub",
        "drink", "smoothie", "shake", "latte", "coffee", "cup", "glass", "bottle", "can",
        "bagel", "muffin", "donut", "croissant", "waffle", "cookie", "bar", "slice",
        "taco", "salad", "dish", "box", "container", "serving"
    ]

    private static func plural(_ noun: String) -> String {
        switch noun {
        case "sandwich": "sandwiches"
        case "strawberry": "strawberries"
        default: noun + "s"
        }
    }

    private static func portion(for meal: MealEntry) -> (count: Int, noun: String, name: String)? {
        let serving = MealCopy.clean(meal.nutrients.details?.servingSize)
        guard let match = serving.wholeMatch(of: #/([0-9]{1,3}) ((?:[\p{L}-]+ ){0,2}[\p{L}-]+)(?: \([^()]+\))?/#),
              let count = Int(match.1), count > 0,
              let unit = match.2.split(separator: " ").last?.lowercased(),
              let noun = pieces.union(containers).first(where: { count == 1 ? $0 == unit : plural($0) == unit })
        else { return nil }
        return (count, noun, "\(count.formatted()) \(match.2)")
    }

    static func servingName(for meal: MealEntry) -> String? { portion(for: meal)?.name }

    /// Detects when the photographed/logged meal is already partially eaten (e.g., half a bowl left),
    /// returning the estimated fraction of the original full serving that is pictured (`0.25`, `0.5`, or `0.75`).
    static func remainingFraction(for meal: MealEntry) -> Double? {
        if meal.nutrients.details?.batch != nil { return nil }
        if let raw = meal.nutrients.details?.remainingFraction, (0.18...0.85).contains(raw) {
            return raw
        }
        let serving = MealCopy.clean(meal.nutrients.details?.servingSize).lowercased()
        let summary = meal.nutrients.details?.bestSummary.lowercased() ?? ""
        let title = meal.displayTitle.lowercased()
        let nounPattern = "(?:" + (partialNouns + ["meal", "portion", "order", "eaten", "left", "remaining"]).joined(separator: "|") + ")"

        func matchFraction(in text: String) -> Double? {
            guard !text.isEmpty else { return nil }
            if text.range(of: #"(?:^|\b)(?:½|1/2|0\.5|half(?:[- ](?:a|an|of a|of the|the))?)\s+(?:[\p{L}-]+\s+){0,2}"# + nounPattern + #"\b"#, options: .regularExpression) != nil ||
               text.range(of: #"\bhalf[- ]eaten\b"#, options: .regularExpression) != nil {
                return 0.5
            }
            if text.range(of: #"(?:^|\b)(?:¾|3/4|0\.75|three[- ]quarters?(?: of(?: a| the)?)?)\s+(?:[\p{L}-]+\s+){0,2}"# + nounPattern + #"\b"#, options: .regularExpression) != nil {
                return 0.75
            }
            if text.range(of: #"(?:^|\b)(?:¼|1/4|0\.25|(?:one|a)[- ]quarter(?: of(?: a| the)?)?)\s+(?:[\p{L}-]+\s+){0,2}"# + nounPattern + #"\b"#, options: .regularExpression) != nil {
                return 0.25
            }
            return nil
        }

        if let f = matchFraction(in: serving) { return f }
        if let f = matchFraction(in: title) { return f }
        // In free-text summary, only trigger on explicit consumption phrases ("half eaten", "half left", "half remaining")
        if summary.range(of: #"\b(?:half[- ]eaten|half\s+(?:left|remaining|finished|gone)|partially[- ]eaten)\b"#, options: .regularExpression) != nil {
            return 0.5
        }
        if summary.range(of: #"\b(?:three[- ]quarters?\s+(?:eaten|finished|gone)|(?:one|a)\s+quarter\s+(?:left|remaining))\b"#, options: .regularExpression) != nil {
            return 0.25
        }
        if summary.range(of: #"\b(?:(?:one|a)\s+quarter\s+(?:eaten|finished|gone)|three[- ]quarters?\s+(?:left|remaining))\b"#, options: .regularExpression) != nil {
            return 0.75
        }
        return nil
    }

    static func fullUnitNoun(for meal: MealEntry) -> String {
        let candidates = [
            MealCopy.clean(meal.nutrients.details?.servingSize).lowercased(),
            meal.displayTitle.lowercased()
        ]
        for text in candidates {
            for noun in partialNouns {
                if text.range(of: #"\b"# + noun + #"\b"#, options: .regularExpression) != nil {
                    return noun
                }
            }
        }
        return "meal"
    }

    static func suggestions(for meal: MealEntry) -> [Self] {
        if let batch = meal.nutrients.details?.batch, (2...40).contains(batch.count),
           batch.labels.count == 3, Set(batch.labels).count == 3,
           batch.labels.allSatisfy({ !$0.isEmpty && $0.count <= 30 }) {
            let sizes: [Double] = batch.count == 2 ? [0.5, 1, 1.5] : batch.count == 3 ? [1, 1.5, 2] : [1, 2, 3]
            return zip(batch.labels, sizes).map {
                Self(label: $0, scale: $1 / Double(batch.count), isCount: true)
            }
        }
        // When part of the meal is already eaten before scanning, adapt quick portion chips
        // so the user can jump straight to the full bowl / plate / sandwich (or a partial total).
        if let rem = remainingFraction(for: meal) {
            let noun = fullUnitNoun(for: meal)
            if rem <= 0.39 {
                // ~¼ of the meal is left pictured -> offer Half, ¾, and Full (2×, 3×, 4× pictured)
                return [
                    Self(label: "½ \(noun)", scale: 0.5 / rem, isCount: true),
                    Self(label: "¾ \(noun)", scale: 0.75 / rem, isCount: true),
                    Self(label: "Full \(noun)", scale: 1.0 / rem, isCount: true),
                ]
            } else if rem <= 0.62 {
                // ~½ of the meal is already eaten -> offer Half left (0.5×), ¾ bowl (1.5×), Full bowl (2×)
                return [
                    Self(label: String(localized: "Half left"), scale: 0.5),
                    Self(label: "¾ \(noun)", scale: 0.75 / rem, isCount: true),
                    Self(label: "Full \(noun)", scale: 1.0 / rem, isCount: true),
                ]
            } else {
                // ~¼ already eaten (¾ left pictured) -> offer Half left (0.5×), ¾ left (0.75×), Full bowl (~1.33×)
                return [
                    Self(label: String(localized: "Half left"), scale: 0.5),
                    Self(label: String(localized: "¾ left"), scale: 0.75),
                    Self(label: "Full \(noun)", scale: 1.0 / rem, isCount: true),
                ]
            }
        }
        // The full estimate is already selected. Larger servings require a written edit.
        if let (count, singular, _) = portion(for: meal), (pieces.contains(singular) || singular == "bowl" || singular == "plate"), count >= 2 {
            let plural = Self.plural(singular)
            // Use half items only when there aren't three smaller whole counts.
            if count <= 3 {
                return (count == 2 ? [1, 2, 3] : [2, 3, 4]).map { halves in
                    let whole = halves / 2
                    let number = (whole == 0 ? "" : whole.formatted()) + (halves.isMultiple(of: 2) ? "" : "½")
                    return Self(label: "\(number) \(halves <= 2 ? singular : plural)",
                                scale: Double(halves) / Double(2 * count), isCount: true)
                }
            }
            let counts = containers.contains(singular) ? [1, 2, 3] : [count / 4, count / 2, count - 1]
            return counts.map { n in
                Self(label: "\(n.formatted()) \(n == 1 ? singular : plural)", scale: Double(n) / Double(count), isCount: true)
            }
        }
        return [Self(label: String(localized: "One quarter"), scale: 0.25),
                Self(label: String(localized: "Half"), scale: 0.5),
                Self(label: String(localized: "Three quarters"), scale: 0.75)]
    }
}

struct MealCorrection: Identifiable {
    let meal: MealEntry
    var previewID: String? = nil
    var id: String { previewID ?? meal.scanId }

    func hint(note: String, choice: ServingChoice?) -> String {
        let cleaned = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let choice else { return cleaned }
        let factor = choice.scale.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(0...6)))
        let target = choice.isCount ? " to \(choice.label)" : ""
        let portion = "Change the prior serving (\(meal.fullServing.calories) kcal)\(target). Scale to \(factor)x the prior total once, then apply any ingredient changes."
        return cleaned.isEmpty ? portion : portion + " " + cleaned
    }
}

extension View {
    func mealCorrectionSheet(_ target: Binding<MealCorrection?>) -> some View {
        modifier(CorrectionPresenter(target: target))
    }
}

private struct CorrectionPresenter: ViewModifier {
    @EnvironmentObject private var journal: JournalStore
    @EnvironmentObject private var subscription: SubscriptionManager
    @Binding var target: MealCorrection?
    @State private var blocked: (MealCorrection, ScanInput)?

    func body(content: Content) -> some View {
        content.sheet(item: $target, onDismiss: {
            guard let (request, input) = blocked else { return }
            blocked = nil
            journal.enqueueMeal(input, subscription: subscription,
                                replacesId: request.previewID == nil ? request.meal.scanId : nil,
                                correctingPreviewID: request.previewID)
        }) { request in
            CorrectionEditor(request: request, rescan: { mode in
                start(request.meal.rescanInput(mode: mode, preview: request.previewID != nil), for: request)
            }) { hint, scale, measurement, reference in
                let preview = request.previewID != nil
                var input = reference == nil ? request.meal.fullServing.correctionInput(hint: hint, preview: preview)
                    : ScanInput(hint: hint, mode: .fast, preview: preview, reference: reference)
                input.editMeasurement = measurement
                input.editScale = scale
                input.ignoreHistory = true
                return start(input, for: request)
            }
        }
    }

    private func start(_ input: ScanInput, for request: MealCorrection) -> String? {
        let id = UUID().uuidString
        journal.enqueueMeal(input, subscription: subscription,
                            replacesId: request.previewID == nil ? request.meal.scanId : nil,
                            correctingPreviewID: request.previewID, inlineEditID: id)
        guard journal.jobs.contains(where: { $0.id == id }) else {
            LocalMetrics.record(.editBlocked)
            blocked = (request, input)
            target = nil
            return nil
        }
        return id
    }
}

struct CorrectionEditor: View {
    let request: MealCorrection
    var rescan: ((ScanMode) -> String?)? = nil
    @EnvironmentObject private var subscription: SubscriptionManager
    var practicePortion: Double? = nil
    let submit: (String, Double, EditMeasurement?, MealReference?) -> String?
    @State private var intent: MealIntent = .estimate

    // The start of “one more serving of rice” can match the whole meal.
    // Wait for a pause before displaying a match, never before submission.
    @State private var stableIntent: MealIntent = .estimate

    private var shownIntent: MealIntent {
        (intent == stableIntent || updating != nil) ? intent : .estimate
    }

    @State private var clarification: String?
    @State private var retryMessage: String?

    private func interpret() {
        clarification = nil
        retryMessage = nil
        guard practicePortion == nil, selectedChanges.isEmpty, !note.isEmpty else {
            intent = .estimate
            return
        }
        intent = MealIntent.resolve(note, entries: [], editing: meal.portioned(scale: scale, label: ""))
    }

    @ViewBuilder private var matchedServing: some View {
        if let retryMessage {
            Text(verbatim: retryMessage)
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("correction.retryMessage")
        } else if let item = shownIntent.match, clarification == nil {
            ServingMatchRow(options: [item], selected: item) { _ in
                intent = .estimate
                noteFocused = true
            }
        } else if case let .clarify(options) = shownIntent, !options.isEmpty, clarification == nil {
            ServingMatchRow(options: options, selected: nil, showQuestion: true) { item in
                if let item { intent = .reuse(item) }
            }
        } else {
            Text(verbatim: clarification ?? String(localized: "What was different?"))
                .font(.headline)
                .foregroundStyle(shownIntent.needsAnswer || clarification != nil ? Color.accentColor : .primary)
                .accessibilityAddTraits(.isHeader)
        }
    }
    @State private var opened = false
    @State private var seen: Set<Int> = []
    @State private var updating: String?
    @State private var editError: String?
    @State private var selectedChanges: Set<String> = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var noteFocused: Bool
    @State private var keepNoteLayout = false
    @State private var dockingHeight: CGFloat?
    private var editing: Bool { noteFocused || keepNoteLayout }

    // Lock only the submitted text. Taking focus away from the field while
    // waiting for an answer would tear the keyboard down and then rebuild it.
    private var draftText: Binding<String> {
        Binding(get: { note }, set: { if updating == nil { note = $0 } })
    }

    @State private var note = ""
    @EnvironmentObject private var journal: JournalStore
    @State private var choice: ServingChoice?
    @State private var suggestions: [MealEditSuggestion] = []
    private var questions: [String] { suggestions.map(\.text) }
    @State private var photo: UIImage?
    private var meal: MealEntry { request.meal.fullServing }
    private var changes: String {
        let text = questions.filter { selectedChanges.contains($0) } + [additionalDetails]
        return text.filter { !$0.isEmpty }.joined(separator: ". ")
    }
    private var hint: String {
        request.hint(note: changes, choice: choice)
    }
    private var scale: Double { choice?.scale ?? 1 }
    private var canSubmit: Bool {
        if let practicePortion { return abs(scale - practicePortion) > 1e-6 }
        if changes.isEmpty { return abs(scale - (request.meal.portion?.scale ?? 1)) > 1e-6 }
        return !intent.needsAnswer && clarification == nil && hint.utf16.count <= 400
    }
    private var originalScale: Double { practicePortion ?? request.meal.portion?.scale ?? 1 }
    private var originalCalories: Int {
        Int(((meal.nutrients.calories?.amount ?? 0) * originalScale).rounded())
    }
    @Environment(\.scenePhase) private var phase
    @State private var previewImage: String?
    @State private var preparedImage = false
    @State private var liveEstimate: (draft: CalorieDraft, calories: Int)?

    @State private var estimating: CalorieDraft?

    // Preparation details have no known delta. Preview them alongside the typed note
    // without overwriting it or counting a model suggestion twice.
    private var additionalDetails: String {
        let details = preparationChoices.filter { selectedChanges.contains($0) }
        return (details + [note.trimmingCharacters(in: .whitespacesAndNewlines)])
            .filter { !$0.isEmpty }.joined(separator: ". ")
    }

    private var draft: CalorieDraft? {
        let text = additionalDetails
        guard practicePortion == nil, journal.analysisEnabled, canSubmit, text.utf16.count >= 2 else { return nil }
        guard intent.match?.known == nil else { return nil }
        return CalorieDraft(note: text, scale: scale, selected: selectedChanges, suggestions: suggestions,
                            component: CalorieDraft.Component(intent.match))
    }

    private var lookup: CalorieDraft? {
        guard phase == .active, updating == nil, retryMessage == nil, editError == nil else { return nil }
        return draft
    }

    private var previewBase: Double? {
        guard let amount = meal.nutrients.calories?.amount else { return nil }
        let adjusted = suggestions.reduce(amount) { total, suggestion in
            selectedChanges.contains(suggestion.text) ? total + Double(suggestion.calorieDelta) : total
        }
        return adjusted > 0 ? adjusted : nil
    }
    private var calories: Int {
        if let liveEstimate, liveEstimate.draft == draft { return liveEstimate.calories }
        guard let previewBase else { return originalCalories }
        let amount = shownIntent.match?.known?.calories?.amount ?? 0
        return Int((previewBase * scale + (intent.match?.removing == true ? -amount : amount)).rounded())
    }

    private var preparationChoices: [String] {
        guard practicePortion == nil, journal.analysisEnabled, let check = meal.confidenceCheck else { return [] }
        return check.quickEdits.filter { option in
            !questions.contains { $0.localizedCaseInsensitiveCompare(option) == .orderedSame }
        }
    }

    @State private var summaryHeight: CGFloat = 60
    @State private var formHeight: CGFloat = 0
    private var panelHeight: CGFloat {
        if practicePortion != nil && formHeight == 0 { return 322 }
        // Measure the actual rows. Long portions, translations and late suggestions can wrap.
        let initialHeight: CGFloat = preparationChoices.isEmpty ? 424 : 478
        guard formHeight > 0 else { return initialHeight }
        return ceil(summaryHeight + formHeight + 22 + 14 + 2 * 14 + 54 + 4)
    }

    private func editor(height: CGFloat) -> some View {
        // Keep the whole suggestions list below the note or put it away.
        // A partially visible choice above Apply can look like a stray mark.
        let showsSuggestions = !editing || (typeSize <= .large && height >= panelHeight + 32)
        return VStack(spacing: editing ? 6 : 14) {
            HStack(alignment: .top, spacing: 6) {
                mealSummary.frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    keepNoteLayout = editing
                    if let updating, journal.pendingJobs.contains(where: { $0.id == updating }) { journal.cancelJob(id: updating) }
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.bold())
                        .frame(width: 34, height: 34)
                        .background(.primary.opacity(0.07), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(ResponsivePress())
                .accessibilityLabel("Cancel")
                .padding(.top, -6)
                .padding(.trailing, -5)
            }
            .background {
                GeometryReader { proxy in
                    Color.clear.onAppear { summaryHeight = proxy.size.height }
                        .onChange(of: proxy.size.height) { height in
                            if !editing { summaryHeight = height }
                        }
                }
            }
            // Keep the same field mounted across focus changes so the caret and
            // composing text survive. Nothing in the sheet needs to scroll to type.
            ScrollView {
                VStack(alignment: .leading, spacing: editing ? 10 : 14) {
                    if !editing || (typeSize < .xxLarge && height >= 456) { serving.disabled(updating != nil) }
                    if practicePortion == nil {
                        VStack(alignment: .leading, spacing: editing ? 4 : 10) {
                            if editing || intent != .estimate || clarification != nil || retryMessage != nil {
                                HStack {
                                    matchedServing.disabled(updating != nil)
                                    if editing {
                                        Spacer(minLength: 0)
                                        Button { noteFocused = false } label: {
                                            Image(systemName: "keyboard.chevron.compact.down")
                                                .font(.headline)
                                                .frame(width: 44, height: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(ResponsivePress())
                                        .accessibilityLabel("Back")
                                        .accessibilityIdentifier("correction.keyboard")
                                    }
                                }
                            }
                            noteField
                            if showsSuggestions && !corrections.isEmpty && shownIntent == .estimate && clarification == nil {
                                followUps.disabled(updating != nil)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
                .background {
                    GeometryReader { proxy in
                        Color.clear.onAppear { formHeight = proxy.size.height }
                            .onChange(of: proxy.size.height) { height in
                                if !editing { formHeight = height }
                            }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .allowsHitTesting(updating == nil)
            HStack(spacing: 10) {
                if let rescan, !editing, updating == nil, changes.isEmpty, scale == originalScale, journal.analysisEnabled {
                    Menu {
                        ForEach(ScanMode.allCases) { mode in
                            Button {
                                guard updating == nil else { return }
                                Haptics.selection()
                                updating = rescan(mode)
                            } label: {
                                Label(mode.label, systemImage: subscription.menuSymbol(for: mode))
                            }
                            .accessibilityIdentifier("correction.rescan." + mode.rawValue)
                        }
                    } label: {
                        Label("Rescan", systemImage: "arrow.triangle.2.circlepath")
                            .font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .foregroundStyle(Color.primary)
                            .background(.primary.opacity(0.08), in: Capsule())
                    }
                    .accessibilityIdentifier("correction.rescan")
                }
                Button {
                    guard canSubmit, updating == nil else { return }
                    keepNoteLayout = editing
                    Haptics.play(.unfold)
                    let measurement = practicePortion == nil ? EditMeasurement(
                        questions: questions, selected: selectedChanges, note: note,
                        adjustedPortion: scale != (request.meal.portion?.scale ?? 1)
                    ) : nil
                    if let measurement, changes.isEmpty {
                        LocalMetrics.edit(measurement, applied: false)
                        if journal.changePortion(of: request.meal, previewID: request.previewID,
                                                 scale: scale, label: choice?.label ?? "") {
                            LocalMetrics.edit(measurement, applied: true)
                            LocalMetrics.portion(scale: scale, countBased: choice?.isCount == true)
                        }
                        dismiss()
                    } else {
                        updating = submit(hint, scale, measurement, intent.match)
                    }
                } label: {
                    HStack(spacing: 8) {
                        if updating != nil {
                            ProgressView().tint(MacroPalette.actionInk)
                            Text("Updating…")
                        } else if retryMessage != nil {
                            Label("Try again", systemImage: "arrow.clockwise")
                        } else {
                            Label("Apply", systemImage: "checkmark")
                        }
                    }
                    .font(.headline.bold())
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(canSubmit || updating != nil ? MacroPalette.actionInk : MacroPalette.caption)
                    .background(canSubmit || updating != nil ? MacroPalette.actionFill : Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(ResponsivePress())
                .disabled(!canSubmit || updating != nil)
            }
        }
        .fontDesign(.rounded)
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, editing ? 8 : 14)
    }

    var body: some View {
        // Keep the sheet anchored to the grabber while UIKit animates its
        // bounds and keyboard insets independently on the first keystroke.
        GeometryReader { area in
            let height = max(area.size.height, dockingHeight ?? 0)
            editor(height: height).frame(width: area.size.width, height: height)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { event in
            guard noteFocused,
                  let end = event.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            // Leave room above the sheet for the status bar and grabber.
            dockingHeight = min(panelHeight, max(0, end.minY - 96))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            withAnimation(AppMotion(reduceMotion).control) { dockingHeight = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            dockingHeight = nil
        }
        .macroPanel(typeSize >= .xxLarge ? [.large] : [.height(panelHeight), .large])
        .interactiveDismissDisabled(updating != nil)
        .task(id: intent) {
            guard intent != .estimate else {
                stableIntent = .estimate
                return
            }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            if !Task.isCancelled { stableIntent = intent }
        }
        .onChange(of: note) { _ in interpret() }
        .onChange(of: scale) { _ in interpret() }
        .onChange(of: selectedChanges) { _ in interpret() }
        .task(id: lookup) {
            guard let key = lookup, liveEstimate?.draft != key else { return }
            do { try await Task.sleep(for: .milliseconds(275)) } catch { return }
            guard !Task.isCancelled, lookup == key else { return }
            estimating = key
            defer { if estimating == key { estimating = nil } }
            let entry = meal
            if key.component == nil && !preparedImage {
                let image = await Task.detached(priority: .userInitiated) {
                    entry.decodedImage(original: true).flatMap {
                        MacroScanAPI.prepareJPEG(from: $0, maxSide: 512, maxBase64Bytes: 240_000)
                    }
                }.value
                guard !Task.isCancelled, lookup == key else { return }
                previewImage = image
                preparedImage = true
            }
            guard let total = await MacroScanAPI.shared.editPreview(
                meal: entry, draft: key, image: previewImage, requiresApple: journal.profile?.appleLinked == true,
                homeDefaults: journal.homeDefaults
            ), !Task.isCancelled, key == lookup else { return }
            liveEstimate = (key, total)
        }
        .task(id: updating) {
            guard let id = updating else { return }
            var question: String?
            let error = await journal.finishInlineEdit(id) { question = $0 }
            guard !Task.isCancelled, updating == id else { return }
            if let error {
                updating = nil
                if let question {
                    retryMessage = nil
                    clarification = question
                    keepNoteLayout = false
                    noteFocused = true
                    UIAccessibility.post(notification: .announcement, argument: question)
                } else if keepNoteLayout || retryMessage != nil {
                    // A system alert tears down the keyboard and moves the
                    // sheet twice. Keep the draft and the retry in place.
                    retryMessage = error
                    keepNoteLayout = false
                    UIAccessibility.post(notification: .announcement, argument: error)
                } else {
                    editError = error
                }
            } else {
                dismiss()
            }
        }
        .alert("Edit meal", isPresented: Binding(
            get: { editError != nil }, set: { if !$0 { editError = nil } }
        )) {
            Button("OK", role: .cancel) {
                if keepNoteLayout {
                    keepNoteLayout = false
                    noteFocused = true
                }
            }
        } message: { Text(editError ?? "") }
        .task(id: journal.analysisEnabled) {
            selectedChanges.removeAll()
            suggestions = []
            liveEstimate = nil
            previewImage = nil
            preparedImage = false
            guard practicePortion == nil, journal.analysisEnabled else { return }
            if !opened {
                opened = true
                LocalMetrics.record(.editorOpened)
                LocalMetrics.record(request.previewID == nil ? .editorSaved : .editorPreview)
            }
            let start = ContinuousClock.now
            let suggestions = await journal.questions(for: meal)
            guard !Task.isCancelled, journal.analysisEnabled else { return }
            let delay = start.duration(to: .now)
            if suggestions.isEmpty { LocalMetrics.record(.editorEmpty) }
            else { LocalMetrics.record(delay < .milliseconds(100) ? .suggestionsReady :
                                        delay < .seconds(1) ? .suggestionsWait : .suggestionsSlow) }
            self.suggestions = suggestions
        }
        .task {
            if let practicePortion {
                choice = ServingChoice.suggestions(for: meal).first { $0.scale == practicePortion }
                photo = UIImage(named: "PracticeBowl")
                return
            }
            if let prior = request.meal.portion {
                choice = ServingChoice.suggestions(for: meal).first { abs($0.scale - prior.scale) < 0.005 }
                    ?? ServingChoice(label: request.meal.nutrients.details?.servingSize ?? "", scale: prior.scale, isCount: true)
            }
            let entry = meal
            let image = await Task.detached(priority: .userInitiated) {
                entry.decodedImage()?.preparingThumbnail(of: CGSize(width: 300, height: 300))
            }.value
            guard !Task.isCancelled else { return }
            photo = image
        }
    }

    private var servingDescription: String? {
        let serving = ServingChoice.servingName(for: meal)
        guard let choice else { return serving }
        if !choice.isCount, let serving, serving.hasPrefix(1.formatted() + " "),
           let fraction = [0.25: "¼", 0.5: "½", 0.75: "¾"][choice.scale],
           let unit = serving.split(separator: " ", maxSplits: 1).last {
            return "\(fraction) \(unit)"
        }
        return choice.label
    }

    private var mealSummary: some View {
        let large = typeSize.isAccessibilitySize
        let diameter: CGFloat = large ? 52 : 60
        let approximate = !selectedChanges.isDisjoint(with: questions) || (draft != nil && liveEstimate?.draft == draft)
        let reading = String(localized: "\(calories) calories")
        return HStack(spacing: 16) {
            ZStack {
                if let photo {
                    Image(uiImage: photo).resizable().scaledToFill()
                } else {
                    Image(systemName: "fork.knife").font(.title2)
                }
            }
            .frame(width: diameter - 14, height: diameter - 14)
            .background(.primary.opacity(0.06))
            .clipShape(Circle())
            .padding(7)
            .overlay {
                let ringFill: Double = {
                    if let rem = ServingChoice.remainingFraction(for: meal) {
                        return min(1.0, max(0.04, rem * scale))
                    }
                    return min(1.0, max(0.0, scale))
                }()
                Circle().strokeBorder(.primary.opacity(0.10), lineWidth: 4)
                Circle().trim(from: 0, to: ringFill)
                    .stroke(style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .padding(2).rotationEffect(.degrees(-90))
            }
            .accessibilityHidden(true)
            // Keep the same rows while UIKit moves the sheet with the keyboard.
            // A separate approximation sign can move a frame ahead of the number.
            VStack(alignment: .leading, spacing: 4) {
                Text(meal.displayTitle).font(.title3.bold()).lineLimit(large ? 3 : 2)
                    .accessibilityAddTraits(.isHeader)
                if choice != nil, let serving = servingDescription {
                    Text(verbatim: serving).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        .lineLimit(large ? 2 : 1).minimumScaleFactor(0.8)
                        .accessibilityIdentifier("correction.portion")
                }
                Text(verbatim: approximate ? "≈\(reading)" : reading)
                    .font(.headline).foregroundStyle(.secondary)
                    .lineLimit(large ? nil : 1).minimumScaleFactor(0.7)
                    .monospacedDigit()
                    .accessibilityLabel(Text(verbatim: reading))
                    .accessibilityIdentifier("correction.calories")
                    .contentTransition(reduceMotion ? .opacity : .numericText())
                    .overlay(alignment: .trailing) {
                        if estimating != nil && estimating == draft {
                            ProgressView().controlSize(.mini).offset(x: 20)
                        }
                    }
                    .animation(AppMotion(reduceMotion).control, value: calories)
            }
        }
    }

    private var serving: some View {
        let options = ServingChoice.suggestions(for: meal)
        let isPartiallyEaten = ServingChoice.remainingFraction(for: meal) != nil
        let stacked = typeSize >= .xxLarge || options.contains { $0.label.count > 14 }
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(isPartiallyEaten ? "Total eaten" : "I only ate").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if choice != nil {
                    Button {
                        Haptics.selection()
                        choice = nil
                    } label: {
                        Text("Reset")
                            .font(.subheadline.weight(.medium))
                            .padding(.vertical, 10).contentShape(Rectangle()).padding(.vertical, -10)
                    }
                    .buttonStyle(ResponsivePress())
                }
            }
            .frame(minHeight: 22)
            layout {
                ForEach(options, id: \.label) { option in
                    servingButton(option, stacked: stacked, showsFraction: options.allSatisfy { !$0.isCount })
                }
            }
            .padding(4)
            .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 19))
        }
    }

    private func servingButton(_ option: ServingChoice, stacked: Bool, showsFraction: Bool) -> some View {
        let selected = choice.map { $0.label == option.label && abs($0.scale - option.scale) < 0.005 } ?? false
        let amount = previewBase.map { Int(($0 * option.scale).rounded()).formatted() }
        let subtitle = amount.map { String(localized: "\($0) cal") }
        return Button {
            Haptics.selection()
            choice = selected ? nil : option
        } label: {
            let layout = stacked ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 5))
            layout {
                if showsFraction {
                    let ink = selected ? MacroPalette.actionInk : Color.primary.opacity(0.8)
                    PortionGlyph(fraction: option.scale)
                        .fill(ink)
                        .overlay { Circle().strokeBorder(ink, lineWidth: 1.5) }
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                }
                Text(verbatim: option.label)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(stacked ? nil : 1).minimumScaleFactor(0.78)
                    .multilineTextAlignment(.center)
            }
                .padding(.horizontal, 3).padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 46)
                .foregroundStyle(selected ? MacroPalette.actionInk : Color.primary)
                .background(selected ? MacroPalette.actionFill : Color.clear,
                            in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress())
        .accessibilityLabel(Text(verbatim: option.label))
        .accessibilityValue(Text(verbatim: subtitle ?? ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var corrections: [String] { questions + preparationChoices }

    @State private var showingAllCorrections = false

    private var followUps: some View {
        // Lead with the first two ranked suggestions. Preparation details
        // stay available without asking diners to audit the kitchen.
        let visible = showingAllCorrections ? corrections : Array(questions.prefix(2))

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(visible.enumerated()), id: \.element) { index, change in
                if index > 0 { Divider().padding(.leading, 38) }
                let suggested = suggestions.indices.contains(index)
                let impact = suggested ? suggestions[index].calorieLabel(scale: scale) : nil
                let selected = selectedChanges.contains(change)
                Button {
                    Haptics.selection()
                    if suggested {
                        LocalMetrics.suggestion(selected ? .removed : .selected, rank: index + 1, intent: .classify(change))
                    }
                    if selected {
                        selectedChanges.remove(change)
                    } else {
                        if let check = meal.confidenceCheck {
                            let incompatible = check.conflicts(with: change)
                            selectedChanges = selectedChanges.filter { current in
                                !incompatible.contains { $0.localizedCaseInsensitiveCompare(current) == .orderedSame }
                            }
                        }
                        selectedChanges.insert(change)
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "plus")
                            .font(selected ? .title3 : .subheadline.weight(.semibold))
                            .frame(width: 26, height: 26)
                            .foregroundStyle(selected ? Color.primary : .secondary)
                            .accessibilityHidden(true)
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                            : AnyLayout(HStackLayout(spacing: 8))
                        layout {
                            Text(verbatim: change).font(.body.weight(.medium))
                                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let impact {
                                Text(verbatim: impact)
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(selected ? Color.primary : .secondary)
                                    .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                            }
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 2)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ResponsivePress())
                .accessibilityLabel(Text(verbatim: change))
                .accessibilityValue(Text(verbatim: impact ?? ""))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .onAppear {
                    if suggested && seen.insert(index).inserted {
                        LocalMetrics.suggestion(.shown, rank: index + 1, intent: .classify(change))
                    }
                }
            }
            if visible.count < corrections.count {
                Button {
                    Haptics.selection()
                    showingAllCorrections = true
                } label: {
                    HStack(spacing: 6) {
                        Text("More options")
                        Image(systemName: "chevron.down").font(.caption.bold())
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ResponsivePress())
            }
        }
    }

    private var notePrompt: LocalizedStringKey {
        editing ? "e.g., half portion, no dressing" : "What was different?"
    }

    private var noteField: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(alignment: editing ? .top : .center, spacing: 10) {
                Image(systemName: "square.and.pencil")
                    .frame(width: 22).foregroundStyle(.secondary).accessibilityHidden(true)
                    .padding(.top, editing ? 2 : 0)
                TextField("", text: draftText, prompt: Text(notePrompt).foregroundColor(.secondary), axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(editing ? 3 : 4)
                    .focused($noteFocused)
                    .accessibilityIdentifier("correction.note")
                    .accessibilityLabel("What was different?")
                    .accessibilityHint("Tell MacroScan what to adjust in this estimate.")
                if !note.isEmpty {
                    Button {
                        Haptics.tick()
                        note = ""
                        noteFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ResponsivePress())
                    .accessibilityLabel("Clear description")
                    .disabled(updating != nil)
                    .accessibilityIdentifier("correction.clear")
                    .padding(.vertical, editing ? -10 : -7)
                    .padding(.trailing, -8)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: editing ? 86 : 52, alignment: editing ? .top : .center)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(.primary.opacity(editing ? 0.55 : 0.07), lineWidth: editing ? 1.5 : 1)
            }
            .contentShape(Rectangle())
            .onTapGesture { noteFocused = true }
            if hint.utf16.count > 340 {
                Text(verbatim: "\(hint.utf16.count.formatted()) / \(400.formatted())")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(canSubmit ? Color.secondary : .red)
            }
        }
    }
}
