import SwiftUI

extension MealConfidenceCheck {
    // Offer details a diner can actually know. Never infer a quantity or apply a
    // permanent preference from the server's uncertainty about one photograph.
    var quickEdits: [String] {
        guard status == .pending else { return [] }
        switch ingredient {
        case "cooking oil or butter", "oil, butter, or cream":
            return [String(localized: "No oil or butter"), String(localized: "With oil"), String(localized: "With butter")]
        case "mayo or creamy dressing":
            return [String(localized: "No mayo"), CookingHabit.noDressing.name]
        case "extra cheese or sauce":
            return [String(localized: "Extra cheese"), String(localized: "Extra sauce"), String(localized: "No sauce")]
        case "hidden oil or sauce":
            return [CookingHabit.noOil.name, String(localized: "No sauce")]
        default:
            return []
        }
    }

    // Both oil and butter can be present. "Neither" cannot coexist with either.
    func conflicts(with choice: String) -> [String] {
        let choices = quickEdits
        guard let match = choices.first(where: { $0.localizedCaseInsensitiveCompare(choice) == .orderedSame }) else { return [] }
        switch ingredient {
        case "cooking oil or butter", "oil, butter, or cream":
            return match == choices.first ? Array(choices.dropFirst()) : Array(choices.prefix(1))
        case "extra cheese or sauce":
            return choices.dropFirst().filter { $0 != match && match != choices.first }
        default:
            return []
        }
    }
}
