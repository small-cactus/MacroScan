import Foundation
import UIKit

enum ScanMode: String, CaseIterable, Codable, Identifiable {
    case fast
    case accurate
    case ultraAccurate = "search" // Keep stored entries and quota counters compatible.

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fast: return String(localized: "Fast")
        case .accurate: return String(localized: "Accurate")
        case .ultraAccurate: return String(localized: "Ultra Accurate")
        }
    }

    var shortLabel: String {
        switch self {
        case .fast: return String(localized: "Fast")
        case .accurate: return String(localized: "Accurate")
        case .ultraAccurate: return String(localized: "Ultra")
        }
    }

    var requestTimeout: TimeInterval {
        switch self {
        case .fast: return 60
        case .accurate: return 120
        case .ultraAccurate: return 235
        }
    }

    var symbolName: String {
        switch self {
        case .fast: return "bolt.fill"
        case .accurate: return "checkmark.shield.fill"
        case .ultraAccurate: return "magnifyingglass"
        }
    }
}

struct NutrientAmount: Codable, Equatable {
    var amount: Double
    var marginOfErrorPercent: Double?

    init(amount: Double = 0, marginOfErrorPercent: Double? = nil) {
        self.amount = amount
        self.marginOfErrorPercent = marginOfErrorPercent
    }
}

/// A display-only estimate. Applying the edit still recalculates the meal.
struct MealEditSuggestion: Decodable, Equatable, Sendable {
    let text: String
    let calorieDelta: Int

    func calorieLabel(scale: Double) -> String {
        let scaled = Double(calorieDelta) * scale
        let amount = abs(scaled) < 0.5
            ? scaled.formatted(.number.precision(.fractionLength(0...2)).sign(strategy: .always()))
            : scaled.rounded().formatted(.number.sign(strategy: .always()))
        return String(localized: "\(amount) cal")
    }
}

// Ephemeral lookup key only. Draft text never belongs to the saved entry or metrics.
struct CalorieDraft: Equatable, Sendable {
    let note: String
    let scale: Double
    let selected: Set<String>
    let suggestions: [MealEditSuggestion]
    // Only the component and direction belong to a lookup. The saved entry,
    // its local ID and all other ingredients stay out of the preview key.
    struct Component: Equatable, Sendable {
        let name: String
        let grams: Double
        let removing: Bool

        init?(_ match: MealReference?) {
            guard let match, match.known == nil, let grams = match.grams else { return nil }
            name = match.name
            self.grams = grams
            removing = match.removing
        }
    }
    var component: Component?
}

struct MealIngredient: Codable, Equatable, Identifiable {
    var id: String { "\(name)-\(description ?? "")-\(grams ?? 0)" }
    var name: String
    var description: String?
    var wikipediaLink: String?
    var grams: Double?
    // The unit before seconds were added. These never contain an image or note
    // from the editor. They stop a second “one more” from doubling the addition.
    var unitGrams: Double?
    var unitPieces: Int?
    var unitNutrition: FoodNutrients?

