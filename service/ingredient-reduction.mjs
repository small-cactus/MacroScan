// The full ingredient weight and the fraction removed are independent.
// Match a whole, separately listed food before applying its USDA rate.
// A serving of butter chicken doesn't tell us how much butter it contains.
import foods from "./sr.json" with { type: "json" };

const rows = new Map(foods.map(f => [f[0], f]));
export function foodRecord(id) {
  return rows.get(id);
}

const kinds = [
  [171413, "oil", "olive oil", "extra virgin olive oil"],
  [172336, "oil", "canola oil"],
  [171016, "oil", "sesame oil"],
  [173573, "oil", "avocado oil"],
  [172370, "oil", "vegetable oil", "cooking oil", "oil"],
  [173410, "butter", "salted butter", "butter"],
  [173430, "butter", "unsalted butter"],
  [172470, "peanut butter", "peanut butter", "smooth peanut butter", "unsalted smooth peanut butter"],
  [168588, "almond butter", "almond butter"],
  [171009, "mayonnaise", "mayonnaise", "mayo", "regular mayo", "regular mayonnaise"],
  [171257, "sour cream", "sour cream"],
  [173592, "dressing", "ranch", "ranch dressing"],
  [169055, "dressing", "caesar dressing"],
  [171019, "dressing", "italian dressing"],
  [173414, "cheese", "cheddar", "cheddar cheese", "shredded cheddar", "shredded cheddar cheese"],
  [171705, "avocado", "avocado", "sliced avocado", "raw avocado", "diced avocado"],
  [169640, "honey", "honey"],
  [169655, "sugar", "sugar", "white sugar", "granulated sugar"],
  [169661, "syrup", "maple syrup"],
  [168556, "ketchup", "ketchup", "catsup"],
  [174523, "barbecue sauce", "barbecue sauce", "bbq sauce"],
];
const named = new Map();
const generic = new Set();
for (const [id, group, ...names] of kinds) {
  generic.add(group);
  for (const name of names) named.set(name, { id, group });
}

function reduction(text) {
  const s = text.trim().toLowerCase().replaceAll("’", "'").replace(/[.!]+$/, "").replace(/\s+/g, " ");
  const half = /^(?:i )?(?:(?:used|left)(?: only| just)?|(?:only|just) (?:used|left)|had|ate) half (?:of )?(?:(?:the|my) )?([a-z ]+)$/.exec(s);
  if (half) return { item: half[1], fraction: 0.5 };
  const full = /^(?:i (?:skipped|left|left off|had it without|did(?:n't| not) (?:eat|use|add))|no|remove|without) (?:(?:the|my) )?([a-z ]+)$/.exec(s);
  if (full) return { item: full[1], fraction: 1 };
}

// In an English suggestion, an unsupported removal should not be offered.
// In free text it is still a user instruction and goes through normal editing.
export function listedReduction(text, prior) {
  if (prior.language !== "en") return;
  const cut = reduction(text);
  if (!cut) return;
  const query = named.get(cut.item);
  const group = generic.has(cut.item) && cut.item;
  if (!group && !query) return;
  const matches = prior.ingredients.flatMap((name, index) => {
    const food = named.get(name.trim().toLowerCase().replace(/[- ]+/g, " "));
    if (!food || !(group ? group === food.group : query?.id === food.id)) return [];
    return [{ index, row: foodRecord(food.id) }];
  });
  if (matches.length !== 1) return { unsupported: true };
  const { index, row } = matches[0];
  const grams = prior.ingredientGrams?.[index];
  if (!Number.isFinite(grams) || grams <= 0) return { index };
  const removed = grams * cut.fraction;
  return { index, row, removed, calories: Math.round(removed * row[2] / 100) };
}
