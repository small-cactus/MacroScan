import Foundation

// The device region chooses the example. Language only chooses how to explain it.
// See ReleaseChecks/NutritionSources.md for the scope of each illustration.
struct NutritionExample {
    enum Rule {
        case us, energyBand, carbs, proteinFloor, energyCeiling, energyBelow, kilojoules
        case rounding, protein80, fatFree, drink, smallEnergy, sodiumStudy, canada
    }

    let region: String
    let rule: Rule
    let reference: String
    let language: String

    init(region: String?, language: String) {
        self.region = region ?? ""
        self.language = language
        (rule, reference) = Self.rules[region ?? ""] ?? (.us, "US · FDA")
    }

    private static let rules: [String: (Rule, String)] = {
        var rules: [String: (Rule, String)] = [
            "US": (.us, "FDA"), "JP": (.energyBand, "消費者庁"),
            "IN": (.proteinFloor, "FSSAI"), "CA": (.canada, "CFIA / ACIA"),
            "CN": (.kilojoules, "GB 28050"), "TW": (.energyCeiling, "TFDA"),
            "KR": (.energyBelow, "MFDS"), "BR": (.energyCeiling, "ANVISA"),
            "ID": (.energyCeiling, "BPOM"), "HK": (.energyCeiling, "CFS"),
            "SG": (.energyCeiling, "HPB"), "IL": (.energyBand, "תקנה 13"),
            "MY": (.protein80, "KKM · 18B"), "TR": (.carbs, "TGK"),
            "CH": (.carbs, "BLV / OSAV"), "GB": (.carbs, "UK · DHSC"), "NO": (.carbs, "Mattilsynet"),
            "PK": (.carbs, "PS 5385"), "SA": (.carbs, "SFDA"),
            "RU": (.rounding, "ТР ТС 022/2011"), "MX": (.rounding, "NOM-051"),
            "TH": (.rounding, "อย. · 445"), "UA": (.fatFree, "МОЗ № 1145"),
            "VN": (.drink, "30/2026/TT-BYT"), "BD": (.sodiumStudy, "Foods · 2025"),
            "AU": (.smallEnergy, "FSANZ"), "NZ": (.smallEnergy, "FSANZ")
        ]
        for country in ["AT","BE","BG","HR","CY","CZ","DK","EE","FI","FR","DE","GR","HU","IE",
                        "IT","LV","LT","LU","MT","NL","PL","PT","RO","SK","SI","ES","SE"] {
            rules[country] = (.carbs, "EU")
        }
        for country in ["AE", "BH", "KW", "OM", "QA"] {
            rules[country] = (.carbs, "GSO 2233:2025")
        }
        return rules
    }()

    var isUS: Bool { rule == .us }
    var japanesePanel: Bool { region == "JP" }

    var fullUSPanel: Bool { isUS && language == "en" }
    var height: CGFloat { japanesePanel ? 276 : (fullUSPanel ? 448 : 356) }

    // Values in the corner are examples. Strict ceilings stay below the boundary.
    var result: String {
        switch rule {
        case .carbs: return grams(36)
        case .proteinFloor: return grams(9)
        case .protein80: return grams(8)
        case .energyBelow: return calories(299)
        case .rounding: return calories(254)
        case .kilojoules: return energy(1260)
        case .fatFree: return grams(0.4)
        case .drink: return calories(3)
        case .smallEnergy: return energy(39)
        case .sodiumStudy: return 0.40.formatted(.percent)
        default: return calories(300)
        }
    }

    var printedAmount: String {
        switch rule {
        case .carbs: return grams(30)
        case .proteinFloor, .protein80: return grams(10)
        case .kilojoules: return energy(1050)
        case .fatFree, .drink, .smallEnergy, .sodiumStudy: return nutrient
        default: return calories(250)
        }
    }

    var change: String? {
        switch rule {
        case .energyBand, .carbs, .kilojoules, .energyCeiling, .us:
            return 0.20.formatted(.percent.sign(strategy: .always()))
        case .proteinFloor, .protein80: return comparison
        default: return nil
        }
    }

