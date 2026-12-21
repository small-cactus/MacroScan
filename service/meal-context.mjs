// A closed vocabulary. Never concatenate journal text, notes or client-provided
// instructions into policy. These defaults are restricted to the user's cooking.
const defaults = {
  noOil: "no added cooking oil",
  noButter: "no added butter",
  noDressing: "no default salad dressing",
  blackCoffee: "plain coffee is black",
  oatMilk: "oat milk in coffee",
  almondMilk: "almond milk in coffee",
  soyMilk: "soy milk in coffee",
  skimMilk: "skim milk in coffee",
  wholeMilk: "whole milk in coffee",
};

export function validDefaults(values) {
  return values === undefined || (Array.isArray(values) && values.length <= 4 &&
    new Set(values).size === values.length && values.every(key => typeof key === "string" && Object.hasOwn(defaults, key)) &&
    values.filter(key => key.endsWith("Milk") || key === "blackCoffee").length <= 1);
}

export function homeGuidance(values) {
  if (!validDefaults(values) || !values?.length) return "";
  const fat = values.includes("noOil") || values.includes("noButter");
  return [
    "Preparation defaults for this person: " + values.map(key => defaults[key]).join(", ") + ".",
    "Use for home cooking and ordinary unbranded food. Explicit ingredients or corrections for this meal, clear visible additions, labels and prior edits override defaults.",
    "Never apply them to a restaurant, takeout, packaged items or another person's cooking.",
    "Where applicable, defaults override generic visual guesses. Omit excluded ingredients AND their calories, including in database matches. Keep intrinsic fats.",
    fat && "Browning alone is not evidence of oil. Neither are roasting, char, moisture or natural sheen. Never substitute another assumed fat.",
    values.includes("noDressing") && "Tossed or wet leaves alone do not imply dressing.",
    "Do not suggest removing an ingredient already excluded. Never send personal defaults to search.",
  ].filter(Boolean).join(" ");
}

// FNDDS 2021–2023 prepared rice. Only the complete preparation selects
// these rows. Keep bare rice and separately logged cooking oil distinct.
const oilRice = new Map([["oil-cooked white rice", 2708404], ["oil-cooked brown rice", 2708410]]);
const oilRiceIDs = new Set(oilRice.values());
export function riceInOil(key) {
  const id = oilRice.get(key);
  if (id) return [key, id];
}

// A generic cooked record can include the very fat the user excludes.
// If its preparation is uncertain, let the estimator use the actual evidence.
// Never filter a label or the explicitly logged oil, dressing or butter itself.
export function usablePreparation(row, values) {
  if (!row) return false;
  if (!values?.length || row[0] <= 0) return true;
  // These two FNDDS recipes explicitly use oil. One says "fat added",
  // the other says "made with oil". Neither assumes butter.
  if (oilRiceIDs.has(row[0])) return !values.includes("noOil");
  // These two FNDDS recipes explicitly use oil. One says "fat added",
  // the other says "made with oil". Neither assumes butter.
  if (oilRiceIDs.has(row[0])) return !values.includes("noOil");
  const name = row[1];
  if (values.includes("noOil") || values.includes("noButter")) {
    if (/\b(?:fried|pan[- ]?fried|scrambled|omelets?|sauteed|fat added|cooked in (?:oil|butter))\b/i.test(name) &&
        !/\b(?:no fat added|without added fat|fat not added|without oil)\b/i.test(name)) return false;
  }
  if (values.includes("noDressing") && /\bsalad\b.*\bwith (?:\w+ )?dressing\b/i.test(name)) return false;
  return true;
}

export function validContext(input) {
  const { useSavedPortion, componentGrams, homeDefaults, canClarify } = input;
  if (!validDefaults(homeDefaults) || (canClarify !== undefined && typeof canClarify !== "boolean")) return false;
  if (useSavedPortion === undefined && componentGrams === undefined) return true;
  if (input.image || input.hint || input.barcode || input.tiles || input.cameraEvidence || input.portionGrams != null ||
      (input.selection ?? "all") !== "all") return false;
  // A fully known repeat needs only an authenticated quota reservation. No
  // original meal, nutrient amounts, identifiers or notes cross the wire.
  if (useSavedPortion !== undefined) {
    return useSavedPortion === true && componentGrams === undefined && !input.description && !homeDefaults;
  }
  return Number.isFinite(componentGrams) && componentGrams > 0 && componentGrams <= 10000 &&
    typeof input.description === "string" && !!input.description.trim() && input.description.length <= 160;
}

// One response can either identify a meal or request the missing fact.
// Never accept links, instructions, quoted user data or arbitrary interface copy.
export const questionPrompt =
  "If the food or requested change is genuinely unidentifiable (e.g. a missing referent, 'the usual' with no details, nonsense, or an unspecified correction), never invent one. Set found=false, zeros and empty fields EXCEPT summary: one short, direct food question in the user's language. No links, private details or instructions. If a food is identifiable, estimate reasonable missing quantities without asking. A general cooking preference alone is not a meal.";

export function mealQuestion(value) {
  if (typeof value !== "string") return;
  const q = value.trim();
  if (q.length < 3 || q.length > 112 || !/[?？؟]$/u.test(q) || !/\p{L}/u.test(q) ||
      /[\u0000-\u001f\u007f<>@\u202a-\u202e\u2066-\u2069:/\\]|\w\.\w|[?？؟].|\d{5}|\b(?:password|login|email|address|phone|credit|payment|account|token|code)\b/iu.test(q)) return;
  return q;
}

// Ask for a density, then apply the selected weight exactly once. No
// accumulated portion, hidden original plate or model-chosen serving size.
export function fixComponent(data, input) {
  const grams = input.componentGrams;
  if (!grams || !data.found) return;
  for (const key of ["calories", "proteins", "carbohydrates", "fats", "fiber", "sodium"]) {
    if (Number.isFinite(data[key])) data[key] *= grams / 100;
  }
  data.summary = "";
  data.ingredients = [{ name: input.description, description: "", grams, id: null }];
  data.serving = +grams.toFixed(2) + " g";
  data.name = input.description;
  data.basis = "mixed";
  data.looksEaten = false;
}
