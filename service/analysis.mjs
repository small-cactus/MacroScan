import served from "./as-served.json" with { type: "json" };
import foods from "./sr.json" with { type: "json" };
import index from "./terms.json" with { type: "json" };
import { riceInOil, validContext } from "./meal-context.mjs";
import { estimate } from "./estimator.mjs";
import { defaultProfile } from "./profile.mjs";
import { portionTool, scalePortions } from "./portions.mjs";
const metrics = ["calories", "proteins", "carbohydrates", "fats", "fiber", "sodium"];
const directions = {
  all: "Estimate the intended meal once.",
  include: "Only analyze food still visible. Ignore flat charcoal masked areas. Do not infer anything behind the mask.",
  exclude:
    "Omit items covered by flat charcoal masks. Count only remaining visible foods. Do not reconstruct anything hidden.",
  "exclude+include":
    "The phone already masked everything outside the selection and removed exclusions. Count only visible food, ignoring solid charcoal areas. Do not infer any hidden food.",
};
const words = (s) =>
  s
    .toLowerCase()
    .replace(/[^a-z0-9 ]/g, " ")
    .split(/ +/)
    .filter(Boolean)
    .map((w) => {
      if (w === "potatoes" || w === "tomatoes") return w.slice(0, -2);
      if (w.endsWith("berries")) return w.slice(0, -3) + "y";
      return w.replace(/s$/, "");
    });
const stopWords = new Set(["fresh", "organic", "unsweetened", "medium", "large", "small", "of", "and", "with", "in", "on", "the", "a", "plain"]);
const prepFallback =
  /\b(?:seared|pan-seared|pan-fried|sauteed|sautéed|stir-fried|roasted|grilled|baked|broiled|steamed|boiled|poached|braised|smoked|shredded|grated|diced|sliced|chopped|minced|crumbled|cubed|mashed|whipped|skinless|boneless|cooked|prepared|whole|mixed|toasted|lightly|seasoned)\b/g;
const byproduct = /\b(?:rendered fat|drippings?|liquid from|cooking liquid|separable fat(?: only)?|clarified butter|ghee)\b/;
const processedForm = /\b(?:nuggets?|deli|rolls?|luncheon|meatless|prepackaged|crumbs?|with added solution|breaded|jerky|bars?|spread|brined)\b/;
const cookedDefault =
  /\b(?:rice|pasta|spaghetti|noodles?|quinoa|couscous|oats?|oatmeal|barley|farro|bulgur|beans?|lentils?|chickpeas?|peas?|chicken|turkey|beef|pork|lamb|veal|duck|steaks?|fish|salmon|tuna|cod|tilapia|trout|grouper|shrimp|scallops?|lobster|crab|sausages?|bacon|ham|eggs?|potato(?:es)?|yams?|edamame|brussels|asparagus|eggplant|squash|mushrooms?|bok choy)\b/;

// Match the entire phrase before stemming. The word "cheeseburger" also
// occurs in an uncooked pasta mix, and "coleslaw" in a bottle of dressing.
// Keep modifiers and quantities intact for narrower lookups or a safe miss.
const asServed = new Map();
{
  const records = new Map(served.records.map((row) => [row[0], row]));
  for (const [phrases, ids] of served.queries) {
    const choices = ids.map((id) => records.get(id));
    for (const phrase of phrases) asServed.set(phrase, choices);
  }
}

function lookup(name) {
  const phrase = name.toLowerCase().trim();
  const choices = asServed.get(phrase.replace(/\s+/g, " "));
  return choices ? choices.slice() : lookupSR(name);
}

