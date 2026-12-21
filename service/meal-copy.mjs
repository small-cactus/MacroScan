// Display copy is independent of the search terms and nutrient arithmetic.
function prose(input, limit) {
  if (typeof input !== "string") return "";
  const text = input
    .normalize("NFC")
    .replace(/\[([^\]]+)\]\(https?:\/\/[^)]*\)/gi, "$1")
    .replace(/https?:\/\/\S+|\[\d+\]|\*\*|__|`/gi, "")
    .replace(/[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]/g, " ")
    .replace(/^[\s•#*-]+/, "")
    .replace(/\s+/g, " ")
    .trim();
  if (/^(?:n\/?a|none|null|undefined|unknown|not provided|not applicable|-)\.?$/i.test(text)) return "";
  if (text.length <= limit) return text;
  const prefix = Array.from(text)
    .slice(0, limit - 1)
    .join("");
  const boundary = prefix.lastIndexOf(" ");
  return (boundary > limit / 2 ? prefix.slice(0, boundary) : prefix).trimEnd() + "…";
}

const capitalize = (s) => s.replace(/^\p{Ll}/u, (c) => c.toUpperCase());
const normalizeUnit = (s) => s.replace(/(\d)\s*(?:grams?|g)\b/gi, "$1 g");
const mass = /(?<![\p{L}\d.])(?:~|≈|about\s+|approx\.?\s*)?\s*(\d+(?:\.\d+)?)\s*(?:g|grams?)\b/giu;
const cleanEdges = (s) => s.replace(/^[\s,:;·—–-]+|[\s,:;·—–.-]+$/g, "").trim();

export function presentation(item) {
  const grams = Number.isFinite(item.grams) && item.grams > 0 && item.grams <= 10000 ? item.grams : null;
  function dropWeight(s) {
    if (!grams) return s;
    return s
      .replace(mass, (match, value, offset) => {
        if (+value !== grams || /(?:\bper|×|\d\s*x|\bof)\s*$/i.test(s.slice(0, offset))) return match;
        return " ";
      })
      .replace(/\(\s*\)/g, "")
      .replace(/\s+([,;])/g, "$1")
      .replace(/[,;]\s*[,;]/g, ",")
      .replace(/\s+/g, " ")
      .trim();
  }
  const name = capitalize(cleanEdges(dropWeight(prose(item.name, 84))));
  if (!name) return null;
  let note = cleanEdges(dropWeight(prose(item.description, 112)));
  if (
    note.toLowerCase().startsWith(name.toLowerCase()) &&
    /^(?:$|[,;:·–—-]|\s+[-–—])/.test(note.slice(name.length))
  ) {
    note = cleanEdges(note.slice(name.length));
  }
  if (
    /^(?:raw|cooked|grilled|roasted|baked|steamed|fried)$/i.test(note) &&
    name.toLowerCase().split(" ").includes(note.toLowerCase())
  )
    note = "";
  if (/^cooked$/i.test(note) && /\b(grilled|roasted|steamed|fried|boiled|baked)\b/i.test(name)) note = "";
  return { name, description: capitalize(normalizeUnit(note)), grams };
}

export const dishTitle = (name) => capitalize(prose(name, 80));

// "Another serving of scrambled eggs" and "another plate" are separate
// intents. When the model calls the entire plate by one ingredient's name,
// qualify only a clearly plated entrée. Keep all component names intact.
function plateTitle({ name, serving, ingredients }) {
  if (!/^(?:one|1) plate(?: \(\d+(?:\.\d+)? g(?: edible)?\))?$/i.test(serving) ||
      ingredients.length < 2 || ingredients.length > 12 ||
      ingredients.some(item => !(item.grams > 0))) return name;
  const main = ingredients.filter(item => item.name.toLowerCase() === name.toLowerCase());
  if (main.length !== 1 || main[0].grams < 40) return name;
  const eggs = /^(scrambled|poached|fried|hard-boiled|soft-boiled) eggs?$/i;
  const meat = /^(?:(?:grilled|roast|roasted|seared|broiled|baked|fried|breaded|barbecue|bbq|smoked|crispy) )?(?:chicken(?: breast| thigh| wings?| bites| tenders)?|pork chops?|steak|salmon|fish|shrimp|tofu|turkey|ribs)$/i;
  if (!eggs.test(name) && !meat.test(name)) return name;
  const title = name.replace(/\b(egg|wing|chop|rib|bite|tender)s$/i, "$1") + " plate";
  if (title.length > 24) return name;
  const side = /^(?:(?:steamed|cooked|boiled|roasted|grilled|mashed|baked|sauteed|sautéed|fresh|sliced|plain|side|garden|lettuce|green|mixed|white|brown|baby|sweet|red|french|crusty|whole[- ]wheat) ){0,2}(?:rice|potatoes|broccoli|asparagus|green beans|peas|carrots|salad|vegetables|chips|fries|bread|toast|quinoa|corn|pasta|fruit|noodles)$/i;
  const separate = ingredients.some(item => item !== main[0] &&
    item.grams >= Math.max(50, main[0].grams / 4) && side.test(item.name) &&
    !/\b(?:inside|filling|stuffed|blended|topping|garnish|mixed|folded|stirred|batter|coating|under|within|breading|sauce|optional|unclear)\b/i.test(item.description));
  return separate ? title : name;
}

export function journalCopy(data, input) {
  const intro =
    /^(?:(?:estimated|estimate) based on (?:the |your )?(?:provided )?(?:photo|image|description)\s*[.:,–—-]\s*|(?:it looks like|this appears to be)\s+)/i;
  const summary = capitalize(prose(data.summary, 260).replace(intro, "").trim());
  const clean = {
    name: dishTitle(data.name),
    serving: normalizeUnit(prose(data.serving, 100)),
    prepTime: prose(data.prepTime, 50),
    type: prose(data.type, 48),
    category: prose(data.category, 48),
    summary: summary && !/[.!?…؟。！？]$/.test(summary) ? summary + "." : summary,
    ingredients: data.ingredients.map(presentation).filter(Boolean),
  };
  if (!clean.name || !clean.serving) throw Error("invalid_result");
  if (input?.image && input.includeEditClues && input.language === "en" &&
      !input.hint && !input.description && !input.barcode && !data.batch &&
      (input.selection ?? "all") === "all" && ["components", "mixed"].includes(data.basis) &&
      data.ingredients.length === clean.ingredients.length) clean.name = plateTitle(clean);
  return clean;
}
