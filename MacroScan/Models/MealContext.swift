import Foundation

// This file is deliberately independent of the network. Matching is cheap enough
// to run as a person types, and a journal never becomes a list of prompt examples.
private func foldedMealText(_ value: String) -> String {
    value.folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive],
                  locale: Locale(identifier: "en_US_POSIX"))
        .replacingOccurrences(of: "’", with: "'")
        .replacingOccurrences(of: #"[^\p{L}\p{M}\p{N}./%']+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
}

// Learn only from a person's words. A model's choice of ingredients is never
// evidence of a habit. An exception today cannot erase an explicit preference.
enum CookingHabit: String, CaseIterable, Codable {
    case noOil, noButter, noDressing, blackCoffee, oatMilk, almondMilk, soyMilk, skimMilk, wholeMilk

    var name: String {
        switch self {
        case .noOil: String(localized: "No added oil")
        case .noButter: String(localized: "No added butter")
        case .noDressing: String(localized: "No salad dressing")
        case .blackCoffee: String(localized: "Black coffee")
        case .oatMilk: String(localized: "Coffee with oat milk")
        case .almondMilk: String(localized: "Coffee with almond milk")
        case .soyMilk: String(localized: "Coffee with soy milk")
        case .skimMilk: String(localized: "Coffee with skim milk")
        case .wholeMilk: String(localized: "Coffee with whole milk")
        }
    }

    var group: String {
        switch self {
        case .noOil, .noButter, .noDressing: rawValue
        default: "coffee"
        }
    }

    struct Evidence: Codable, Equatable {
        let habit: CookingHabit
        let recurring: Bool
        var revoked = false
        var recorded: Date?
        var group: String { habit.group }
    }