// Fast can automatically adopt an exact title. Limit the supplemental
// FNDDS index to explicitly supported preparations with an exact ID.
function lookupSR(name) {
  const origLower = name.toLowerCase().trim().replace(/\bsoy milk\b/g, "soymilk");
  if (riceInOil(origLower)) return asServed.get(origLower).slice();
  let normalized = origLower
    .replace(/^(?:milk powder|powdered milk)$/, "milk dry")
    .replace(/^([12])\s*(?:%|percent) milk$/, "milk fluid $1 milkfat")
    .replace(/^(?:low[- ]?fat milk|milk low[- ]?fat)$/, "milk lowfat fluid milkfat")
    .replace(/^(?:skimmed|nonfat|fat[- ]?free) milk$/, "milk nonfat fluid")
    .replace(/^(?:uncooked|dried) pasta$/, "dry pasta")
    .replace(/^dry ((?:white |brown )?rice)$/, "raw $1")
    .replace(/^bread ?crumbs?$/, "bread crumbs dry")
    .replace(/^(?:plain |black |hot )?(coffee|tea)$/, "$1 brewed")
    .replace(/^white sugar$/, "granulated sugar")
    .replace(/\btoast\b/g, "bread toasted")
    .replace(/\bburger\b/g, "hamburger")
    .replace(/\begg whites?\b/g, "egg white")
    .replace(/\bbrussels sprouts?\b/g, "brussels sprout")
    .replace(/\bbok choy\b/g, "cabbage chinese pak choi")
    .replace(/\bvinaigrette\b/g, "salad dressing oil vinegar")
    .replace(/\bparmesan\b/g, "cheese parmesan")
    .replace(/\bfeta\b/g, "cheese feta")
    .replace(/\bcheddar\b/g, "cheese cheddar")
    .replace(/\bmozzarella\b/g, "cheese mozzarella");
  if (/\bhot[ -]?dogs?\b/.test(normalized)) {
    const sides = /\b(buns?|rolls?|relish)\b/.test(normalized);
    const roll = /\bwheat\b/.test(normalized) ? "hot dog" : "hotdog";
    const side = /\brelish\b/.test(normalized) ? "hot dog relish" : roll + " roll";
    if (sides && /\b(?:with|on|and)\b/.test(normalized)) {
      const meat = normalized.split(/\bhot[ -]?dogs?\b/)[0] + "frankfurter";
      return [...findMatches(meat, origLower).slice(0, 2), ...findMatches(side, origLower).slice(0, 2)];
    }
    normalized = sides ? side : normalized.replace(/\bhot[ -]?dogs?\b/g, "frankfurter");
  }
  if (/\boatmeal\b/.test(normalized)) {
    const modifiers =
      /\b(?:oatmeal|rolled|instant|regular|plain|organic|unsweetened|cooked|dry|raw|uncooked|hot|with|in|water)\b/g;
    if (!/[a-z]/.test(normalized.replace(modifiers, ""))) {
      normalized = /\b(dry|raw|uncooked)\b/.test(normalized) ? "cereals oats dry" : "cereals oats cooked";
    }
  }
  if (/\byogurt\b/.test(normalized)) normalized = normalized.replace(/\bunsweetened\b/g, "plain");
  if (/\bsalmon\b/.test(normalized)) normalized = normalized.replace(/\b(?:grilled|broiled|baked|seared|pan-seared)\b/g, "dry heat");
  if (/\bpotato(es)?\b/.test(normalized)) normalized = normalized.replace(/\broasted\b/g, "baked");
  if (/\begg white\b/.test(normalized)) normalized = normalized.replace(/\b(?:scrambled|fried)\b/g, "cooked");
  const candidates = [normalized];
  // A common fruit group has no single USDA entry. Offer actual fruits
  // instead of letting the stem "berry" match only processed snacks.
  if (/^(?:(?:fresh|raw) )?(?:mixed )?berries$/.test(normalized)) {
    return ["strawberries", "blueberries", "raspberries", "blackberries"]
      .map((fruit) => findMatches(fruit + " raw")[0]).filter(Boolean);
  }
  if (/\bplain\b/.test(normalized)) candidates.push(normalized.replace(/\bplain\b/g, " ").replace(/\s+/g, " ").trim());
  if (/\broasted\b/.test(normalized)) candidates.push(normalized.replace(/\broasted\b/g, "baked"));
  const stripped = normalized.replace(prepFallback, " ").replace(/\s+/g, " ").trim();
  if (stripped && stripped !== normalized) candidates.push(stripped);
  if (/\bcooked\b/.test(normalized)) {
    const bare = normalized.replace(/\bcooked\b/g, " ").replace(/\s+/g, " ").trim();
    if (bare) candidates.push(bare);
  }
  const seen = new Set();
  for (const cand of candidates) {
    if (!cand || seen.has(cand) || !/[a-z]/.test(cand)) continue;
    seen.add(cand);
    const matches = findMatches(cand, origLower);
    if (matches.length) return matches;
  }
  return [];
}
// Compute preparation intent once per lookup. Never cache queries or scan data.
// Only fixed USDA catalog rows can enter the lazy feature cache below.
function lookupIntent(name) {
  return {
    tokens: new Set(words(name).filter((word) => !stopWords.has(word))),
    raw: /\b(?:raw|uncooked|dry|dried|dehydrated|powder)\b/.test(name),
    dried: /\b(?:dried|dehydrated|powder|flakes|freeze-dried)\b/.test(name),
    byproduct: byproduct.test(name) || /\b(?:fat|grease|liquid|clarified)\b/.test(name),
    processed: processedForm.test(name) || /\b(?:sliced|cold cuts|burger|hamburger|breadcrumbs?)\b/.test(name),
    drink: /^(?:(?:black|plain|hot|brewed) )?(?:coffee|tea)$/.test(name),
    staple: name.match(/^(?:plain |fresh |organic )?(milk|cheese|bread|beans|bacon)$/)?.[1],
    name,
    cured: /\b(?:cured|ham|bacon|salami|sausage)\b/.test(name),
    cooked: cookedDefault.test(name) ||
      /\b(?:cooked|roasted|baked|broiled|grilled|boiled|steamed|fried|scrambled|poached|braised|sauteed|sautéed|seared|stir-fried|toasted)\b/.test(name),
    fried: /\b(?:fried|breaded|battered|crispy|tempura)\b/.test(name),
    skin: /\bskin\b/.test(name) && !/\bskinless\b/.test(name),
    spray: /\b(?:spray|pam)\b/.test(name),
    light: /\b(?:light|lite|low[- ]?fat|reduced[- ]?fat|fat[- ]?free|nonfat|skim|diet|sugar[- ]?free)\b/.test(name),
    baby: /\b(?:baby|infant|toddler)\b/.test(name),
    restaurant: /\b(?:fast food|mcdonald|burger king|wendy|kfc|taco bell|subway|pizza hut|domino|popeyes|arby|chick-fil-a|restaurant|applebee|olive garden|chili|denny|cracker barrel)\b/.test(name),
    leaf: /\b(?:leaf|leaves|green|greens|top|tops|lettuce|spinach|kale|cabbage|arugula|chard|basil|mint|cilantro|parsley)\b/.test(name),
    canned: /\b(?:canned|jarred|bottled)\b/.test(name),
    frozen: /\bfrozen\b/.test(name),
    sweet: /\b(?:sweetened|syrup|candied|glazed|frosted|chocolate|honey|sugar)\b/.test(name),
    derived: /\b(?:juice|drink|beverage|nectar|smoothie|soup|broth|stock|sauce|gravy|dressing|dip|spread|oil|fat|flour|meal|starch|bran|germ|powder|mix|chips?|crackers?|bread|cake|pie|cookie|muffin|cereal|links?|sausage|pork|beef|chicken|turkey)\b/.test(name),
    sauce: /\b(?:dressing|sauce|gravy|dip|vinaigrette|mix|mayo|ketchup|mustard|salsa|pesto|hummus|guacamole)\b/.test(name),
    florida: /\bflorida\b/.test(name),
    avocado: /\bavocado\b/.test(name),
    salmon: /\bsalmon\b/.test(name),
    ground: /\bground\b/.test(name) && !/\b(?:70|75|80|85|90|93|95)%/.test(name),
    tofu: /\btofu\b/.test(name),
  };
}

