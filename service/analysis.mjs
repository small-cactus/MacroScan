import foods from "./sr.json" with { type: "json" };
import index from "./terms.json" with { type: "json" };
import { validContext } from "./meal-context.mjs";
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
const cookedDefault =
  /\b(?:rice|pasta|spaghetti|noodles?|quinoa|couscous|oats?|oatmeal|barley|farro|bulgur|beans?|lentils?|chickpeas?|peas?|chicken|turkey|beef|pork|lamb|veal|duck|fish|salmon|tuna|cod|tilapia|shrimp|scallops?|lobster|crab|sausages?|bacon|ham|eggs?|potato(?:es)?|yams?|edamame|brussels|asparagus|eggplant|squash|mushrooms?|bok choy)\b/;

function lookup(name) {
  const origLower = name.toLowerCase().trim();
  let normalized = origLower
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
function scoreRow(row, origLower, queryTokens) {
  const title = row[1].toLowerCase();
  const segs = title.split(/,\s*/);
  const headWords = words(segs[0] || "");
  let s = 0;

  const wantsRaw = /\b(?:raw|uncooked|dry|dried|dehydrated|powder)\b/.test(origLower);
  const wantsDried = /\b(?:dried|dehydrated|powder|flakes|freeze-dried)\b/.test(origLower);
  const wantsCooked =
    /\b(?:cooked|roasted|baked|broiled|grilled|boiled|steamed|fried|scrambled|poached|braised|sauteed|sautéed|seared|stir-fried|toasted)\b/.test(origLower);
  const wantsFried = /\b(?:fried|breaded|battered|crispy|tempura)\b/.test(origLower);
  const wantsSkin = /\bskin\b/.test(origLower) && !/\bskinless\b/.test(origLower);
  const wantsLight = /\b(?:light|lite|low[- ]?fat|reduced[- ]?fat|fat[- ]?free|nonfat|skim|diet|sugar[- ]?free)\b/.test(origLower);
  const wantsBaby = /\b(?:baby|infant|toddler)\b/.test(origLower);
  const wantsFast =
    /\b(?:fast food|mcdonald|burger king|wendy|kfc|taco bell|subway|pizza hut|domino|popeyes|arby|chick-fil-a|restaurant|applebee|olive garden|chili|denny|cracker barrel)\b/.test(origLower);
  const wantsLeaf = /\b(?:leaf|leaves|green|greens|top|tops)\b/.test(origLower);
  const wantsCanned = /\b(?:canned|jarred|bottled)\b/.test(origLower);
  const wantsFrozen = /\bfrozen\b/.test(origLower);
  const wantsSweet = /\b(?:sweetened|syrup|candied|glazed|frosted|chocolate|honey|sugar)\b/.test(origLower);
  const wantsDerived =
    /\b(?:juice|drink|beverage|nectar|smoothie|soup|broth|stock|sauce|gravy|dressing|dip|spread|oil|fat|flour|meal|starch|bran|germ|powder|mix|chips?|crackers?|bread|cake|pie|cookie|muffin|cereal|links?|sausage|pork|beef|chicken|turkey)\b/.test(origLower);

  if (!wantsBaby && /\b(?:babyfood|infant formula|toddler)\b/.test(title)) s -= 120;
  if (
    !wantsFast &&
    /^(?:fast foods|restaurant|mcdonald|burger king|wendy|kfc|taco bell|subway|popeyes|arby|little caesars|domino|pizza hut|papa john|denny|olive garden|applebee|chili|cracker barrel|t\.g\.i\.)/.test(title)
  )
    s -= 80;
  if (
    !wantsLeaf &&
    /\b(?:leaves|leaf|tops)\b/.test(title) &&
    !/\b(?:lettuce|spinach|kale|greens|cabbage|arugula|chard|basil|mint|cilantro|parsley)\b/.test(origLower)
  )
    s -= 90;
  if (!wantsSkin && /\bskin\b/.test(title) && !/\bwith skin\b/.test(title) && !/\bin skin\b/.test(title) && !/\bmeat and skin\b/.test(title))
    s -= 95;
  if (!wantsSkin && /\bmeat and skin\b/.test(title)) s -= 12;
  if (/\bmeat only\b/.test(title) && !wantsSkin) s += 14;
  if (!wantsDried && /\b(?:dried|dehydrated|freeze-dried|powder|flakes)\b/.test(title)) s -= 80;
  if (!wantsFried && /\b(?:fried|breaded|battered)\b/.test(title)) s -= 35;
  if (!wantsLight && /\b(?:fat[- ]?free|nonfat|reduced[- ]?fat|low[- ]?fat|light|lite|imitation|substitute|diet|less sodium|low sodium)\b/.test(title))
    s -= 45;
  if (!wantsSweet && /\b(?:sweetened|in heavy syrup|in light syrup|candied|frosted|chocolate)\b/.test(title)) s -= 35;
  if (!wantsCanned && /\bcanned\b/.test(title)) s -= 18;
  if (!wantsFrozen && /\bfrozen\b/.test(title)) s -= 22;
  if (!wantsDerived && /\b(?:juice|soup|broth|flour|powder|starch|bran|germ|oil|separable fat|links?|sausage)\b/.test(title)) s -= 55;
  if (
    /\b(?:dressing|sauce|gravy|dip|mix)\b/.test(title) &&
    !/\b(?:dressing|sauce|gravy|dip|vinaigrette|mix|mayo|ketchup|mustard|salsa|pesto|hummus|guacamole)\b/.test(origLower)
  )
    s -= 45;

  const isRaw = /\b(?:raw|uncooked|dry|unprepared)\b/.test(title);
  const isCooked =
    /\b(?:cooked|roasted|baked|broiled|grilled|boiled|steamed|fried|scrambled|poached|braised|simmered|prepared|dry heat|moist heat|stewed)\b/.test(title);
  if (wantsRaw) {
    if (isRaw) s += 25;
    if (isCooked && !isRaw) s -= 25;
  } else if (wantsCooked || cookedDefault.test(origLower)) {
    if (isCooked && !isRaw) s += 28;
    if (isRaw && !isCooked) s -= 32;
  } else if (isRaw) {
    s += 8;
  }

  const qSet = new Set(queryTokens);
  let headHits = 0,
    headExtra = 0;
  for (const hw of headWords) {
    if (qSet.has(hw)) headHits++;
    else headExtra++;
  }
  s += headHits * 20 - headExtra * 8;
  if (segs[1]) {
    for (const sw of words(segs[1])) if (qSet.has(sw)) s += 10;
  }

  if (/\ball commercial varieties\b/.test(title)) s += 15;
  if (/\bflorida\b/.test(title) && !/\bflorida\b/.test(origLower)) s -= 15;
  if (/\bcalifornia\b/.test(title) && /\bavocado\b/.test(origLower)) s += 8;
  if (/\batlantic\b/.test(title) && /\bsalmon\b/.test(origLower)) s += 6;
  if (/\bground\b/.test(origLower) && !/\b(?:70|75|80|85|90|93|95)%/.test(origLower)) {
    if (/\b85%\s*lean\b/.test(title)) s += 12;
    else if (/\b80%\s*lean\b/.test(title)) s += 8;
    else if (/\b70%\s*lean\b/.test(title)) s -= 14;
  }
  if (/\bregular\b/.test(title)) s += 4;
  if (/\bwithout salt\b/.test(title) && isCooked) s += 3;
  if (/\bdrained\b/.test(title) && isCooked) s += 2;
  if (/\bfirm\b/.test(title) && /\btofu\b/.test(origLower)) s += 8;
  s -= Math.min(18, segs.length * 1.2);
  if (row.slice(2, 6).some((v) => v == null)) s -= 20;
  return s;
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
  const origTokens = [...new Set(words(origLower).filter((w) => !stopWords.has(w)))];
  return candidates
    .map((row) => ({ row, score: scoreRow(row, origLower, origTokens) }))
    .sort((a, b) => b.score - a.score)
    .slice(0, 4)
    .map((x) => x.row);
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
async function packaged(barcode, fetcher) {
  const url =
    "https://world.openfoodfacts.org/api/v2/product/" +
    barcode +
    ".json?fields=product_name,brands,nutriments,serving_size";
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
    return {
      id: 0,
      brand: typeof product.brands === "string" ? product.brands.slice(0, 64) : undefined,
      name: String(product.product_name).slice(0, 125),
      serving: product.serving_size,
      per100g: ["energy-kcal", "proteins", "carbohydrates", "fat", "fiber", "sodium"].map((k) => {
        const v = n[k + "_100g"];
        return Number.isFinite(v) ? v * (k === "sodium" ? 1e3 : 1) : null;
      }),
    };
  } catch {
    return;
  }
}

export { validate, lookup, packaged };
export function analyze(input, key, fetcher = fetch, profile = defaultProfile, images, progress, signal) {
  const config = { ...profile, prompts: profile.prompts ?? defaultProfile.prompts };
  return estimate(
    input,
    key,
    fetcher,
    config,
    { validate, directions, lookup, packaged, portionTool, scalePortions, formatResult },
    images,
    progress,
    signal,
  );
}
