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

export function journalCopy(data) {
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
  return clean;
}