const catalog = new WeakMap();
function catalogFeatures(row) {
  const cached = catalog.get(row);
  if (cached) return cached;
  const title = row[1].toLowerCase();
  const parts = title.split(/,\s*/);
  const raw = /\b(?:raw|uncooked|dry|unprepared)\b/.test(title);
  const cooked = /\b(?:cooked|roasted|baked|broiled|grilled|boiled|steamed|fried|scrambled|poached|braised|simmered|prepared|dry heat|moist heat|stewed)\b/.test(title);
  let base = 0, skin = 0, ground = 0;
  if (/\ball commercial varieties\b/.test(title)) base += 15;
  if (/\bregular\b/.test(title)) base += 4;
  if (cooked && /\bwithout salt\b/.test(title)) base += 3;
  if (cooked && /\bdrained\b/.test(title)) base += 2;
  if (/\bskin\b/.test(title) && !/\b(?:with|in|meat and) skin\b/.test(title)) skin -= 95;
  if (/\bmeat and skin\b/.test(title)) skin -= 12;
  if (/\bmeat only\b/.test(title)) skin += 14;
  if (/\b85%\s*lean\b/.test(title)) ground = 12;
  else if (/\b80%\s*lean\b/.test(title)) ground = 8;
  else if (/\b70%\s*lean\b/.test(title)) ground = -14;
  const features = {
    base, raw, cooked, skin, ground,
    head: words(parts[0]),
    plain: parts.length === 2 ? parts[1] : null,
    detail: parts[1] ? words(parts[1]) : [],
    complexity: Math.min(18, parts.length * 1.2),
    incomplete: row.slice(2, 6).some((v) => v == null),
    baby: /\b(?:babyfood|infant formula|toddler)\b/.test(title),
    restaurant: /^(?:fast foods|restaurant|mcdonald|burger king|wendy|kfc|taco bell|subway|popeyes|arby|little caesars|domino|pizza hut|papa john|denny|olive garden|applebee|chili|cracker barrel|t\.g\.i\.)/.test(title),
    leaf: /\b(?:leaves|leaf|tops)\b/.test(title),
    dried: /\b(?:dried|dehydrated|freeze-dried|powder|flakes)\b/.test(title),
    dryHeat: /\bdry[ -](?:heat|roast(?:ed)?)\b/.test(title),
    byproduct: byproduct.test(title),
    processed: processedForm.test(title.split(" (includes")[0]),
    brewed: /\b(?:coffee|tea), (?:black, )?brewed, prepared with (?:tap|distilled) water$/.test(title),
    // For generic terms, keep ordinary preparations in the four choices.
    // A common word buried in a different product is a poor reference.
    staple: /^(?:milk, (?:whole, \d|(?:reduced fat|lowfat|nonfat), fluid, \d)|cheese, (?:cheddar|swiss|mozzarella|monterey)|bread, (?:white|whole-wheat), commercially prepared|beans, [^,]+, mature seeds, cooked|pork, cured, bacon, cooked)\b/.test(title)
      ? (parts[0] === "pork" ? "bacon" : parts[0]) : null,
    restaurantDish: title.startsWith("restaurant,") ? parts[2] : null,
    cured: /\bcured\b/.test(title),
    fried: /\b(?:fried|breaded|battered)\b/.test(title),
    light: /\b(?:fat[- ]?free|nonfat|reduced[- ]?fat|low[- ]?fat|light|lite|imitation|substitute|diet|less sodium|low sodium)\b/.test(title),
    sweet: /\b(?:sweetened|in heavy syrup|in light syrup|candied|frosted|chocolate)\b/.test(title),
    canned: /\bcanned\b/.test(title),
    frozen: /\bfrozen\b/.test(title),
    derived: /\b(?:juice|soup|broth|flour|powder|starch|bran|germ|oil|separable fat|links?|sausage)\b/.test(title),
    sauce: /\b(?:dressing|sauce|gravy|dip|mix)\b/.test(title),
    florida: /\bflorida\b/.test(title),
    california: /\bcalifornia\b/.test(title),
    atlantic: /\batlantic\b/.test(title),
    firm: /\bfirm\b/.test(title),
    spray: /\b(?:spray|pam)\b/.test(title),
  };
  catalog.set(row, features);
  return features;
}