    var comparison: String {
        let twenty = 0.2.formatted(.percent)
        switch rule {
        case .energyBand, .carbs: return "±" + twenty
        case .proteinFloor: return (-0.10).formatted(.percent)
        case .protein80: return (-0.20).formatted(.percent)
        case .energyBelow: return "<" + 1.2.formatted(.percent)
        case .rounding: return calories(10)
        case .fatFree: return "≤" + grams(0.5)
        case .drink: return "≤" + calories(4)
        case .smallEnergy: return "<" + energy(40)
        case .sodiumStudy: return "n = " + 105.formatted()
        case .canada: return 0.20.formatted(.percent.sign(strategy: .always()))
        default: return 0.20.formatted(.percent.sign(strategy: .always()))
        }
    }

    var nutrient: String {
        switch rule {
        case .carbs: return String(localized: "Carbs")
        case .proteinFloor, .protein80: return String(localized: "Protein")
        case .fatFree: return String(localized: "Fat")
        case .sodiumStudy: return String(localized: "Sodium")
        default: return String(localized: "Energy")
        }
    }

    func grams(_ value: Double) -> String {
        String(localized: "\(value.formatted()) g")
    }

    func calories(_ value: Int) -> String {
        language == "en" && !isUS ? "\(value.formatted()) kcal" : String(localized: "\(value.formatted()) cal")
    }

    func energy(_ value: Int) -> String {
        let unit = language == "zh-Hans" ? "千焦" : "kJ"
        return "\(value.formatted(.number.grouping(.never))) \(unit)"
    }

    // Each catalog story is written for one specific example. Never reuse it for
    // a different rule just because the user's language happens to match.
    static let storyRegions: [String: String] = [
        "ar":"SA", "bn":"BD", "ca":"ES", "cs":"CZ", "da":"DK", "de":"DE", "el":"GR",
        "en":"GB", "es":"ES", "fi":"FI", "fr":"FR", "gu":"IN", "he":"IL", "hi":"IN",
        "hr":"HR", "hu":"HU", "id":"ID", "it":"IT", "ja":"JP", "kn":"IN", "ko":"KR",
        "ml":"IN", "mr":"IN", "ms":"MY", "nl":"NL", "nb":"NO", "or":"IN", "pa":"IN",
        "pl":"PL", "pt":"BR", "ro":"RO", "ru":"RU", "sk":"SK", "sl":"SI", "sv":"SE",
        "ta":"IN", "te":"IN", "th":"TH", "tr":"TR", "uk":"UA", "ur":"PK", "vi":"VN",
        "zh-Hans":"CN", "zh-Hant":"TW"
    ]

    var usesCatalogStory: Bool {
        guard let home = Self.storyRegions[language], let homeRule = Self.rules[home] else { return false }
        return home == region || ((reference == "EU" || region == "CH") && homeRule.1 == "EU")
    }

