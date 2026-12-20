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
function lookup(name) {
  let normalized = name
    .toLowerCase()
    .replace(/\btoast\b/g, "bread toasted")
    .replace(/\bburger\b/g, "hamburger");
  if (/\bhot[ -]?dogs?\b/.test(normalized)) {
    const sides = /\b(buns?|rolls?|relish)\b/.test(normalized);
    const roll = /\bwheat\b/.test(normalized) ? "hot dog" : "hotdog";
    const side = /\brelish\b/.test(normalized) ? "hot dog relish" : roll + " roll";
    if (sides && /\b(?:with|on|and)\b/.test(normalized)) {
      const meat = normalized.split(/\bhot[ -]?dogs?\b/)[0] + "frankfurter";
      return [...findMatches(meat).slice(0, 2), ...findMatches(side).slice(0, 2)];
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
  if (/\bsalmon\b/.test(normalized)) normalized = normalized.replace(/\b(grilled|broiled|baked)\b/g, "dry heat");
  if (/\bpotato(es)?\b/.test(normalized)) normalized = normalized.replace(/\broasted\b/g, "baked");
  const matches = findMatches(normalized);
  if (matches.length) return matches;
  if (/\bplain\b/.test(normalized)) {
    normalized = normalized.replace(/\bplain\b/g, "");
    const prepared = findMatches(normalized);
    if (prepared.length) return prepared;
  }
  const fallback = normalized
    .replace(/\broasted\b/g, "baked")
    .replace(/\b(?:grilled|skinless|boneless|cooked|steamed)\b/g, "");
  return fallback !== normalized && /[a-z]/.test(fallback) ? findMatches(fallback) : [];
}
function findMatches(name) {
  const query = [
    ...new Set(
      words(name)
        .filter(
          (w) => !["fresh", "organic", "unsweetened", "medium", "large", "small", "of", "and", "with"].includes(w),
        )
        .slice(0, 7),
    ),
  ];
  if (!query.length) return [];
  const sets = query.map((w) => (Object.hasOwn(index, w) ? index[w] : [])).sort((a, b) => a.length - b.length);
  if (!sets[0].length) return [];
  const other = sets.slice(1).map((rows) => new Set(rows));
  const matches = [];
  for (const i of sets[0]) {
    if (other.every((set) => set.has(i))) matches.push(foods[i]);
    if (matches.length === 4) break;
  }
  return matches;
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