function scoreRow(f, q) {
  let score = f.base;
  if (!q.baby && f.baby) score -= 120;
  if (!q.restaurant && f.restaurant) score -= 80;
  if (!q.leaf && f.leaf) score -= 90;
  if (!q.skin) score += f.skin;
  if (!q.spray && f.spray) score -= 95;
  if (!q.dried && f.dried) score -= 80;
  if (q.staple && q.staple === f.staple) score += 65;
  if (q.drink && f.brewed) score += 40;
  if (!q.fried && f.fried) score -= 35;
  if (!q.light && f.light) score -= 45;
  if (!q.sweet && f.sweet) score -= 35;
  if (!q.canned && f.canned) score -= 18;
  if (!q.frozen && f.frozen) score -= 22;
  if (!q.derived && f.derived) score -= 55;
  if (!q.sauce && f.sauce) score -= 45;
  if (q.raw) {
    if (f.raw) score += 25;
    else if (f.cooked) score -= 25;
  } else if (q.cooked) {
    if (f.cooked && !f.raw) score += 28;
    if (f.raw && !f.cooked) score -= 32;
  } else if (f.raw) score += 8;
  for (const word of f.head) score += q.tokens.has(word) ? 20 : -8;
  for (const word of f.detail) if (q.tokens.has(word)) score += 10;
  if (f.florida && !q.florida) score -= 15;
  if (q.avocado && f.california) score += 8;
  if (q.salmon && f.atlantic) score += 6;
  if (q.ground) score += f.ground;
  if (q.tofu && f.firm) score += 8;
  score -= f.complexity;
  if (f.incomplete) score -= 20;
  return score;
}