    var explanation: String {
        if isUS {
            let source = region == "US" ? "" : "🇺🇸 US · "
            return source + String(localized: "The FDA allows all nutrition labels to be up to 20% off! That's wayyyyy more than macroscans 2%!")
        }
        if usesCatalogStory {
            return String(localized: "regional.label.example")
                .replacingOccurrences(of: #"(?<=\d) (?=%|g\b|kcal\b|kJ\b)"#, with: " ", options: .regularExpression)
        }
        // Regional readings for languages shared by several markets.
        switch (language, region) {
        case ("fr", "CA"): return "Au Canada, la moyenne mesurée peut atteindre 120 % de la valeur indiquée pour les calories, après ajustement pour l’arrondi."
        case ("pt", "PT"): return "Se o rótulo indicar 30 g de hidratos de carbono por 100 g, a margem de ±20% prevista nas orientações europeias corresponde a 24 a 36 g."
        case ("es", "MX"): return "¿Dice 250 kcal? La NOM-051 permite redondear a la decena más cercana. Antes de redondear, podrían ser 254 kcal."
        case ("zh-Hant", "HK"): return "標籤寫着每100克有250千卡，按食安中心的指引，實際能量可高達300千卡，相差20%。"
        case ("zh-Hans", "SG"): return "按新加坡保健促进局的指引，标签上写着250千卡，检测值达到300千卡也可能在允许范围内。"
        case ("bn", "IN"): return "লেবেলে প্রতি ১০০ গ্রামে ১০ গ্রাম প্রোটিন লেখা থাকলে, ভারতের নিয়মে ৯ গ্রামও গ্রহণযোগ্য। অর্থাৎ ১০% কম।"
        case ("ur", "IN"): return "بھارت میں اگر لیبل پر فی 100 گرام میں 10 گرام پروٹین لکھا ہو تو 9 گرام بھی قابلِ قبول ہے، یعنی 10٪ کم۔"
        case ("ta", "SG"): return "சிங்கப்பூரில் உணவு லேபிளில் 250 கலோரி என்று இருந்தாலும், பரிசோதனையில் 300 கலோரி வரை இருக்கலாம். இது 20% அதிகம்."
        case ("ms", "SG"): return "Di Singapura, jika label menyatakan 250 kcal, bacaan sebenar boleh mencecah 300 kcal. Bezanya 20%."
        case ("ar", _) where rule == .carbs: return "إذا كُتب على العبوة ٣٠ غ من الكربوهيدرات لكل ١٠٠ غ، فقد تتراوح الكمية بين ٢٤ و٣٦ غ ضمن هامش ±٢٠٪."
        case ("en", _): return englishExample
        default:
            // For other language/region pairings, show the local example with
            // translated nutrient names and units, never a foreign legal claim.
            return [reference, nutrient, illustration].joined(separator: " · ")
        }
    }

    private var englishExample: String {
        switch rule {
        case .energyBand: return "A label can say 250 kcal per 100 g and still fall within the ±20% tolerance at 200 or 300 kcal."
        case .carbs: return "A label says 30 g of carbs per 100 g. With a ±20% tolerance for that amount, even 36 g can be within range."
        case .proteinFloor: return "A label lists 10 g of protein per 100 g. India’s rules allow up to 10% less, so 9 g can still qualify."
        case .protein80: return "For a standard nutrition panel, 10 g of protein on the label can mean as little as 8 g. That’s 20% less."
        case .energyBelow: return "With 250 kcal on the label, the measured value must stay below 300 kcal. Even 299 kcal can be within range."
        case .canada: return "Canadian checks allow the sample average to reach 120% of the declared Calories after adjusting for rounding."
        case .rounding: return "A label can show 250 kcal for a food with 254 kcal. Here, calories can be rounded to the nearest ten."
        case .kilojoules: return "A label showing 1,050 kJ per 100 g can still be within tolerance at 1,260 kJ. That’s 20% more."
        case .fatFree: return "A fat-free claim can cover up to 0.5 g of fat per 100 g. Even a food with 0.4 g can qualify."
        case .drink: return "A drink with up to 4 kcal per 100 ml can leave energy off the label. That doesn’t always mean zero."
        case .smallEnergy: return "A drink with 39 kJ per 100 mL can list its energy as less than 40 kJ. The label needn’t give an exact figure."
        case .sodiumStudy: return "Researchers tested 105 packaged foods in Bangladesh. They found that 40% understated sodium on the label."
        case .energyCeiling: return "A label can say 250 kcal even when testing finds 300 kcal. That’s 20% more, still within the energy tolerance."
        case .us: return ""
        }
    }

    var illustration: String {
        switch rule {
        case .carbs: return grams(30) + " → " + result
        case .proteinFloor, .protein80: return grams(10) + " → " + result
        case .energyBand: return calories(250) + " ± " + 0.2.formatted(.percent)
        case .kilojoules: return energy(1050) + " → " + result
        case .smallEnergy, .drink, .fatFree: return comparison
        case .sodiumStudy: return "105 · " + result
        case .canada: return comparison
        default: return calories(250) + " → " + result
        }
    }
}