    private static func preparationPhrase(_ text: String) -> String {
        var s = foldedMealText(text)
        if s.hasPrefix("please ") { s.removeFirst("please ".count) }
        if s.hasPrefix("remember ") || s.hasPrefix("when i cook ") || s.hasPrefix("from now on ") {
            s = s.replacingOccurrences(of: #"^(?:remember (?:that )?|when i cook (?=(?:i|we) )|from now on )"#, with: "", options: .regularExpression)
        }
        if s.contains("coffee") {
            s = s.replacingOccurrences(of: #"^every (?:day|morning) (i|we) "#, with: "$1 always ", options: .regularExpression)
                .replacingOccurrences(of: #"\b(my|our) (?:morning|daily) coffee\b"#, with: "$1 coffee", options: .regularExpression)
                .replacingOccurrences(of: #"^(?:i|we)(?:'ve| have)? (?:just )?switched to (?:drinking )?"#,
                                      with: "i always have ", options: .regularExpression)
        }
        if s.contains("dressing"),
           s.range(of: #"^(?:(?:i|we) (?:always )?(?:eat|have|take) (?:my|our) salads? without (?:any )?dressing|never (?:add|put) (?:salad )?dressing (?:on|to) (?:my|our) salads?)$"#,
                   options: .regularExpression) != nil {
            return "i never use dressing"
        }
        if s.hasPrefix("stop adding ") {
            s = s.replacingOccurrences(of: #"^stop adding (oil|butter|dressing) to (?:my|our) (?:food|meals)$"#,
                                       with: "i never add $1", options: .regularExpression)
        }
        return s
    }

    static func signals(in text: String) -> [Evidence] {
        signals(for: preparationPhrase(text))
    }

    private static func signals(for s: String) -> [Evidence] {
        guard !s.isEmpty else { return [] }
        func contains(_ pattern: String) -> Bool {
            s.range(of: pattern, options: .regularExpression) != nil
        }
        if homeWithoutOil.contains(s) { return [Evidence(habit: .noOil, recurring: true)] }
        // Do not generalize a restaurant order, someone else's preferences,
        // an occasional exception or a rule limited to one recipe.
        guard !contains(#"\b(?:delivery|restaurant|takeout|ordered|takeaway|bought|store bought|they|menu|cafe|packaged|starbucks|(?:my|our) (?:friend|wife|husband|partner|mom|mum|dad|brother|sister|kid|child|daughter|son)(?:'s)?|he|she|him|her|his|their)\b"#),
              !contains(#"\b(?:this time|today|tonight|this one|this meal|just now|for once|yesterday|this morning|for this|this dish|sometimes|occasionally|rarely|except|unless|if i|on weekends|on weekdays|when i (?:make|prepare|cook (?!without|with|i\b))|for this recipe|i (?:cook|fry) (?:my |the )?\w+ without)\b"#)
        else { return [] }

        guard !contains(#"\b(?:(?:didn'?t|did not|never) (?:say|mean|ask|tell)|no (?:butter|oil|dressing) left|ran out of|out of (?:oil|butter|dressing))\b"#) else { return [] }

        var result: [Evidence] = []
        let doubleNegative = contains(#"\b(?:never|don'?t|do not|didn'?t|did not|not) (?:always |usually )?(?:(?:cook|fry|make|eat|have) )?(?:without|skip|omit|remove)\b"#)
        let paired = #"(?:(?:any|added|cooking) )*(?:oil (?:or|and) (?:added )?butter|butter (?:or|and) (?:added )?oil)"#
        for (habit, food) in [(Self.noOil, "(?:(?:any|added|extra|cooking|olive|vegetable|canola|avocado|coconut|sesame) )*oil"),
                              (.noButter, "(?:any |added )*butter"), (.noDressing, "(?:salad )?dressing")] {
            let forget = contains(#"\b(?:forget|reset|clear) (?:my |the )?(?:no )?"# + food + #" (?:rule|preference|default)\b"#)
            let stops = contains(#"\b(?:(?:i|we) (?:use |cook with |add )"# + food + #" (?:now|again|from now on)|(?:i|we) (?:now|always) (?:use|cook with|add) "# + food + #")\b"#)
            // Declining a particular kind of oil doesn't rule out other oils.
            if habit == .noOil, contains(#"\b(?:olive|vegetable|canola|avocado|coconut|sesame|peanut|sunflower) oil\b"#), !stops { continue }
            let target = habit == .noDressing ? food : "(?:" + paired + "|" + food + ")"
            let rule = contains(#"\b(?:(?:i|we) (?:still )?(?:never|don'?t|do not|no longer) (?:use |cook with |add |fry (?:with|in) )|(?:i|we) stopped (?:cooking with|using|adding) |(?:i|we) (?:always |usually )?(?:cook|fry) (?:without|with no) |never (?:use|add) |always (?:without|no) )"# + target + #"\b"#)
            let omitted = contains(#"\b(?:no |without |didn'?t (?:use|add) |did not (?:use|add) |omit |remove |skip )"# + target + #"\b"#)
            if (stops || rule) && contains(#"\b"# + target + #" (?:in|on|for|with|to|when (?!i cook$)|while)\b"#) { continue }
            if forget || (stops && !rule && !omitted) {
                result.append(Evidence(habit: habit, recurring: true, revoked: true))
            } else if (rule || omitted) && !doubleNegative {
                result.append(Evidence(habit: habit, recurring: rule))
            }
        }
        // Bind milk to the drink itself, not to cereal or another dish in the
        // same note. Never learn the exact opposite of a negative statement.
        let drink = #"(?:coffee|latte|cappuccino|espresso|flat white|cold brew)"#
        let isBlack = contains(#"\b(?:black (?:iced |hot )?(?:coffee|espresso|cold brew)|(?:coffee|espresso|cold brew) black)\b"#)
        let coffeeClause = isBlack
            ? s.replacingOccurrences(of: #"\b(?:no|without) (?:milk|sugar|cream)\b"#, with: "", options: .regularExpression)
            : s
        if contains(#"\b"# + drink + #"\b"#),
           coffeeClause.range(of: #"\b(?:never|don'?t|didn'?t|haven'?t|do not|did not|have not|no longer|not|can'?t|cannot|isn'?t|wasn'?t|weren'?t|without|no|skip|remove)\b"#,
                              options: .regularExpression) == nil {
            let matches = [(Self.blackCoffee, "black"), (.oatMilk, "oat milk"), (.almondMilk, "almond milk"),
                           (.soyMilk, "soy milk"), (.skimMilk, "skim milk"), (.wholeMilk, "whole milk")].filter { habit, milk in
                if habit == .blackCoffee { return isBlack }
                return contains(#"\b(?:"# + drink + #" (?:made )?(?:with|using) (?:a splash of |some )?"# + milk
                                + "|" + milk + #" (?:(?:in|for|with) (?:my |the |our )?)?(?:iced |hot )?"# + drink + #")\b"#)
            }
            if let (habit, _) = matches.first, matches.count == 1,
               !contains(#"\bmilk (?:and|or) (?:oat|almond|soy|skim|whole) milk\b"#) {
                let rule = contains(#"\b(?:always|usually|every time) (?:take|use|put|drink|have|make|add)\b"#)
                    || contains(#"\b(?:i|we) only (?:take|use|drink|have)\b"#)
                    || contains(#"\b(?:i|we) (?:take|drink) (?:my |our )?coffee\b|\b(?:use|put|add) (?:oat|almond|soy|skim|whole) milk in my coffee\b"#)
                result.append(Evidence(habit: habit, recurring: rule))
            }
        }
        return result
    }

    // Standalone declarations are intentionally narrow. A whole sentence
    // must match, so a one-off order cannot silently change future meals.
    private static let homeWithoutOil = Set([
        "I never use oil when cooking", "I don't cook with oil", "I do not cook with oil", "I never cook in oil",
        "I don't ever cook with oil", "I never use any oil", "I use no oil", "I always cook without oil",
        "I don't use oil when cooking", "I never cook with any oil", "I don't cook in oil",
        "I never add oil when cooking", "I make everything without oil", "I never use oil in my cooking",
        "I don't use oil in my cooking", "I always cook oil free", "I cook oil free", "When I cook I never use oil",
        "আমি কখনও তেল দিয়ে রান্না করি না", "Sempre cuino sense oli", "Vždy vařím bez oleje",
        "Jeg laver altid mad uden olie", "Μαγειρεύω πάντα χωρίς λάδι", "Laitan aina ruokaa ilman öljyä",
        "હું હંમેશાં તેલ વગર રસોઈ કરું છું", "אני תמיד מבשל בלי שמן", "אני תמיד מבשלת בלי שמן",
        "Uvijek kuham bez ulja", "Mindig olaj nélkül főzök", "ನಾನು ಯಾವಾಗಲೂ ಎಣ್ಣೆ ಇಲ್ಲದೆ ಅಡುಗೆ ಮಾಡುತ್ತೇನೆ",
        "ഞാൻ എപ്പോഴും എണ്ണയില്ലാതെ പാചകം ചെയ്യുന്നു", "मी नेहमी तेल न घालता स्वयंपाक करतो",
        "मी नेहमी तेल न घालता स्वयंपाक करते", "Saya sentiasa memasak tanpa minyak",
        "ମୁଁ ସବୁବେଳେ ବିନା ତେଲରେ ରୋଷେଇ କରେ", "ਮੈਂ ਹਮੇਸ਼ਾ ਬਿਨਾਂ ਤੇਲ ਦੇ ਖਾਣਾ ਬਣਾਉਂਦਾ ਹਾਂ",
        "ਮੈਂ ਹਮੇਸ਼ਾ ਬਿਨਾਂ ਤੇਲ ਦੇ ਖਾਣਾ ਬਣਾਉਂਦੀ ਹਾਂ", "Gătesc mereu fără ulei",
        "Vždy varím bez oleja", "Vedno kuham brez olja", "நான் எப்போதும் எண்ணெய் இல்லாமல் சமைப்பேன்",
        "నేను ఎప్పుడూ నూనె లేకుండా వంట చేస్తాను", "ฉันทำอาหารโดยไม่ใช้น้ำมันเสมอ",
        "میں ہمیشہ بغیر تیل کے کھانا پکاتا ہوں", "میں ہمیشہ بغیر تیل کے کھانا پکاتی ہوں",
        "Nunca cocino con aceite", "No uso aceite para cocinar", "Siempre cocino sin aceite",
        "Je cuisine toujours sans huile", "Je ne cuisine jamais avec de l'huile",
        "Ich koche immer ohne Öl", "Ich benutze nie Öl zum Kochen", "Non uso mai olio per cucinare",
        "Cucino sempre senza olio", "Nunca cozinho com óleo", "Sempre cozinho sem óleo",
        "Ik kook altijd zonder olie", "Jag lagar alltid mat utan olja", "Jeg lager alltid mat uten olje",
        "Я всегда готовлю без масла", "Я ніколи не готую на олії", "Zawsze gotuję bez oleju",
        "मैं बिना तेल के खाना बनाता हूँ", "मैं बिना तेल के खाना बनाती हूँ", "Saya selalu masak tanpa minyak",
        "أطبخ دائمًا بدون زيت", "我做饭从不放油", "我做菜不放油", "我煮飯從不放油",
        "料理に油は使いません", "いつも油を使わずに料理します", "요리할 때 기름을 안 써요",
        "요리할 때 기름을 쓰지 않아요", "Tôi luôn nấu ăn không dầu", "Yemek yaparken hiç yağ kullanmam"
    ].map(foldedMealText))

    // A standalone preference is a local action, never a new zero-calorie meal.
    static func standalone(_ text: String) -> [Evidence]? {
        guard text.count < 146 else { return nil }
        let s = preparationPhrase(text)
        if homeWithoutOil.contains(s) { return [Evidence(habit: .noOil, recurring: true)] }
        guard !s.isEmpty, s.count < 110 else { return nil }

        // Most entries begin with a food or a repeat. Only instructions
        // can become preferences without creating a meal.
        guard let start = s.split(separator: " ", maxSplits: 1).first,
              ["i", "we", "at", "always", "never", "clear", "reset", "forget", "use", "add", "take", "put", "drink"].contains(start)
        else { return nil }
        let subject = #"^(?:at home )?(?:i |we )?(?:still )?(?:(?:never|don'?t|do not|no longer|now|always|usually|only) )?"#
        let action = #"(?:use|cook|cook with|cook without|add|fry in|fry with|take|drink|have|put|stopped cooking with|stopped using|stopped adding) "#
        let cooking = #"(?:any |added |cooking |olive |salad |no )*(?:oil(?: (?:and|or) butter)?|butter(?: (?:and|or) oil)?|dressing)"#
        let milk = #"(?:oat|whole|almond|soy|skim) milk"#
        let coffee = #"(?:black coffee|(?:my |our )?coffee (?:black|with (?:a splash of )?"# + milk + ")|" + milk + " (?:in my|for) coffee)"
        let modifier = #"(?: (?:at home|at all|now|again|from now on|when i cook))?$"#
        let reset = #"^(?:forget|clear|reset) (?:my |the )?(?:no )?(?:oil|butter|dressing) (?:rule|preference|default)$"#
        guard s.range(of: subject + action + "(?:" + cooking + "|" + coffee + ")" + modifier,
                      options: .regularExpression) != nil || s.range(of: reset, options: .regularExpression) != nil else { return nil }
        let rules = signals(for: s).filter(\.recurring)
        return rules.isEmpty ? nil : rules
    }

    static func resolve(explicit: [Evidence], meals: [MealEntry]) -> [String] {
        var rules = Dictionary(explicit.map { ($0.group, $0) }, uniquingKeysWith: { _, new in new })
        var votes: [String: [Evidence]] = [:]
        // A repeat copies nutrition, never another vote. Each saved meal can
        // contribute at most one signal per preference, even after many edits.
        for meal in meals.prefix(60) {
            for signal in meal.preparation ?? [] {
                votes[signal.group, default: []].append(signal)
            }
        }
        for (group, evidence) in votes {
            if let rule = evidence.filter(\.recurring).max(by: { ($0.recorded ?? .distantPast) < ($1.recorded ?? .distantPast) }),
               (rule.recorded ?? .distantPast) >= (rules[group]?.recorded ?? .distantPast) {
                rules[group] = rule
            } else if rules[group] == nil, let newest = evidence.first, evidence.count >= 3,
                      evidence.prefix(3).allSatisfy({ $0.habit == newest.habit && !$0.revoked }) {
                rules[group] = newest
            }
        }
        return rules.values.filter { !$0.revoked }.map { $0.habit.rawValue }.sorted()
    }
}

// A choice is anchored to the actual saved version. No image is copied into it.
struct MealReference: Codable, Equatable, Identifiable {
    let sourceID: String
    let index: Int?                 // nil denotes the whole serving
    let name: String
    let grams: Double?              // amount to add, never a cumulative amount
    let known: FoodNutrients?       // exact nutrition can stay on the phone
    let units: Double              // how many single portions the user requested
    var byServing = false          // split a counted meal before applying units
    var household: String?
    var pieces: Int?              // reliable count for the original side
    var byPiece = false
    var removing = false          // only in edits of this ingredient on this meal

    var servingFraction: Double {
        units / Double(byPiece ? pieces ?? 1 : 1)
    }

    private static func amount(_ note: String?) -> String? {
        let first = note?.split(whereSeparator: { ",(".contains($0) }).first?.trimmingCharacters(in: .whitespaces) ?? ""
        guard first.utf16.count <= 26,
              first.range(of: #"(?i)^[0-9¼½¾⅓⅔⅛./ ]+ *(?:(?:level|heaped|small|large) )?(?:cups?|bowls?|plates?|tbsp|tsp|slices?|pieces?|scoops?|servings?|portions?|eggs?|tacos?|mugs?|cans?|glasses|glass|tablespoons?|teaspoons?)$"#, options: .regularExpression) != nil else { return nil }
        return first
    }

    var id: String { sourceID + "/" + (index.map(String.init) ?? "meal") }

    func matches(_ meal: MealEntry) -> Bool {
        guard meal.scanId == sourceID else { return false }
        if removing, let index { return self == Self.reduction(meal, index: index, fraction: units) }
        if let index { return self == Self.side(meal, index: index, units: units, byPiece: byPiece) }
        return self == Self.whole(meal, units: units, byServing: byServing)
    }

    var label: String {
        if let household { return name + " · " + household }
        if let grams {
            return name + " · " + grams.formatted(.number.precision(.fractionLength(0...1))) + " g"
        }
        if let amount = known?.calories?.amount { return name + " · " + String(localized: "\(Int(amount.rounded()).formatted()) cal") }
        return name
    }

    static func whole(_ meal: MealEntry, units: Double = 1, byServing: Bool = false) -> MealReference? {
        let original = meal.repeatUnit ?? meal.nutrients
        guard original.isUsableEstimate, units > 0 else { return nil }
        let divisor = byServing && meal.repeatUnit == nil ? MealIntent.servingCount(meal) : 1
        let food = original.multiplied(by: units / divisor)
        guard food.isUsableEstimate else { return nil }
        return MealReference(sourceID: meal.scanId, index: nil, name: meal.displayTitle,
                             grams: food.edibleWeight, known: food, units: units, byServing: byServing,
                             household: units == 1 ? amount(food.details?.servingSize) : nil)
    }

    // The portion editor strips per-row units so old counts cannot reappear.
    // Recover only the nutrient density from its unrounded original. Checking
    // both identity and projected mass also covers portions saved by older apps.
    private static func portionUnit(_ row: MealIngredient, index: Int, in meal: MealEntry) -> MealIngredient {
        guard row.unitNutrition == nil, let portion = meal.portion, (0..<1).contains(portion.scale),
              let original = portion.original.ingredients, original.indices.contains(index),
              original[index].name == row.name, let amount = row.presentation.grams,
              let full = original[index].presentation.grams, abs(full * portion.scale - amount) < 0.0001,
              let weight = original[index].unitGrams, weight.isFinite, weight > 0,
              let unit = original[index].unitNutrition, unit.isUsableEstimate else { return row }
        var recovered = row
        recovered.unitGrams = amount
        recovered.unitNutrition = unit.multiplied(by: amount / weight)
        return recovered
    }

    // A split refers to the quantity currently shown, including seconds.
    // Never remove the only row or use an earlier unit as a cumulative weight.
    static func reduction(_ meal: MealEntry, index: Int, fraction: Double) -> MealReference? {
        guard let rows = meal.nutrients.ingredients, rows.count > 1, rows.indices.contains(index),
              fraction > 0, fraction <= 1 else { return nil }
        let row = portionUnit(rows[index], index: index, in: meal), item = row.presentation
        guard let mass = item.grams, mass * fraction >= 0.01,
              !item.name.isEmpty, item.name.utf16.count <= 160 else { return nil }
        let grams = mass * fraction
        var known: FoodNutrients?
        if let unit = row.unitNutrition, let weight = row.unitGrams, weight > 0 {
            known = unit.multiplied(by: grams / weight)
            guard known?.isUsableEstimate == true else { return nil }
        }
        return MealReference(sourceID: meal.scanId, index: index, name: item.name, grams: grams,
                             known: known, units: fraction,
                             household: fraction == 1 ? amount(item.note) : nil, removing: true)
    }

    static func side(_ meal: MealEntry, index: Int, units: Double = 1, byPiece: Bool = false) -> MealReference? {
        guard let rows = meal.nutrients.ingredients, rows.indices.contains(index),
              let originalGrams = rows[index].presentation.grams else { return nil }
        let batch = MealIntent.batchCount(meal)
        let stored = meal.repeatUnit?.ingredients.flatMap { items -> Double? in
            guard items.indices.contains(index), items[index].name == rows[index].name else { return nil }
            return items[index].presentation.grams
        }
        let row = portionUnit(rows[index], index: index, in: meal)
        let mass = row.unitGrams ?? stored ?? (originalGrams / batch)
        let count = row.unitPieces ?? (batch == 1 ? MealIntent.itemCount(row.presentation.note) : nil)
        let split = byPiece && (count ?? 1) > 1
        let fraction = units / Double(split ? count ?? 1 : 1)
        guard units > 0, mass * fraction > 0, mass * fraction <= 10_000 else { return nil }
        let title = rows[index].presentation.name
        guard !title.isEmpty, title.utf16.count <= 160 else { return nil }
        let single = rows.count == 1 && meal.nutrients.isUsableEstimate
        var exact = row.unitNutrition ?? (single ? meal.repeatUnit ?? meal.nutrients : nil)
        if row.unitNutrition != nil {
            // The persisted per-ingredient unit cannot own another ingredient
            // tree. Restore its one row when creating a standalone entry.
            exact?.name = title
            exact?.ingredients = [MealIngredient(name: title, grams: mass)]
            exact?.details = MealDetails(servingSize: mass.formatted() + " g")
        }
        let known = exact?.multiplied(by: row.unitNutrition == nil ? fraction / batch : fraction)
        guard known?.isUsableEstimate != false else { return nil }
        return MealReference(sourceID: meal.scanId, index: index, name: title, grams: mass * fraction,
                             known: known, units: units,
                             household: !split && units == 1 && batch == 1 ? amount(row.presentation.note) : nil,
                             pieces: count, byPiece: split)
    }
}

enum MealIntent: Equatable {
    case estimate
    case reuse(MealReference)
    case clarify([MealReference])
    case preference([CookingHabit.Evidence])

    var match: MealReference? { if case .reuse(let item) = self { item } else { nil } }
    var needsAnswer: Bool { if case .clarify = self { true } else { false } }

    // Normalize the request around the food, never the journal entry itself.
    // Both prefix and suffix have to match. A missing, inflected or unrelated
    // food still needs the ordinary matching/estimation path.
    private static let repeatPatterns: [(prefix: String, suffix: String)] = [
        "حصة أخرى من food", "আরেক বাটি food", "una altra ració de food", "ještě jednu porci food",
        "en portion food mere", "noch eine Portion food", "άλλη μια μερίδα food", "otra porción de food",
        "vielä yksi annos food", "une autre portion de food", "વધુ એક વાટકી food", "עוד מנה של food",
        "एक और कटोरी food", "još jedna porcija food", "még egy adag food", "satu porsi food lagi",
        "un’altra porzione di food", "foodをもう一杯", "ಇನ್ನೊಂದು ಬಟ್ಟಲು food", "food 한 그릇 더",
        "ഒരു പാത്രം food കൂടി", "आणखी एक वाटी food", "satu lagi hidangan food", "en porsjon food til",
        "nog een portie food", "ଆଉ ଗୋଟେ ଗିନା food", "ਇੱਕ ਹੋਰ ਕੌਲੀ food", "jeszcze jedna porcja food",
        "mais uma porção de food", "încă o porție de food", "ещё одну порцию food", "ešte jednu porciu food",
        "še ena porcija food", "en portion food till", "இன்னொரு கிண்ணம் food", "ఇంకో గిన్నె food",
        "ขอfoodอีกจาน", "bir porsiyon daha food", "ще одну порцію food", "ایک اور پیالی food",
        "thêm một bát food", "再来一份food", "再來一碗food", "حصة ثانية من food", "আরও এক বাটি food",
        "encore une portion de food", "une autre portion d’food", "une autre portion du food",
        "una porción más de food", "otra ración de food", "ještě jedna porce food",
        "ho preso un’altra porzione di food", "foodをもう一皿", "foodをもう一つ", "foodもう一杯", "foodもう一皿", "food 한 개 더",
        "ще одна порція food", "ещё одна порция food", "ขอfoodอีกถ้วย", "food bir porsiyon daha",
        "thêm một chén food", "再来一碗food", "再來一份food", "en extra portion food", "een extra portie food",
        "jeszcze jedną porcję food", "ещё порцию food", "me sirve otra porción de food",
        "eine weitere Portion food",
    ].map { pattern in
        let parts = foldedMealText(pattern).components(separatedBy: "food")
        return (parts[0], parts[1])
    }

    private static func normalizedRepeat(_ s: String) -> String {
        for (prefix, suffix) in repeatPatterns where s.hasPrefix(prefix) && s.hasSuffix(suffix) {
            let name = s.dropFirst(prefix.count).dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return "another serving of " + name }
        }
        return s
    }

    // Only match an explicit change to one named side. "I only ate the
    // rice" is a different request, as is an instruction with a second clause.
    private static func reduction(_ text: String) -> (name: String, fraction: Double)? {
        if let m = text.wholeMatch(of: #/(?:(?:i )?(?:split|shared) (?:the |my )?(.+?) (?:evenly |equally )?with (?:a |one |my )?(?:friend|partner|spouse|husband|wife|sister|brother|one other person|someone else)(?: equally| evenly)?)/#) {
            return (String(m.1), 0.5)
        }
        if let m = text.wholeMatch(of: #/(?:(?:i )?(?:ate|had|used|left|skipped|didn'?t eat) )?(half|a quarter|one quarter|three quarters|a third|one third|two thirds|1\/2|1\/4|3\/4|1\/3|2\/3|25%|50%|75%)(?: of)? (?:the |my )?(.+?)(?: behind)?/#) {
            let amount: Double
            switch m.1 {
            case "one quarter", "a quarter", "25%", "1/4": amount = 0.25
            case "three quarters", "75%", "3/4": amount = 0.75
            case "one third", "a third", "1/3": amount = 1.0 / 3
            case "two thirds", "2/3": amount = 2.0 / 3
            default: amount = 0.5
            }
            let left = text.range(of: #"^(?:i )?(?:left|skipped|didn'?t eat) "#, options: .regularExpression) != nil
            return (String(m.2), left ? amount : 1 - amount)
        }
        if let m = text.wholeMatch(of: #/(?:everything (?:but|except)|remove|without|skip|exclude|no|there was no|(?:i )?(?:skipped|left out|didn'?t eat|did not eat|didn'?t have|did not have|didn'?t use|did not use|had no)) (?:the |any |my )?(.+)/#) {
            return (String(m.1), 1)
        }
        return nil
    }

    // ISO8601DateFormatter rounds to milliseconds. A just-saved serving
    // can therefore read a fraction of a millisecond ahead of the caller.
    private static func isRecent(_ entry: MealEntry, at now: Date) -> Bool {
        guard let date = MealEntry.parseISO(entry.date) else { return false }
        return (-0.001...21_600.0).contains(now.timeIntervalSince(date))
    }

    // Normalize the request around the food, never the food itself. Only
    // remove complete, anchored phrases. An unrecognized amount or a second
    // clause must survive so it can fall through to a normal estimate.
    private static func repeatRequest(_ input: String, editing: Bool) -> String {
        let action = #"(?:got|had|ate|drank|took|finished|want|ordered|made|have|added|went back for|ended up (?:having|eating|getting))"#
        let command = #"(?:log|add|count|record|put down)"#
        let polite = #"(?:can|could|would) you (?:(?:please )?"# + command + #"|mind (?:adding|logging|counting|recording))"#
        let lead = #"^(?:(?:actually|please|then|also) )?(?:i |we )?(?:(?:just|also|then|actually) )?(?:"# + action +
                   "|" + command + #"|give me|i'd like|i'll have|can i get|"# + polite + ") "
        var text = input.replacingOccurrences(of: lead, with: "", options: .regularExpression)
        text = text.replacingOccurrences(
            of: #"(?: to (?:my |this |that |the )?(?:dish|meal|bowl|plate)| to (?:this|that)| from (?:this|that) (?:dish|meal|bowl|plate)| for me| please){1,3}$"#,
            with: "", options: .regularExpression)
        if text == "what i usually eat" || text == "what i normally eat" { return "my usual" }
        if text.hasPrefix("another ") {
            text = text.replacingOccurrences(of: #"^another (two|three|2|3) (?=(?:portions|helpings|servings|bowls|plates|slices|pieces|scoops)\b)"#,
                                             with: "$1 more ", options: .regularExpression)
        }
        // A new log may refer to a fraction of the previous serving.
        // In an edit “I had half” means reduce, never add half again.
        if !editing && text.hasPrefix("half ") {
            if let m = text.wholeMatch(of: #/half as much (.+) as (?:last time|before)/#) {
                return "another half serving of " + m.1 + " as last time"
            }
            text = text.replacingOccurrences(of: #"^half (?:a (?:portion|serving|helping) )?of (?:that|the same|the previous) "#,
                                             with: "another half serving of that ", options: .regularExpression)
        }
        return text.replacingOccurrences(
            of: #"(?: (?:from|as|like) (?:my |the )?(?:last|previous) (?:meal|dish|bowl|plate)| (?:that |as )?i (?:just )?(?:had|ate|got)(?: earlier)?| same as last time)$"#,
            with: " as last time", options: .regularExpression)
    }

    // Only complete follow-ups qualify. New measures, exclusions, swaps and
    // multiple clauses belong to the estimator, not a partial history match.
    static func resolve(_ text: String, entries: [MealEntry], editing: MealEntry? = nil,
                        now: Date = Date()) -> Self {
        var s = foldedMealText(text).replacingOccurrences(of: "servicing", with: "serving")
        guard !s.isEmpty, s.count <= 220 else { return .estimate }
        if editing == nil, let rules = CookingHabit.standalone(text) { return .preference(rules) }
        if editing != nil && ["fix", "fix it", "wrong", "that's wrong", "not right", "make it right", "change it", "adjust it", "edit", "no", "instead", "different"].contains(s) {
            return .clarify([])
        }
        if editing == nil && (["food", "meal", "breakfast", "lunch", "dinner", "snack", "i ate", "i had", "i ate dinner",
                               "some food", "a little", "a bit", "i had dinner", "i had lunch", "something"].contains(s)
                               || !s.contains(where: { $0.isLetter || $0.isEmojiFood })) {
            return .clarify(recent(entries))
        }
        let reduction = editing == nil ? nil : Self.reduction(s)
        if let reduction {
            s = "another serving of " + reduction.name
        } else {
            s = s.replacingOccurrences(of: #" (?:keep (?:the rest|everything else) the same|same (?:amount|size|portion)|nothing else changed|leave the rest alone)$"#,
                                       with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^please "#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\bwhole (serving|portion|helping)\b"#, with: "$1", options: .regularExpression)
            s = repeatRequest(s, editing: editing != nil)
            if s == "a bit more" || s == "a little more" { return .clarify([]) }
            if ["that thing", "the same thing", "the one from before", "again"].contains(s) {
                return .clarify(editing == nil ? recent(entries) : [])
            }
        }
        let priorDay = s.hasSuffix(" yesterday") || s == "same as yesterday"
        let usual = s.hasPrefix("my usual") || s.hasPrefix("the usual") || s == "usual" || s.hasSuffix(" as usual")
        let namedPast = priorDay || s.hasSuffix(" as last time") || s.hasSuffix(" as before") || s.hasSuffix(" again") || s.hasSuffix(" as usual")
        let vague = ["it", "this", "that", "those", "one of those", "the other one", "the same", "same", "that stuff", "same thing"]
        let isVague = vague.contains(s)
        let start = #"^(?:(?:one|1|two|2|three|3|half|a|an) (?:more|extra|additional|second)|another half|another|an? second|(?:a )?refill|seconds|second helping|(?:some )?more(?: of)?|(?:the )?same (?:amount|portion|serving|helping)|same|the same|repeat|my usual|the usual|usual|extra serving|one additional|plus another|otro|otra|もう一杯|もう一皿|한 그릇 더)(?: |$)"#
        s = normalizedRepeat(s)
        let prefix = s.range(of: start, options: .regularExpression)
        guard prefix != nil || namedPast || isVague else { return .estimate }
        var units = s.hasPrefix("two ") || s.hasPrefix("2 ") ? 2.0 : s.hasPrefix("three ") || s.hasPrefix("3 ") ? 3.0 : 1.0
        if s.hasPrefix("half ") || s.hasPrefix("another half") { units = 0.5 }
        let seconds = s == "seconds" || s == "second helping"
        let definite = s.hasPrefix("same") || s.hasPrefix("the same") || usual || isVague || s.contains(" of the ") || s.contains(" of that ")
        if let prefix { s.removeSubrange(prefix) }
        s = s.replacingOccurrences(of: #"(?:^| )(?:(?:as |from )?(?:the )?(?:last time|last meal|my last meal|before|yesterday|earlier|usual)|again)$"#, with: "", options: .regularExpression)
        let pieceUnit = s.range(of: #"^(?:slices?|pieces?|scoops?)\b"#, options: .regularExpression) != nil
        let explicitUnit = s.range(of: #"^(?:half (?:a )?)?(?:helpings?|portions?|servings?|bowls?|plates?|slices?|scoops?|pieces?)\b"#, options: .regularExpression) != nil
        s = s.replacingOccurrences(of: #"^(?:half (?:a )?)?(?:(?:helpings?|portions?|servings?|bowls?|plates?|slices?|scoops?|pieces?|side(?= of)) )?(?:(?:of|from|de|du|des|di|von) )?(?:(?:my|this|those|that|the|some|la|el|le) )?"#, with: "", options: .regularExpression)
        if reduction != nil && ["one", "all", "dish", "meal", "it", "this", "that", "plate", "bowl", "serving", "everything"].contains(s) {
            return .estimate
        }
        if ["serving", "portion", "helping", "bowl", "plate", "dish", "one", "meal", "thing", "seconds"].contains(s) || vague.contains(s) { s = "" }
        guard s.range(of: #"\d|\b(?:with|and|but|plus|without|no|instead|minus|except|less|only|not|cup|cups|grams|ounces|oz|tbsp|tsp)\b"#, options: .regularExpression) == nil else { return .estimate }

        var candidates = editing.map { [$0] } ?? Array(entries.prefix(40))
        if priorDay, editing == nil {
            candidates = candidates.filter { Calendar.current.isDate($0.parsedDate, inSameDayAs: Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now) }
        }
        if ["breakfast", "lunch", "dinner"].contains(s), editing == nil {
            let hours = s == "breakfast" ? 4..<11 : s == "lunch" ? 11..<16 : 16..<24
            candidates = candidates.filter { hours.contains(Calendar.current.component(.hour, from: $0.parsedDate)) }
            s = ""
        }
        if s.isEmpty {
            guard reduction == nil else { return .estimate }
            guard let first = candidates.first else { return .clarify([]) }
            let recentMeal = isRecent(first, at: now)
            if editing == nil {
                if usual {
                    return customary(candidates.prefix(12).compactMap { MealReference.whole($0, units: units) })
                }
                if (!recentMeal && !priorDay && !namedPast) || isVague || (priorDay && candidates.count > 1) {
                    return .clarify(recent(candidates))
                }
            }
            if !seconds && !explicitUnit && !definite && !namedPast && (first.nutrients.ingredients?.count ?? 0) > 1 {
                return .clarify(choices(first, units: units))
            }
            let divide = explicitUnit && itemCount(first.nutrients.details?.servingSize ?? "") == nil
            return MealReference.whole(first, units: units, byServing: divide).map(Self.reuse) ?? .clarify([])
        }
        let target = words(s)
        guard !target.isEmpty else { return .estimate }
        var customaryOptions: [MealReference] = []
        // Repeated items in a long journal often share identical row names.
        // Fold each distinct name only once. Keep no index after this lookup.
        var vocabulary: [String: Set<String>] = [:]
        func terms(_ name: String) -> Set<String> {
            if let cached = vocabulary[name] { return cached }
            let tokens = words(name)
            vocabulary[name] = tokens
            return tokens
        }
        func canStandAlone(_ label: Set<String>, name: String) -> Bool {
            guard target.isSubset(of: label) else { return false }
            if label == target { return true }
            // An unsplit "rice & beans" or "salmon with potatoes" row
            // provides no reliable weight for just one of its ingredients.
            if !label.isDisjoint(with: ["and", "with", "plus", "over", "in", "on", "alongside"]) ||
                name.contains(where: { "&+/".contains($0) }) { return false }
            // “No butter” must never subtract a serving of peanut butter.
            // Accept ordinary preparations of dairy butter. Other varieties
            // remain available by their full names.
            if target == ["butter"] { return label.isSubset(of: dairyButterWords) }
            if target == ["rice"] && !label.isDisjoint(with: ["paper", "cauliflower"]) { return false }
            if !label.subtracting(target).isDisjoint(with: dishes) {
                // Preserve the head noun even with a named ingredient as a modifier.
                guard let last = foldedMealText(name).split(separator: " ").last,
                      let head = words(String(last)).first,
                      dishes.contains(head), target.contains(head) else { return false }
            }
            return true
        }
        for meal in candidates {
            let title = terms(meal.displayTitle)
            let matches = (meal.nutrients.ingredients ?? []).enumerated().filter { _, row in
                canStandAlone(terms(row.name), name: row.name)
            }
            // A descriptor in a compound dish isn't the whole dish ("rice"
            // in rice noodles). Only count an individual piece when its yield
            // is known. If the last relevant portion is stale, ask first.
            let namedItem = canStandAlone(title, name: meal.displayTitle) && target.isDisjoint(with: ["rice", "chicken", "oil", "milk", "cheese"])
            guard title == target || namedItem || !matches.isEmpty else { continue }
            let count = servingCount(meal)
            // For a single-food entry the package count can be present only
            // on the meal ("6 nuggets"), with no count on its ingredient.
            let onlyRow = meal.nutrients.ingredients?.count == 1 &&
                matches.first.map { terms($0.element.name) == title } == true
            let isWhole = title == target || (namedItem && (matches.isEmpty || onlyRow) &&
                (usual || namedPast || count > 1 || meal.repeatUnit != nil || (meal.nutrients.ingredients ?? []).count <= 1))
            let askFirst = editing == nil && !usual && !namedPast && !isRecent(meal, at: now)
            if reduction == nil && isWhole {
                // An unspecified whole pizza is never evidence for one slice.
                if pieceUnit, meal.repeatUnit == nil, itemCount(meal.nutrients.details?.servingSize ?? "") == nil {
                    return .estimate
                }
                // A serving of six nuggets is distinct from a single nugget.
                let countedPieces = itemCount(meal.nutrients.details?.servingSize ?? "") != nil
                let single = countedPieces ? (pieceUnit || (!explicitUnit && !definite && !namedPast)) : (explicitUnit || target.count == 1)
                if let whole = MealReference.whole(meal, units: units, byServing: single) {
                    if usual, editing == nil { customaryOptions.append(whole); continue }
                    return askFirst ? .clarify([whole]) : .reuse(whole)
                }
            }
            guard !matches.isEmpty else { continue }
            let individual = pieceUnit || (!explicitUnit && !definite && !namedPast)
            let options = matches.compactMap { pair -> MealReference? in
                if let reduction { return MealReference.reduction(meal, index: pair.offset, fraction: reduction.fraction) }
                if pieceUnit && pair.element.unitPieces == nil && itemCount(pair.element.presentation.note) == nil { return nil }
                return MealReference.side(meal, index: pair.offset, units: units, byPiece: individual)
            }
            if options.count == 1 && matches.count == 1 && !askFirst {
                if usual, editing == nil { customaryOptions.append(options[0]); continue }
                return .reuse(options[0])
            }
            if options.isEmpty && !definite { return .estimate }
            return .clarify(options)
        }
        if reduction != nil { return .estimate }
        if !customaryOptions.isEmpty { return customary(customaryOptions) }
        return definite ? .clarify(recent(candidates)) : .estimate
    }

    // "The usual" is about the pattern, "one more" is about the latest.
    // Pick a real representative serving, so a one-off large meal cannot turn
    // into the new default. Never invent a mean recipe or mix unrelated meals.
    private static func customary(_ choices: [MealReference]) -> Self {
        let window = choices.prefix(12)
        let groups = Dictionary(grouping: window) { foldedMealText($0.name) }
        if let group = groups.values.first(where: { $0.count >= 3 && $0.count * 2 > window.count }) {
            let amount: (MealReference) -> Double = { $0.grams ?? $0.known?.calories?.amount ?? 0 }
            let target = group.map(amount).sorted()[(group.count - 1) / 2]
            if let match = group.first(where: { amount($0) == target }) { return .reuse(match) }
        }
        var seen = Set<String>()
        return .clarify(Array(window.filter { seen.insert($0.label).inserted }.prefix(4)))
    }

    static func recent(_ entries: [MealEntry]) -> [MealReference] {
        var seen = Set<String>()
        return entries.prefix(20).compactMap { meal in
            guard seen.count < 3, seen.insert(foldedMealText(meal.displayTitle)).inserted else { return nil }
            return MealReference.whole(meal)
        }
    }

    private static func choices(_ meal: MealEntry, units: Double) -> [MealReference] {
        let items = (meal.nutrients.ingredients ?? []).indices.prefix(12).compactMap { MealReference.side(meal, index: $0, units: units) }
        return [MealReference.whole(meal, units: units)].compactMap { $0 } + items
    }

    // A dish name may include an ingredient whose individual weight is
    // unknown. "Whole milk yogurt" can supply yogurt but not a glass of milk.
    private static let dishes: Set<String> = [
        "juice", "milk", "flour", "sauce", "cake", "butter", "oil", "broth", "syrup",
        "soup", "salad", "bowl", "wrap", "sandwich", "burger", "pizza", "burrito", "taco",
        "toast", "bar", "smoothie", "shake", "noodle", "cookie", "bread", "yogurt", "yoghurt",
        "pudding", "cracker", "spread", "muffin", "pancake", "stew", "pie", "salsa",
        "rice", "pasta", "curry", "dressing", "quesadilla", "casserole", "parfait", "lasagna",
        "stock", "seasoning", "starch", "powder", "vinegar", "extract", "zest", "salt", "paste",
        "cereal", "granola", "chip", "crisp", "fries", "roll", "sub", "sushi", "ring", "dip",
        "mustard", "marmalade", "jam", "soda", "ketchup", "chocolate", "cream", "cheese", "lettuce"
    ]

    private static let dairyButterWords: Set<String> = [
        "butter", "dairy", "regular", "salted", "unsalted", "lightly", "sweet", "cream", "whipped",
        "soft", "softened", "melted", "cold", "clarified", "brown", "browned", "garlic", "herb",
        "cultured", "grass", "fed", "european", "style", "stick", "pat", "organic"
    ]

    private static func words(_ text: String) -> Set<String> {
        Set(foldedMealText(text).split(separator: " ").map { value in
            let word = String(value)
            if word.hasSuffix("berries") || word.hasSuffix("cherries") || word == "patties" {
                return String(word.dropLast(3)) + "y"
            }
            switch word {
            case "tomatoes", "potatoes", "mangoes", "avocadoes": return String(word.dropLast(2))
            case "leaves": return "leaf"
            case "loaves": return "loaf"
            default: break
            }
            if ["fries", "rice", "hummus", "couscous", "asparagus"].contains(word) { return word }
            if word.hasSuffix("ches") || word.hasSuffix("shes") { return String(word.dropLast(2)) }
            return word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
        })
    }

    fileprivate static func batchCount(_ meal: MealEntry) -> Double {
        guard let yield = meal.nutrients.details?.batch?.count, (2...40).contains(yield) else { return 1 }
        return max(1, Double(yield) * (meal.portion?.scale ?? 1))
    }

    fileprivate static func itemCount(_ label: String) -> Int? {
        guard let match = label.firstMatch(of: #/(?i)^(\d{1,2})\s+(?:(?:small|medium|large|chicken) )?(?:tacos?|slices?|pieces?|scoops?|eggs?|cookies?|sandwich(?:es)?|burgers?|nuggets?|wings?|rolls?|apples?|bananas?|dumplings?|pancakes?|meatballs?)\b/#),
              let count = Int(match.1), (1...40).contains(count) else { return nil }
        return count
    }

    fileprivate static func servingCount(_ meal: MealEntry) -> Double {
        if meal.nutrients.details?.batch != nil { return batchCount(meal) }
        let size = meal.nutrients.details?.servingSize ?? ""
        if let pieces = itemCount(size) { return Double(pieces) }
        if let match = size.firstMatch(of: #/^(\d+)\s+(?:bowls|plates|servings|portions)\b/#),
           let count = Double(match.1), (2...40).contains(count) { return count }
        return 1
    }
}

private extension Character {
    var isEmojiFood: Bool {
        unicodeScalars.contains { $0.properties.isEmojiPresentation }
    }
}

extension FoodNutrients {
    private static let amounts: [WritableKeyPath<FoodNutrients, NutrientAmount?>] = [
        \.calories, \.proteins, \.carbohydrates, \.fats, \.fiber, \.sodium
    ]

    var edibleWeight: Double? {
        guard let rows = ingredients, !rows.isEmpty else { return nil }
        let grams = rows.compactMap { $0.presentation.grams }
        return grams.count == rows.count ? grams.reduce(0, +) : nil
    }

    func multiplied(by factor: Double) -> Self {
        guard factor != 1 else { return self }
        var copy = self
        for path in Self.amounts { copy[keyPath: path]?.amount *= factor }
        copy.ingredients = ingredients?.map { row in
            var result = row
            result.grams = row.presentation.grams.map { $0 * factor }
            result.unitGrams = nil
            result.unitPieces = nil
            result.unitNutrition = nil
            result.description = nil
            return result
        }
        copy.refreshServing()
        return copy
    }

    private mutating func refreshServing() {
        var info = details ?? MealDetails()
        info.summary = nil
        info.summaryText = nil
        info.editClues = nil
        info.batch = nil
        info.servingSize = edibleWeight.map { $0.formatted(.number.precision(.fractionLength(0...1))) + " g" }
        details = info
    }

    func adding(_ increment: FoodNutrients, reference: MealReference) -> Self? {
        guard increment.isUsableEstimate, isUsableEstimate, reference.units > 0 else { return nil }
        var total = self
        for path in Self.amounts {
            guard var base = self[keyPath: path], let addition = increment[keyPath: path] else {
                total[keyPath: path] = nil
                continue
            }
            if reference.removing {
                // Independent estimates and rounded labels can differ slightly.
                // Never consume the rest of the meal or produce a negative value.
                if path == \.calories && addition.amount >= base.amount { return nil }
                base.amount = max(0, base.amount - addition.amount)
            } else {
                base.amount += addition.amount
            }
            base.marginOfErrorPercent = max(base.marginOfErrorPercent ?? 0, addition.marginOfErrorPercent ?? 0)
            total[keyPath: path] = base
        }
        if reference.removing {
            guard var rows = ingredients, let index = reference.index, rows.indices.contains(index),
                  rows.count > 1, rows[index].presentation.name == reference.name,
                  let mass = rows[index].presentation.grams, let removed = reference.grams,
                  removed > 0, removed <= mass else { return nil }
            if removed == mass {
                rows.remove(at: index)
                if foldedMealText(name ?? "").contains(foldedMealText(reference.name)) {
                    total.name = rows.prefix(2).map { $0.presentation.name }.joined(separator: " & ")
                }
            } else {
                var remainder = increment.multiplied(by: (mass - removed) / removed)
                remainder.ingredients = nil
                remainder.details = nil
                rows[index].grams = mass - removed
                rows[index].description = nil
                rows[index].unitPieces = nil
                rows[index].unitGrams = mass - removed
                rows[index].unitNutrition = remainder
            }
            total.ingredients = rows
        } else if var rows = ingredients {
            if let index = reference.index, !rows.indices.contains(index) { return nil }
            for i in rows.indices where reference.index == nil || i == reference.index {
                let item = rows[i].presentation
                let extra: Double?
                if let index = reference.index {
                    guard rows.indices.contains(index), item.name == reference.name else { return nil }
                    extra = reference.grams
                    rows[i].unitPieces = reference.pieces
                    var unit = increment.multiplied(by: 1 / reference.servingFraction)
                    unit.ingredients = nil
                    unit.details = nil
                    rows[i].unitNutrition = unit
                } else {
                    extra = increment.ingredients.flatMap { $0.indices.contains(i) ? $0[i].presentation.grams : nil }
                }
                if let mass = item.grams, let extra {
                    let single = rows[i].unitGrams ?? extra / reference.servingFraction
                    rows[i].unitGrams = single
                    rows[i].grams = mass + extra
                }
                rows[i].description = item.note.contains(where: { $0.isNumber }) ? nil : item.note
            }
            total.ingredients = rows
        }
        total.refreshServing()
        var sources = total.details?.sources ?? []
        for source in increment.details?.sources ?? [] where !sources.contains(where: { $0.id == source.id }) {
            sources.append(source)
        }
        total.details?.sources = sources
        return total.isUsableEstimate ? total : nil
    }
}