// A short name can be ambiguous. Improve the first suggestion without
// discarding plausible alternatives that the image may disambiguate.
function preparationScore(f, q, score) {
  if (!q.byproduct && f.byproduct) score -= 95;
  if (!q.processed && f.processed) score -= 60;
  if (!q.cured && f.cured) score -= 35;
  if (!f.restaurant && q.name === f.plain) score += 12;
  if (!q.restaurant && f.restaurantDish === q.name) score += 80;
  // Dry heat is cooking. It is not a raw weight or a dehydrated food.
  if (!q.raw && q.cooked && f.dryHeat) score += 28;
  return score;
}

function findMatches(name, origLower = name.toLowerCase()) {
  const query = [...new Set(words(name).filter((w) => !stopWords.has(w)).slice(0, 7))];
  if (!query.length) return [];
  const sets = query.map((w) => (Object.hasOwn(index, w) ? index[w] : [])).sort((a, b) => a.length - b.length);
  if (!sets[0].length) return [];
  const other = sets.slice(1).map((rows) => new Set(rows));
  const candidates = [];
  for (const i of sets[0]) {
    if (other.every((set) => set.has(i))) candidates.push(foods[i]);
  }
  if (candidates.length <= 1) return candidates;
  // Keep just the four results the model can see. Preserve catalog order on ties.
  const intent = lookupIntent(origLower);
  const best = [], scores = [];
  for (const row of candidates) {
    const score = scoreRow(catalogFeatures(row), intent);
    if (scores.length === 4 && score <= scores[3]) continue;
    let position = Math.min(3, scores.length);
    while (position > 0 && score > scores[position - 1]) {
      scores[position] = scores[position - 1];
      best[position] = best[position - 1];
      position--;
    }
    scores[position] = score;
    best[position] = row;
  }
  let first = 0;
  for (let i = 0; i < best.length; i++) {
    scores[i] = preparationScore(catalogFeatures(best[i]), intent, scores[i]);
    if (scores[i] > scores[first]) first = i;
  }
  if (first) best.unshift(...best.splice(first, 1));
  return best;
}
function validTiles(tiles, image, mode) {
  if (tiles === undefined) return true;
  if (!image || mode === "fast" || !Array.isArray(tiles) || tiles.length !== 4) return false;
  let total = image.length;
  return tiles.every(
    (v) => typeof v === "string" && (total += v.length) <= 355e4 && /^\/9j\/[A-Za-z0-9+/]+=*$/.test(v),
  );
}
function validate(input) {
  if (!input || typeof input !== "object") return false;
  const { image = "", description = "", mode, selection = "all", barcode = "", hint = "" } = input;
  return (
    ["fast", "accurate", "search"].includes(mode) &&
    Object.hasOwn(directions, selection) &&
    [image, description, barcode, hint, selection].every((s) => typeof s === "string") &&
    validContext(input) && (input.useSavedPortion || image.length > 0 || description.trim().length > 0) &&
    (!image || (image.length <= 36e5 && /^\/9j\/[A-Za-z0-9+/]+=*$/.test(image))) &&
    validTiles(input.tiles, image, mode) &&
    (selection === "all" || !!image) &&
    (!barcode || /^\d{8,14}$/.test(barcode)) &&
    description.length <= 800 &&
    hint.length <= 400
  );
}
function formatResult(data, refs, mode, model) {
  if (data.found === false) return { food: null, model };
  if (
    data.found !== true ||
    !data.name?.trim() ||
    !data.serving?.trim() ||
    !Number.isFinite(data.uncertainty) ||
    data.uncertainty < 0 ||
    data.uncertainty > 100 ||
    metrics.some((k) => !Number.isFinite(data[k]) || data[k] < 0 || data[k] > (k === "sodium" ? 1e5 : 3e4))
  )
    throw new Error("invalid_result");
  const sources = [...new Set(data.references)].filter((id) => refs.has(id)).map((id) => refs.get(id));
  const details = {
    summary: data.summary,
    servingSize: data.serving,
    prepTime: data.prepTime,
    sources,
  };
  const food = {
    name: data.name,
    class: data.category,
    type: data.type,
    details,
    ingredients: data.ingredients,
    ...Object.fromEntries(metrics.map((k) => [k, { amount: data[k], marginOfErrorPercent: data.uncertainty }])),
  };
  return { food, details, model, _scanType: mode === "search" ? "search" : "regular" };
}
// Open Food Facts uses the _100g suffix for both mass and volume. A serving
// of ice cream can be in grams even when the carton is sold by volume.
function usesVolume(product, serving) {
  const unit = String(product.serving_quantity_unit ?? "").trim().toLowerCase();
  if (unit === "ml" || unit === "g") return unit === "ml";
  if (/\d\s*(?:k?g|grams?)\b/i.test(serving)) return false;
  if (/\d\s*(?:[mcd]?l|millilit(?:er|re)s?|fl\.?\s*oz)\b/i.test(serving)) return true;
  return String(product.product_quantity_unit ?? "").trim().toLowerCase() === "ml";
}