    // Older journals put the amount in free text. Only lift a standalone weight
    // or a comma-delimited one. Never turn "per 100 g" or "2 × 50 g" into a portion.
    var presentation: (name: String, note: String, grams: Double?) {
        let raw = MealCopy.clean(name)
        var weight = grams.flatMap { $0.isFinite && $0 > 0 && $0 <= 10_000 ? $0 : nil }
        var notes: [String] = []
        let parts = MealCopy.clean(description).components(separatedBy: ", ")
        for part in parts where !part.isEmpty {
            let item = part.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            if item.caseInsensitiveCompare(raw) == .orderedSame { continue }
            if let match = item.wholeMatch(of: #/(?i)([0-9]+(?:\.[0-9]+)?)\s*(?:g|grams?)/#),
               let number = Double(match.1), (0.001...10_000).contains(number),
               weight == nil || weight == number {
                weight = number
                continue
            }
            if let weight, item.wholeMatch(of: #/[~≈]\s*([0-9]+(?:\.[0-9]+)?)\s*g/#).map({ Double($0.1) == weight }) == true {
                continue
            }
            if item.lowercased() == "cooked", raw.range(of: #"(?i)\b(grilled|roasted|baked|fried|boiled|steamed)\b"#, options: .regularExpression) != nil { continue }
            if !item.isEmpty { notes.append(item) }
        }
        return (MealCopy.sentenceCase(raw), MealCopy.sentenceCase(notes.joined(separator: ", ")), weight)
    }
}

enum MealCopy {
    static func clean(_ value: String?) -> String {
        let text = (value ?? "").replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return ["n/a", "null", "undefined", "unknown", "none", "-"].contains(text.lowercased()) ? "" : text
    }

    static func sentenceCase(_ value: String) -> String {
        String(value.prefix(1)).uppercased() + value.dropFirst()
    }
}

struct MealSource: Codable, Equatable, Identifiable {
    var id: String { url ?? displayTitle }
    var title: String?
    var name: String?
    var url: String?

    var displayTitle: String {
        for value in [title, name, webURL?.host] {
            let label = MealCopy.clean(value)
            if !label.isEmpty { return label }
        }
        return String(localized: "Source")
    }

    var webURL: URL? {
        guard let url, let value = URL(string: url), value.scheme?.lowercased() == "https",
              value.host != nil, value.user == nil, value.password == nil else { return nil }
        return value
    }
}

struct MealDetails: Codable, Equatable {
    var summary: String?
    var summaryText: String?
    struct Batch: Codable, Equatable {
        let count: Int
        let labels: [String]
    }
    var batch: Batch?
    var remainingFraction: Double? = nil
    var editClues: [String]?
    var servingSize: String?
    var prepTime: String?
    var wikipediaLink: String?
    var sources: [MealSource]?
    var isTextDescription: Bool?

    enum CodingKeys: String, CodingKey {
        case summary, summaryText, batch, remainingFraction, editClues, servingSize, prepTime, wikipediaLink, sources
        case isTextDescription = "_isTextDescription"
    }

    var bestSummary: String {
        let first = MealCopy.clean(summaryText)
        let text = first.isEmpty ? MealCopy.clean(summary) : first
        let trimmed = text.replacingOccurrences(of: #"(?i)^estimated based on (the |your )?(provided )?(photo|image|description)\.\s*"#, with: "", options: .regularExpression)
        return MealCopy.sentenceCase(trimmed)
    }
}

struct FoodNutrients: Codable, Equatable {
    var name: String?
    var foodClass: String?
    var type: String?
    var looksEaten: Bool?
    var calories: NutrientAmount?
    var proteins: NutrientAmount?
    var carbohydrates: NutrientAmount?
    var fats: NutrientAmount?
    var fiber: NutrientAmount?
    var sodium: NutrientAmount?
    var ingredients: [MealIngredient]?
    var details: MealDetails?

    // Fail a corrupt response before any preview, total or numeric conversion.
    var isUsableEstimate: Bool {
        guard !MealCopy.clean(name ?? "").isEmpty else { return false }
        let required = [calories, proteins, carbohydrates, fats]
        func valid(_ value: NutrientAmount, limit: Double = 30_000) -> Bool {
            (0...limit).contains(value.amount) && (0...100).contains(value.marginOfErrorPercent ?? 0)
        }
        return required.allSatisfy { $0.map { valid($0) } ?? false }
            && (fiber.map { valid($0) } ?? true)
            && (sodium.map { valid($0, limit: 100_000) } ?? true)
    }

    /// Applies a deterministic, uncertainty-aware goal calibration to estimated photo meals:
    /// stays glued near truth (±2%) when on-device MacroNet and the VLM closely agree, and leans
    /// smoothly toward the user's goal (up to ±5.5%) only when independent signals disagree.
    /// Preserves exact 4-4-9 macro proportionality, ingredient weights, and copy.
    /// Never applied to verified barcodes, printed nutrition labels, text meals, or user edits.
    func calibrated(for direction: GoalDirection, neuralCalories: Double? = nil) -> FoodNutrients {
        let factor = direction.calorieCalibrationFactor(
            estimatedCalories: calories?.amount,
            neuralCalories: neuralCalories
        )
        guard factor != 1 else { return self }
        var copy = self
        for path in [\FoodNutrients.calories, \.proteins, \.carbohydrates, \.fats, \.fiber, \.sodium] {
            if let existing = copy[keyPath: path]?.amount, existing.isFinite, existing > 0 {
                copy[keyPath: path]?.amount = existing * factor
            }
        }
        copy.ingredients = ingredients?.map { row in
            var scaled = row
            let item = row.presentation
            if let g = item.grams {
                scaled.grams = g * factor
            }
            if let desc = row.description, desc.contains(where: { $0.isNumber }) {
                scaled.description = item.note.contains(where: { $0.isNumber }) ? nil : item.note
            }
            return scaled
        }
        return copy
    }

    enum CodingKeys: String, CodingKey {
        case name, type, looksEaten, calories, proteins, carbohydrates, fats, fiber, sodium, ingredients, details
        case foodClass = "class"
    }
}

struct ScanMetadata: Codable, Equatable {
    var scanMode: String?
    var profile: String?
    var tools: [String]?
    var usedBarcode: Bool?
    var processingTime: String?
    var modelUsed: String?
    var usedCircleScan: Bool?
    var selection: String?
    var looksEaten: Bool?
    var basis: String?
}

struct MealConfidenceCheck: Codable, Equatable {
    enum Status: String, Codable, Equatable {
        case pending
        case answered
        case dismissed
    }

    var riskScore: Double
    var headline: String
    var disclaimer: String
    var question: String
    var ingredient: String
    var unit: String
    var quickAmounts: [String]
    var noHint: String
    var yesHintTemplate: String
    var isLikelyRestaurant: Bool
    var status: Status = .pending

    enum CodingKeys: String, CodingKey {
        case riskScore, headline, disclaimer, question, ingredient, unit, quickAmounts, noHint, yesHintTemplate, isLikelyRestaurant, status
    }

    init(
        riskScore: Double,
        headline: String,
        disclaimer: String,
        question: String,
        ingredient: String,
        unit: String,
        quickAmounts: [String],
        noHint: String,
        yesHintTemplate: String,
        isLikelyRestaurant: Bool,
        status: Status = .pending
    ) {
        self.riskScore = riskScore
        self.headline = headline
        self.disclaimer = disclaimer
        self.question = question
        self.ingredient = ingredient
        self.unit = unit
        self.quickAmounts = quickAmounts
        self.noHint = noHint
        self.yesHintTemplate = yesHintTemplate
        self.isLikelyRestaurant = isLikelyRestaurant
        self.status = status
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        riskScore = try c.decodeIfPresent(Double.self, forKey: .riskScore) ?? 0.3
        headline = try c.decodeIfPresent(String.self, forKey: .headline) ?? "Hidden ingredients could shift this total"
        disclaimer = try c.decodeIfPresent(String.self, forKey: .disclaimer) ?? ""
        question = try c.decodeIfPresent(String.self, forKey: .question) ?? ""
        ingredient = try c.decodeIfPresent(String.self, forKey: .ingredient) ?? "hidden oil or sauce"
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? "tbsp"
        quickAmounts = try c.decodeIfPresent([String].self, forKey: .quickAmounts) ?? ["1 tsp", "1 tbsp", "2 tbsp"]
        noHint = try c.decodeIfPresent(String.self, forKey: .noHint) ?? "No added oil or sauce"
        yesHintTemplate = try c.decodeIfPresent(String.self, forKey: .yesHintTemplate) ?? "Includes {amount} of added oil or sauce"
        isLikelyRestaurant = try c.decodeIfPresent(Bool.self, forKey: .isLikelyRestaurant) ?? false
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .pending
    }
}

struct MealEntry: Codable, Identifiable, Equatable {
    var scanId: String
    var date: String
    var productName: String
    var imageUri: String?
    var artwork: MealArtwork?
    var looksEaten: Bool?
    var nutrients: FoodNutrients
    var hadBarcode: Bool?
    var hasDrawing: Bool?
    var modelUsed: String?
    var sources: [MealSource]?
    var isWebSearch: Bool?
    var scanMetadata: ScanMetadata?
    var confidenceCheck: MealConfidenceCheck?

    // Keep the unrounded scan for reversible portion edits, even after relaunch.
    // Never duplicate the image or chain fractions of a previously scaled meal.
    struct Portion: Codable, Equatable {
        let original: FoodNutrients
        let scale: Double
    }
    var portion: Portion?
    var repeatUnit: FoodNutrients?
    var preparation: [CookingHabit.Evidence]?

    var fullServing: MealEntry {
        guard let portion else { return self }
        var meal = self
        meal.nutrients = portion.original
        meal.portion = nil
        return meal
    }

    func portioned(scale: Double, label: String) -> MealEntry {
        var meal = fullServing
        guard scale > 0, scale <= 6, abs(scale - 1) > 1e-6 else { return meal }
        meal.repeatUnit = nil
        meal.portion = Portion(original: meal.nutrients, scale: scale)
        for path in [\FoodNutrients.calories, \.proteins, \.carbohydrates, \.fats, \.fiber, \.sodium] {
            meal.nutrients[keyPath: path]?.amount *= scale
        }
        meal.nutrients.ingredients = meal.nutrients.ingredients?.map { ingredient in
            var scaled = ingredient
            let item = ingredient.presentation
            scaled.grams = item.grams.map { $0 * scale }
            scaled.unitGrams = nil
            scaled.unitPieces = nil
            scaled.unitNutrition = nil
            // Free text can contain obsolete counts, weights or measures.
            scaled.description = item.note.contains(where: { $0.isNumber }) ? nil : item.note
            return scaled
        }
        var details = meal.nutrients.details ?? MealDetails()
        details.servingSize = label
        details.summary = nil
        details.summaryText = nil
        meal.nutrients.details = details
        return meal
    }

    var id: String { scanId }
    var typedEntry: Bool?
    var isTyped: Bool {
        typedEntry ?? (nutrients.details?.isTextDescription == true || (imageUri == nil && hadBarcode != true))
    }

    /// Clean, human-friendly meal title stripping raw database qualifiers like "(raw)".
    var displayTitle: String {
        var cleaned = MealCopy.clean(productName)
        let suffixes = [" (raw)", ", raw", " (cooked)", ", cooked"]
        for suffix in suffixes {
            if cleaned.lowercased().hasSuffix(suffix) {
                cleaned = String(cleaned.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return cleaned.isEmpty ? String(localized: "Meal") : MealCopy.sentenceCase(cleaned)
    }

    var parsedDate: Date {
        Self.parseISO(date) ?? Date()
    }

    private func displayAmount(_ value: Double?) -> Int {
        guard let value, (0...100_000).contains(value) else { return 0 }
        return Int(value.rounded())
    }

    var calories: Int { displayAmount(nutrients.calories?.amount) }
    var protein: Int { displayAmount(nutrients.proteins?.amount) }
    var carbs: Int { displayAmount(nutrients.carbohydrates?.amount) }
    var fat: Int { displayAmount(nutrients.fats?.amount) }
    var fiber: Int { displayAmount(nutrients.fiber?.amount) }
    var sodium: Int { displayAmount(nutrients.sodium?.amount) }
    var uncertainty: Int { displayAmount(nutrients.calories?.marginOfErrorPercent) }

    var modeEnum: ScanMode {
        ScanMode(rawValue: scanMetadata?.scanMode ?? "") ?? (isWebSearch == true ? .ultraAccurate : .fast)
    }

    var usedUSDA: Bool {
        let citations = (sources ?? []) + (nutrients.details?.sources ?? [])
        return citations.contains { source in
            source.url.flatMap { URL(string: $0)?.host?.lowercased() } == "fdc.nal.usda.gov"
        }
    }

    // Include the actual prior portion so "half that" has a referent even on a typed meal.
    var correctionContext: String {
        let components = (nutrients.ingredients ?? []).prefix(12).map {
            let item = $0.presentation
            let amount = item.grams.map { String($0) + " g" }
            return [item.name, amount, item.note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        // A typed portion edit must scale the same estimate, including cooking
        // assumptions not captured by the ingredient names alone.
        let totals = nutrients.calories == nil ? nil : "Prior total \(calories) kcal"
        let macros = nutrients.isUsableEstimate
            ? "Protein \(protein) g, carbs \(carbs) g, fat \(fat) g" : nil
        let yield = nutrients.details?.batch.map { "Batch yield: \($0.count)" }
        let parts: [String?] = [productName, nutrients.details?.servingSize, yield, totals, macros,
                                components.joined(separator: ", "), nutrients.details?.bestSummary]
        let previous = parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return String(decoding: ("Prior estimate for this same meal: " + previous).utf16.prefix(798), as: UTF16.self)
    }

    func correctionInput(hint: String, preview: Bool) -> ScanInput {
        let image = decodedImage(original: true)
        return ScanInput(image: image, description: correctionContext, hint: hint,
                         selection: image == nil ? "all" : scanMetadata?.selection ?? "all",
                         mode: .fast, preview: preview)
    }

    func rescanInput(mode: ScanMode, preview: Bool) -> ScanInput {
        // Use the source photo (including any original mask), never display
        // artwork or the old calorie estimate. Text-only entries retain the
        // food identity, serving and ingredients available in the journal.
        let original = fullServing
        let image = original.decodedImage(original: true)
        let foods = (original.nutrients.ingredients ?? []).prefix(12).map { ingredient in
            let item = ingredient.presentation
            return item.name + (item.grams.map { " \($0) g" } ?? "")
        }
        let text = [original.productName, original.nutrients.details?.servingSize ?? "", foods.joined(separator: ", ")]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        var input = ScanInput(image: image,
                              description: image == nil ? String(decoding: text.utf16.prefix(798), as: UTF16.self) : nil,
                              selection: image == nil ? "all" : scanMetadata?.selection ?? "all",
                              mode: mode, preview: preview)
        if let portion {
            input.rescanPortion = (portion.scale, nutrients.details?.servingSize ?? "")
        }
        return input
    }

    func decodedImage(original: Bool = false) -> UIImage? {
        if !original, let artwork, artwork.selected, let photo = UIImage(data: artwork.jpeg) {
            return photo
        }
        guard nutrients.details?.isTextDescription != true,
              let raw = imageUri, !raw.isEmpty else { return nil }
        if raw.hasPrefix("file://"), let url = URL(string: raw),
           let data = try? Data(contentsOf: url) {
            return UIImage(data: data)
        }
        let cleaned: String
        if let range = raw.range(of: "base64,") {
            cleaned = String(raw[range.upperBound...])
        } else {
            cleaned = raw
        }
        guard let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) else {
            return nil
        }
        return UIImage(data: data)
    }

    static func parseISO(_ value: String) -> Date? {
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: value) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: value)
    }

    static func isoString(from date: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }
}

enum GoalDirection: String, Codable, Equatable, CaseIterable {
    case lose
    case maintain
    case gain

    /// Base fallback factor when neural prior disagreement is unavailable.
    var calorieCalibrationFactor: Double {
        switch self {
        case .lose: return 1.03
        case .maintain: return 1.0
        case .gain: return 0.97
        }
    }

    /// Uncertainty-scaled protective factor applied locally on top of the server's zero-mean
    /// unbiased estimate: stays tight (±2.0%) when MacroNet and the VLM agree on truth, and
    /// widens smoothly up to ±5.5% in the goal-favorable direction only when they disagree.
    func calorieCalibrationFactor(estimatedCalories: Double?, neuralCalories: Double?) -> Double {
        let sign: Double = switch self {
        case .lose: 1.0
        case .maintain: 0.0
        case .gain: -1.0
        }
        guard sign != 0 else { return 1.0 }
        guard let est = estimatedCalories, est.isFinite, est > 1,
              let nn = neuralCalories, nn.isFinite, nn > 1 else {
            return calorieCalibrationFactor
        }
        let disagreement = abs(nn - est) / max(est, 50.0)
        let sway = min(0.055, max(0.02, 0.02 + 0.14 * disagreement))
        return 1.0 + sign * sway
    }
}

struct DailyGoals: Codable, Equatable {
    var calories: Int
    var proteins: Int
    var carbohydrates: Int
    var fats: Int
    var direction: GoalDirection?

    init(calories: Int, proteins: Int, carbohydrates: Int, fats: Int, direction: GoalDirection? = nil) {
        self.calories = calories
        self.proteins = proteins
        self.carbohydrates = carbohydrates
        self.fats = fats
        self.direction = direction
    }

    static let `default` = DailyGoals(calories: 2000, proteins: 150, carbohydrates: 220, fats: 65, direction: .maintain)

    var hasCalorieGoal: Bool { calories > 0 }
    var resolvedDirection: GoalDirection { direction ?? .maintain }
}

/// The highlighted slice uses the daily goal as its denominator, even over goal.
/// Later meals affect the balance without moving an earlier meal around the dial.
struct MealImpact: Equatable {
    let goal: Int
    let before: Int
    let meal: Int
    let after: Int

    var share: Double { goal > 0 ? Double(meal) / Double(goal) : 0 }
    var start: Double { goal > 0 ? Double(before) / Double(goal) : 0 }
    var total: Double { goal > 0 ? Double(before + meal + after) / Double(goal) : 0 }
    var remaining: Int { goal - before - meal - after }

    var percentage: String {
        if share > 0 && share < 0.01 { return "<" + 0.01.formatted(.percent.precision(.fractionLength(0))) }
        return share.formatted(.percent.precision(.fractionLength(0)))
    }
}

struct MacroTotals: Equatable {
    var calories: Double = 0
    var proteins: Double = 0
    var carbohydrates: Double = 0
    var fats: Double = 0
    var fiber: Double = 0
    var sodium: Double = 0
}

enum WeightUnit: String, CaseIterable {
    case lb, kg

    static func preferred(in locale: Locale = .current) -> Self {
        locale.measurementSystem == .metric ? .kg : .lb
    }

    func kilograms(_ value: Double) -> Double {
        self == .lb ? value * 0.45359237 : value
    }

    func display(_ kilograms: Double) -> Double {
        self == .lb ? kilograms / 0.45359237 : kilograms
    }

    func parse(_ text: String) -> Double? {
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines).map { character -> Character in
            if character == "," || character == "٫" { return "." }
            guard character.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains),
                  let digit = character.wholeNumberValue else { return character }
            return Character(String(digit))
        }
        let value = String(digits)
        guard value.range(of: #"^[0-9]{1,4}(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil,
              let amount = Double(value), (0.1...1000).contains(kilograms(amount)) else { return nil }
        return amount
    }
}

struct UserProfile: Codable, Equatable {
    var name: String
    var appleLinked: Bool
}

struct UsageCounts: Codable, Equatable {
    var day: String?
    var scans: Int?
    var accurate: Int?
    var search: Int?
}

// Keep the measurement attached to its own pixels during picker and sheet handoffs.
struct MealPhoto: Sendable {
    let image: UIImage
    var measurement: CameraSample?
    var parallaxImage: UIImage?
    var fromGallery = false

    func input(mode: ScanMode, preview: Bool, barcode: String? = nil,
               selection: String = "all", flattened: String? = nil) -> ScanInput {
        let whole = selection == "all"
        return ScanInput(image: image, base64JPEG: whole ? nil : flattened, barcode: barcode,
                         selection: selection, mode: mode, preview: preview,
                         measurement: whole && barcode == nil ? measurement : nil,
                         parallaxImage: whole && barcode == nil ? parallaxImage : nil,
                         fromGallery: fromGallery,
                         archiveOnly: !whole || barcode != nil ? measurement : nil)
    }
}

// The crash-recovery writer and network task share a single JPEG encode.
final class PendingPhoto: @unchecked Sendable {
    private let photo: UIImage
    private let maxSide: CGFloat
    private let quality: CGFloat
    private let lock = NSLock()
    private var encoded: String?

    init(photo: UIImage, detailed: Bool) {
        self.photo = photo
        let constrained = ScanNetworkMonitor.shared.isConstrainedOrCellular
        maxSide = constrained ? 896 : (detailed ? 1024 : 896)
        quality = constrained ? 0.64 : 0.72
    }

    func jpeg() -> String? {
        lock.withLock {
            if let encoded { return encoded }
            encoded = MacroScanAPI.prepareJPEG(from: photo, maxSide: maxSide, preferredQuality: quality)
            return encoded
        }
    }
}

struct ScanInput {
    var image: UIImage?
    var base64JPEG: String?
    var description: String?
    var hint: String?
    var barcode: String?
    var selection: String = "all"
    var mode: ScanMode = .fast
    var preview: Bool = true
    var measurement: CameraSample?
    var parallaxImage: UIImage?
    var fromGallery = false
    var editMeasurement: EditMeasurement?
    var rescanPortion: (scale: Double, label: String)?
    var reference: MealReference?
    var editScale: Double = 1
    var answeredQuestion = false
    var ignoreHistory = false
    var upload: PendingPhoto?
    var prepared = false
    var preparedEvidence: CameraSample.Evidence?
    var preparedContext: RecentScanContext?
    // Never send whole-frame measurements as evidence for a mask or barcode.
    var archiveOnly: CameraSample?

    var source: ScanSource {
        if hint != nil { return .edit }
        if barcode != nil { return .barcode }
        if selection != "all" { return .circle }
        if fromGallery { return .gallery }
        if image != nil || base64JPEG != nil { return .camera }
        return .typed
    }
}

enum ScanStage: String, Equatable, Sendable {
    case photo, text, analyze, barcode, inspect, usda, web, compare, portions

    var title: String {
        switch self {
        case .photo: return String(localized: "Opening photo…")
        case .text: return String(localized: "Typed")
        case .analyze: return String(localized: "Analyzing meal")
        case .barcode: return String(localized: "Barcode")
        case .inspect: return String(localized: "Inspecting photo")
        case .usda: return String(localized: "Checking USDA")
        case .web: return String(localized: "Searching the web")
        case .compare: return String(localized: "Comparing sources")
        case .portions: return String(localized: "Calculating macros")
        }
    }

    var symbol: String {
        switch self {
        case .photo: return "photo"
        case .text: return "text.alignleft"
        case .analyze: return "fork.knife"
        case .barcode: return "barcode.viewfinder"
        case .inspect: return "viewfinder"
        case .usda: return "books.vertical.fill"
        case .web: return "globe"
        case .compare: return "rectangle.on.rectangle"
        case .portions: return "sum"
        }
    }
}

enum ScanJobStatus: Equatable {
    case queued
    case scanning
    case preview(MealEntry)
    case done(MealEntry, autoLogged: Bool)
    case failed(message: String, code: String?)
}

struct ScanIntroduction: Equatable {
    let typed: Bool
    let gifted: Bool

    init?(_ job: ScanJob) {
        guard job.guided else { return nil }
        typed = job.source == .typed
        gifted = job.gifted
    }

    var explanation: String {
        typed ? String(localized: "You get 3 free checks a day, by photo or text.")
              : String(localized: "You get 3 free scans a day, by photo or text.")
    }
}

struct ScanJob: Identifiable, Equatable {
    let id: String
    var label: String
    var thumbnail: UIImage?
    var status: ScanJobStatus
    var replacesId: String?
    var mode: ScanMode
    var originalDescription: String?
    var originalImageBase64: String?
    var correctingPreviewID: String?
    var followUp: ScanInput?
    var referenceSource: String?
    var inlineEdit = false
    var source: ScanSource = .photo
    var requestID = UUID()
    var recoveryInput: ScanInput?
    var guided = false
    var gifted = false
    var edited = false
    var holdForReview = false

    private(set) var provisionalTitle: String?
    private(set) var trail: [ScanStage] = []
    var currentStage: ScanStage { trail.last ?? .analyze }

    mutating func receive(_ update: ScanUpdate) {
        guard status == .scanning else { return }
        switch update {
        case .stage(let stage):
            record(stage)
        case .title(let raw):
            guard provisionalTitle == nil, raw.utf16.count <= 200 else { return }
            let title = MealCopy.clean(raw)
            guard !title.isEmpty, title.count <= 80 else { return }
            provisionalTitle = title
        }
    }

    mutating func record(_ stage: ScanStage) {
        guard status == .scanning, trail.last != stage else { return }
        if mode == .fast && ![.photo, .text, .analyze, .barcode, .inspect].contains(stage) { return }
        trail.append(stage)
        if trail.count > 40 { trail.removeFirst() }
    }

    static func == (lhs: ScanJob, rhs: ScanJob) -> Bool {
        lhs.id == rhs.id && lhs.label == rhs.label && lhs.status == rhs.status && lhs.trail == rhs.trail
            && lhs.provisionalTitle == rhs.provisionalTitle
            && lhs.thumbnail === rhs.thumbnail
    }
}

enum AppDateKey {
    static func indexInWeek(_ date: Date, calendar: Calendar = .current) -> Int {
        (calendar.component(.weekday, from: date) - calendar.firstWeekday + 7) % 7
    }

    static func key(for date: Date) -> String {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    static func utcDayString(for date: Date = Date()) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }
}