// A catalog can repeat the kJ figure in its kcal field. Convert only a
// near-duplicate with a large discrepancy and matching macros.
// Ordinary differences, explicit zero, missing fields and foods with alcohol
// or sugar alcohols are not evidence of a unit mix-up.
function caloriesFromDuplicateKJ(n) {
  const kcal = n["energy-kcal_100g"], kj = n["energy-kj_100g"];
  const valid = (v, limit) => Number.isFinite(v) && v >= 0 && v <= limit;
  // 100 g of fat is about 3,766 kJ. Larger figures need another source.
  if (!Number.isFinite(kcal) || kcal <= 0 || !valid(kj, 3766) || kj <= 0 ||
      Math.abs(kcal - kj) > kj * 0.01 || !Number.isFinite(n.energy_100g) || Math.abs(n.energy_100g - kj) > 1 ||
      n["energy-kcal_unit"] !== "kcal" || !["kJ", "kj"].includes(n["energy-kj_unit"]) ||
      !["kJ", "kj"].includes(n.energy_unit)) return;

  const p = n.proteins_100g, c = n.carbohydrates_100g, f = n.fat_100g;
  if (![p, c, f].every(v => valid(v, 100)) || p + c + f > 105) return;
  const sugars = n.sugars_100g, saturated = n["saturated-fat_100g"];
  const optional = (v, limit) => v == null || valid(v, limit);
  if (!optional(n.salt_100g, 100) || !optional(sugars, c + 1) || !optional(saturated, f + 1) || !optional(n.fiber_100g, 100) ||
      ![n.alcohol_100g, n.polyols_100g, n["organic-acids_100g"]].every(v => optional(v, 0))) return;

  // Repeated nonzero values across unrelated fields can indicate a bad import.
  const values = [p, c, f, sugars, saturated, n.fiber_100g, n.salt_100g];
  if (values.some(v => v > 0 && values.filter(x => x === v).length >= 4)) return;
  const converted = kj / 4.184;
  const macros = 4 * (p + c) + 9 * f;
  if (Math.abs(macros - converted) <= Math.max(8, converted * 0.06) &&
      Math.abs(kcal - converted) > Math.max(60, converted * 0.3) &&
      Math.abs(kcal - macros) >= 50) return converted;
}

async function packaged(barcode, fetcher) {
  const url =
    "https://world.openfoodfacts.org/api/v2/product/" +
    barcode +
    ".json?fields=product_name,brands,nutriments,serving_size,serving_quantity_unit,product_quantity_unit";
  try {
    const response = await fetcher(url, {
      redirect: "manual",
      headers: { "User-Agent": "MealAnalyzer/1.0" },
      signal: AbortSignal.timeout(3500),
    });
    if (!response.ok) return;
    const { product } = await response.json();
    if (!product?.nutriments || !product.product_name) return;
    const n = product.nutriments;
    const converted = caloriesFromDuplicateKJ(n);
    const serving = typeof product.serving_size === "string" ? product.serving_size.trim().slice(0, 120) : undefined;
    const rate = usesVolume(product, serving) ? "per100ml" : "per100g";
    return {
      id: 0,
      brand: typeof product.brands === "string" ? product.brands.slice(0, 64) : undefined,
      name: String(product.product_name).slice(0, 125),
      serving,
      ...(converted !== undefined && { estimatedKcal: true }),
      [rate]: ["energy-kcal", "proteins", "carbohydrates", "fat", "fiber", "sodium"].map((k) => {
        if (k === "energy-kcal" && converted !== undefined) return converted;
        const v = n[k + "_100g"];
        return Number.isFinite(v) && v >= 0 ? v * (k === "sodium" ? 1e3 : 1) : null;
      }),
    };
  } catch {
    return;
  }
}

export { validate, lookup, packaged };
export function analyze(input, key, fetcher = fetch, profile = defaultProfile, images, progress, signal, includeDepthDebug = false, onTrace) {
  const config = { ...profile, prompts: profile.prompts ?? defaultProfile.prompts };
  return estimate(
    input,
    key,
    fetcher,
    config,
    {
      validate, directions,
      lookup: input?.mode === "fast" ? lookupSR : lookup,
      packaged, portionTool, scalePortions, formatResult,
    },
    images,
    progress,
    signal,
    includeDepthDebug,
    onTrace,
  );
}
