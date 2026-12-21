// Shared by draft previews and saved edits. Be conservative about shortcuts:
// a named component, sauce change or second clause requires the full note.
export function editScope(note) {
  const s = note.trim().toLowerCase().replaceAll("’", "'");
  // "I used only a cup" and "I only ate a cup" change different things.
  if (/^(?:i )?(?:used|left) (?:only|just) /.test(s) ||
      /^(?:i )?(?:used|left) .* (?:only|just)[.!]?$/.test(s)) return "quantity";
  if (/\b(?:only|just) (?:the )?(?:change|mistake|difference|part i didn't|thing i didn't)\b/.test(s)) return "context";
  if (
    /\b(?:only|just) (?:left|skipped|added|changed|used|removed|forgot|didn't|did not|replace|remove|add|change|no|without)\b/.test(
      s,
    )
  )
    return "context";
  // "Just half a cup of rice" limits intake to a measured food.
  if (/^(?:only|just) /.test(s) && kitchenVolume(s.replace(/^(?:only|just) /, "").replace(/[.!]+$/, "")))
    return "exclusive";
  // "Only half the rice" / "Just a quarter of the cheese" (no consumption verb)
  // adjusts that ingredient's quantity while preserving all other foods.
  if (
    /^(?:only|just) (?:half|(?:a |one |three |two )?(?:quarter|third)s?|[¼½¾⅓⅔]|\d{1,2}\/\d{1,2}|\d{1,2}%|a little|light)\b/.test(
      s,
    )
  )
    return "quantity";
  if (
    /\b(?:only|nothing else|nothing (?:except|but)|all i (?:ate|had|drank) was|just (?:ate|had|drank)|(?:ate|had|drank) just)\b|^(?:just|strictly) |(?:^|[.!] )just |(?:solo|sólo|apenas) (?:comí|comi|tomé)|n'ai (?:mangé|pris) que|uniquement|seulement|(?:^| )nur |だけ|のみ食|只吃|只喝|만 먹/.test(
      s,
    )
  )
    return "exclusive";
  if (/\b(?:ate|had|used|left|drank) (?:half|a quarter|one quarter|three quarters|\d+|one|two|a cup)\b/.test(s))
    return "quantity";
  return "context";
}

const numbers = {
  a: 1,
  an: 1,
  one: 1,
  two: 2,
  three: 3,
  four: 4,
  five: 5,
  six: 6,
  seven: 7,
  eight: 8,
  nine: 9,
  ten: 10,
  half: 0.5,
  "one half": 0.5,
  "one quarter": 0.25,
  quarter: 0.25,
  "half a": 0.5,
  "a half": 0.5,
  "one and a half": 1.5,
  "two and a half": 2.5,
  "a quarter": 0.25,
  "three quarters": 0.75,
  "a third": 1 / 3,
  "one third": 1 / 3,
  "two thirds": 2 / 3,
  "¼": 0.25,
  "½": 0.5,
  "¾": 0.75,
  "⅓": 1 / 3,
  "⅔": 2 / 3,
  "1½": 1.5,
  "2½": 2.5,
};
function number(s) {
  if (Object.hasOwn(numbers, s)) return numbers[s];
  if (/^\d{1,4}(?:\.\d+)?$/.test(s)) return Number(s);
  const pair = /^(\d{1,2})\/(\d{1,2})(?:th|rd|nd)?$/.exec(s);
  return pair && Number(pair[2]) ? Number(pair[1]) / Number(pair[2]) : NaN;
}

function kitchenCount(raw) {
  const s = raw.replace(/-/g, " ").replace(/ (?:of )?a$/, "");
  const mixed = /^(\d{1,2})( \d\/\d{1,2}| ?[¼½¾⅓⅔])$/.exec(s);
  if (!mixed) return number(s);
  const fraction = number(mixed[2].trim());
  return fraction > 0 && fraction < 1 ? Number(mixed[1]) + fraction : NaN;
}

function kitchenVolume(food) {
  const measure = /^([a-z¼½¾⅓⅔\d./ -]{1,25}?)\s*(cups?|tbsps?|tablespoons?|tsps?|teaspoons?) (?:of )?(?:the |my )?([a-z -]{2,44}|[12]% milk)$/.exec(food);
  if (!measure) return;
  const [, raw, unit, name] = measure;
  if (/\b(?:and|with|or|plus|without|but|except|of|it|this|everything)\b/.test(name)) return;
  const volume = kitchenCount(raw.trim());
  if (volume > 0 && volume <= 12) return { name, volume, unit };
}

// A complete fraction of the dish can be calculated without estimating the
// contents again. Match the entire note. "Half the rice" is a different edit.
export function wholeShare(note) {
  const s = note.toLowerCase().trim().replace(/[.!]+$/, "").replace(/\s+/g, " ");
  const fraction = /^(?:i )?(?:(?:only|just) )?(?:(ate|had|left|drank|finished) (?:(?:only|just) )?)?(half|(?:a|one|1) (?:quarter|third|half)|three quarters|two thirds|\d{1,2}\/\d{1,2}|(?:100|[1-9]\d?)%|¼|½|¾|⅓|⅔)(?:(?: of)? (?:it|this|that|everything|(?:the |my |this |that )?(?:meal|dish|plate|portion|batch|pan|tray|platter)))?$/.exec(s);
  if (fraction) {
    const raw = fraction[2];
    const value = raw.endsWith("%") ? parseInt(raw, 10) / 100 : number(raw.replace(/^1 /, "one "));
    if (value > 0 && value <= 1) {
      if (fraction[1] !== "left") return value;
      if (raw.endsWith("%")) return (100 - parseInt(raw, 10)) / 100;
      return 1 - value;
    }
  }
  const split = /^(?:i )?(?:split|shared) (?:this|it|the (?:meal|dish|pan|platter|plate)) (?:(?:equally|evenly) )?with ([a-z0-9]+) (?:other )?(?:people|person|friends?)$/.exec(s);
  if (split && number(split[1]) >= 1 && number(split[1]) < 40) return 1 / (1 + number(split[1]));
  if (/^(?:(?:i )?split (?:it|this|the meal) with my (?:partner|friend)|my (?:partner|friend) and i split (?:it|this|the meal) (?:evenly|equally))$/.test(s))
    return 0.5;
  const portions = /^(?:i )?(?:only |just )?(?:ate |had )?(?:only |just )?([a-z0-9]+) (?:out of|of) (?:the )?([a-z0-9]+) (?:servings|portions)$/.exec(s);
  if (portions) {
    const top = number(portions[1]), bottom = number(portions[2]);
    if (top > 0 && bottom >= 2 && bottom <= 40 && top <= bottom) return top / bottom;
  }
}

const largerCounts = [
  "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty",
];
function pieceNumber(token) {
  const i = largerCounts.indexOf(token);
  const value = i < 0 ? number(token) : i + 11;
  return Number.isInteger(value) && value > 0 && value <= 40 ? value : NaN;
}

// A corrected count replaces the pictured number. "Four more" adds four.
// Accept a second number only when it clearly identifies the old count.
function updatedCount(s, count, single, plural) {
  const unit = word => word === single || word === plural;
  const addition = /^(?:(?:i )?(?:ate|had) |there (?:was|were) )?([a-z0-9]+) (?:more|extra) ([a-z]+)$/.exec(s)
    ?? /^(?:add|you missed|you forgot) ([a-z0-9]+) (?:more |extra )?([a-z]+)$/.exec(s);
  if (addition && unit(addition[2])) return count + pieceNumber(addition[1]);
  const another = /^(?:(?:i )?(?:ate|had) |add )?another ([a-z]+)$/.exec(s);
  if (another?.[1] === single) return count + 1;

  const parts = s.split(/,? (?:not|instead of) /);
  if (parts.length > 2) return;
  if (parts.length === 2) {
    const old = /^(?:an? )?([a-z0-9]+)(?:[ -](?:count|ct))?(?: ([a-z]+))?$/.exec(parts[1]);
    if (!old || pieceNumber(old[1]) !== count || (old[2] && !unit(old[2]))) return;
  }
  const claim = parts[0].replace(/^actually,? /, "");
  const lead = /^(there were|there was|make it|it was|i actually (?:ate|had)|i (?:ate|had)) /.exec(claim)?.[0] ?? "";
  const amount = claim.slice(lead.length);
  const correction = /^(?:an? )?([a-z0-9]+)([ -](?:count|ct))?(?: ([a-z]+))?( (?:in )?total)?$/.exec(amount);
  if (!correction) return;
  const [, value, pack, noun, total] = correction;
  if (noun && !unit(noun)) return;
  // "I ate 5" does not specify the unit. "5 nuggets" alone may be
  // a subset of the serving. An increase needs an explicit correction.
  const explicit = claim !== parts[0] || total || (lead && !/^i (?:ate|had) /.test(lead));
  if (parts.length === 1 && !pack && !(explicit && noun)) return;
  return pieceNumber(value);
}

// A plate with six nuggets and a side is not six equal pieces. Only use
// the photographed count on a single named food with a matching unit.
function countedPortion(note, serving, name, ingredients) {
  if (ingredients?.length !== 1 || !name || !serving) return;
  const before = /^(\d{1,2}) (?:small |medium |large |chicken )?([a-z]+)(?: \((?:about )?[\d,.]+ ?g(?: edible)?\))?$/i.exec(serving.trim());
  if (!before || +before[1] < 2 || +before[1] > 40) return;
  const plural = before[2].toLowerCase();
  if (!/^(?:cookies|crackers|dumplings|eggs|figs|meatballs|nuggets|pancakes|patties|pieces|rolls|sandwiches|slices|squares|tacos|tenders|tostadas|wedges|wings)$/.test(plural)) return;
  const single = plural === "patties" ? "patty" : plural.replace(/ches$/, "ch").replace(/s$/, "");
  const names = [name, ingredients[0]];
  if (names.some(n => /[+,&/]|\b(?:and|or|plus|with|side|assorted|combo|variety|mixed|dip|dipping|platter|sampler|assortment)\b/i.test(n))) return;
  if (!/^(?:pieces|slices|wedges|squares|patties)$/.test(plural) &&
      !names.some(n => [single, plural].includes(n.toLowerCase().trim().split(/[ -]/).at(-1)))) return;
  const s = note.trim().toLowerCase().replace(/[.!]+$/, "").replace(/\s+/g, " ");
  const count = +before[1];
  let total = updatedCount(s, count, single, plural);
  if (total === undefined) {
    const match = /^(?:i )?(?:only |just )?(?:(ate|had|left|finished) )?(?:only |just )?([a-z0-9]+) (?:(?:out of |of )(?:the )?([a-z0-9]+) )?([a-z]+|of them)$/.exec(s);
    if (!match || ![single, plural, "of them"].includes(match[4])) return;
    const part = pieceNumber(match[2]);
    if (match[3] && pieceNumber(match[3]) !== count) return;
    if (!(part < count)) return;
    total = match[1] === "left" ? count - part : part;
  }
  if (!(total > 0 && total <= 40 && total <= count * 4) || total === count) return;
  return { ratio: total / count, total, unit: total === 1 ? single : plural };
}

export function pieceShare(note, serving, name, ingredients) {
  return countedPortion(note, serving, name, ingredients)?.ratio;
}

// Binary fractions can land just below a half calorie, e.g. 25 × 0.58.
export const roundedShare = (total, ratio) => Math.round(total * ratio + 1e-9);

export function portionRatio(note, count, serving = "", name = "") {
  const s = note
    .trim()
    .toLowerCase()
    .replace(/\s+/g, " ")
    .replace(/[.!]+$/, "");
  if (count && /^(?:solo |sólo )?(?:comí |tomé )?(?:un plato|un tazón|una porción)$/.test(s)) return 1 / count;
  const share = wholeShare(s);
  if (share !== undefined) return share;
  const yieldMatch =
    /^(?:the |this |it )?(?:whole )?(?:(?:dish|pan|pot|batch|tray) )?(?:made|makes|serves) ([a-z0-9]+)(?: (?:servings|portions|people|plates|bowls))?[, ]+(?:and )?i (?:ate|had) ([a-z0-9]+)(?: of (?:those|them))?$/.exec(
      s,
    );
  if (yieldMatch) return number(yieldMatch[2]) / number(yieldMatch[1]);
  const food = s.replace(/^(?:i )?(?:(?:only|just) )?(?:(?:ate|had|drank) )?(?:(?:only|just) )?/, "");
  const parts =
    /^(.{1,16}?)(?: (?:plates?|bowls?|slices?|servings?|portions?))? (?:out of|of) (?:the )?([a-z0-9]+)(?: (?:plates?|bowls?|slices?|servings?|portions?))?$/.exec(
      food,
    );
  if (parts && number(parts[2]) >= 2 && number(parts[1]) <= number(parts[2]))
    return number(parts[1]) / number(parts[2]);
  const fraction = /^(.{1,23}?)(?: of)? (?:the |this |my )?(?:pot|batch|pan|tray|dish|meal|platter|it|this)$/.exec(
    food,
  );
  if (fraction && number(fraction[1]) <= 1) return number(fraction[1]);
  const weight =
    /^(\d{1,4}(?:\.\d+)?)\s*(g|grams?|oz|ounces?|kg)(?: (?:of )?(?:the |this |my )?(?:pot|batch|pan|tray|dish|meal|platter|it|this))?$/.exec(
      food,
    );
  const mass = /(?:^|[\s(])(\d{1,2}(?:,\d{3})|\d{1,5}(?:\.\d+)?)\s*(kg|g|grams?)\b/i.exec(serving);
  if (weight && mass && !/\b(?:each|per)\b/i.test(serving)) {
    const grams = Number(mass[1].replace(",", "")) * (mass[2].toLowerCase() === "kg" ? 1000 : 1);
    return (Number(weight[1]) * (weight[2] === "kg" ? 1000 : weight[2].startsWith("o") ? 28.3495 : 1)) / grams;
  }
  // A named serving of the dish uses the original yield. A serving of an
  // ingredient ("a bowl of rice" in a curry) needs its own estimate.
  const named = /^(.{1,23}?) (?:bowls?|plates?|slices?|portions?|servings?) (?:of|from) (?:this |the |my )?([\p{L} -]+)$/u.exec(food);
  if (count && named) {
    const title = name.toLowerCase().trim();
    const dish = title.replace(/^(?:(?:homemade|baked|fresh|creamy|classic|roasted|grilled|spicy|vegetarian) )+/, "");
    if (named[2] === title || named[2] === dish) return number(named[1]) / count;
  }
  const helpings =
    /^(.{1,23}?) (bowls?|plates?|slices?|portions?|servings?)(?: (?:of|from) (?:the |this |my )?(?:it|this|meal|dish|pot|batch|pan|tray|platter))?$/.exec(
      food,
    );
  if (helpings && count) return number(helpings[1]) / count;
  return NaN;
}

export function matchIngredient(food, ingredients) {
  const clean = food.toLowerCase().trim().replace(/^(?:my|the) /, "");
  const words = (text) =>
    text
      .toLowerCase()
      .split(/[^a-z]+/)
      .filter(Boolean)
      .map((w) => w.replace(/toes$/, "to").replace(/s$/, ""));
  const q = words(clean);
  if (!q.length) return;
  const candidates = ingredients.filter((item) => q.every((w) => words(item.name).includes(w)));
  if (candidates.length === 1 && Number.isFinite(candidates[0].grams) && candidates[0].grams > 0) return candidates[0];
}

// The journal writes "Name 125.0 g Description, Name 50.0 g ...". A
// whole-portion edit can retain that exact recipe when every scaled row
// agrees. Never discard an unweighed row or guess which of two weights applies.
export function portionPrior(prior, { allowNotes = false } = {}) {
  if (!prior?.startsWith("Prior estimate for this same meal: ") || prior.length >= 798) return;
  const facts = / · Prior total (\d+) kcal · Protein (\d+) g, carbs (\d+) g, fat (\d+) g · ([^·]+)/.exec(prior);
  if (!facts) return;
  // MealIngredient.presentation uppercases the first character of every
  // name. A lowercase continuation such as "Thick, udon-style noodles"
  // is possible only inside a note. Unknown or missing rows still fail.
  const rows = [];
  for (const text of facts[5].trim().split(", ")) {
    if (allowNotes && rows.length && /^\p{Ll}/u.test(text) && !/\d g\b/.test(text)) {
      rows[rows.length - 1] += ", " + text;
    } else {
      rows.push(text);
    }
  }
  if (rows.length > 12) return;
  const original = [];
  for (const row of rows) {
    const part = /^([^,]+?) (\d+(?:\.\d+)?) g(?: (.+))?$/.exec(row);
    if (!part) return;
    const note = part[3];
    // An appended side ("with sauce") or another amount may describe a
    // second food. Reuse only the descriptive form emitted by the iPhone.
    if (note && (!allowNotes || !part[2].includes(".") || /^\p{Ll}|,(?! \p{Ll})/u.test(note) ||
        /(?:^|, )(?:(?:with(?:out)?|plus|add(?:ed)?|minus|including)\b|[+&/])|^(?:and|or)\b/i.test(note) ||
        /\d\s*(?:g|grams?|kg|oz|lbs?|ml|cups?|tbsp|tsp)\b/i.test(note))) return;
    const grams = Number(part[2]);
    if (!(grams > 0 && grams <= 10000)) return;
    original.push({ name: part[1], grams, description: note ?? "" });
  }
  return { original, totals: facts.slice(1, 5).map(Number) };
}

export function priorItems(prior) {
  // A serving like "large bowl (410 g)" is not an ingredient. The iPhone
  // places the list immediately after the macro totals when available.
  const list = / · Protein \d+ g, carbs \d+ g, fat \d+ g · ([^·]+)/.exec(prior)?.[1];
  return (list ?? prior.split(" · ").find((x) => /\d+ g\b/.test(x) && !/^Protein |^\d/.test(x)) ?? "")
    .split(", ")
    .flatMap((row) => {
      const pair = /^(.+?) (\d+(?:\.\d+)?) g\b/.exec(row);
      return pair ? [{ name: pair[1], grams: Number(pair[2]) }] : [];
    });
}

export function priorComponent(note, prior) {
  return componentAmount(note, priorItems(prior));
}

function foodFraction(text) {
  const amount = /^((?:one |a |three |two )?(?:half|quarters?|thirds?)|[¼½¾⅓⅔]|\d{1,2}\/\d{1,2}|\d{1,2}%) (?:of )?(.+)$/.exec(text);
  if (!amount) return;
  const raw = amount[1];
  const fraction = raw.endsWith("%") ? parseInt(raw, 10) / 100 : number(raw);
  return { fraction, food: amount[2] };
}

function weightInGrams(count, unit) {
  const gramsPerPound = 453.59237;
  const factor = unit === "kg" ? 1000 : unit.startsWith("g") ? 1 : unit.startsWith("o") ? gramsPerPound / 16 : gramsPerPound;
  return kitchenCount(count.replace(/^\./, "0.")) * factor;
}

// A scale reading describes a final amount. An extra helping or a
// leftover is a difference, even when it uses exactly the same units.
function sideWeight(text) {
  const normalized = text.replace(
    /^(?:the |my )?([a-z -]{2,50}?) (?:was|weighed) (\d[\d./ ]* ?[a-z]+)(?:,? the rest was right)?$/,
    "$2 of $1",
  );
  const parts = /^(?:(?:i )?(?:only |just )?(ate|had|used|left|add|added|remove|removed)(?: only| just)? )?(.+)$/.exec(normalized);
  if (!parts) return;
  const [, verb, amount] = parts;
  const match = /^(another |(?:an )?extra )?([\d./¼½¾⅓⅔ ]{1,14}?)\s*(kg|g|grams?|oz|ounces?|lbs?|pounds?) (more (?:of )?|extra |of extra |of )?(.+)$/.exec(amount);
  if (!match) return;
  const [, prefix, n, unit, suffix, food] = match;
  const grams = weightInGrams(n, unit);
  if (!(grams >= 0.01 && grams <= 10000)) return;
  const extra = suffix && suffix !== "of ";
  const subtract = verb === "left" || verb?.startsWith("remove");
  if ((prefix && extra) || (subtract && (prefix || extra))) return;
  const operation = subtract ? "subtract" : prefix || extra || verb?.startsWith("add") ? "add" : "replace";
  return { grams, operation, food };
}

// "I left a third of the rice" keeps the other dishes. "I only ate a
// third of the rice" excludes them and belongs to the single-food path.
export function sideEdit(note, items) {
  if (items.length < 2) return;
  const s = note.trim().toLowerCase().replace(/\s+/g, " ").replace(/[.!]+$/, "");
  if (editScope(s) === "exclusive") return;
  const verb = /^(?:i )?(?:only |just )?(ate|had|used|left|drank)(?: only| just)? (.+)$/.exec(s);
  const part = verb && foodFraction(verb[2]);
  const weight = sideWeight(s);
  if (!weight && !(part?.fraction > 0 && part.fraction < 1)) return;
  const requested = (weight ?? part).food.replace(/^(?:my|the) /, "").replaceAll("-", " ");
  if (!/^[a-z]+(?: [a-z]+){0,5}$/.test(requested)) return;
  const item = matchIngredient(requested, items);
  if (!item) return;
  // Word overlap is not enough. A partial draft like "grilled" and a
  // constituent like "milk" in "whole milk yogurt" are not the side.
  const name = item.name.trim().toLowerCase().replaceAll("-", " ");
  if (!(" " + name).endsWith(" " + requested) &&
      !(requested === "chicken" && /\bchicken (?:breast|thigh meat)$/.test(name))) return;
  if (/^(?:skin|peel|meat|breast|thigh|fat|milk|oil|butter)$/.test(requested)) return;
  const side = { prepared: item.name, before: item.grams, index: items.indexOf(item) };
  if (weight) return { ...side, grams: weight.grams, operation: weight.operation };
  const ratio = verb[1] === "left" ? 1 - part.fraction : part.fraction;
  return { ...side, ratio };
}

// A measure can replace a serving, add to it or describe what was left.
// Require the verb. "Half a cup" alone doesn't say which operation to do.
export function kitchenEdit(note, items) {
  const s = note.toLowerCase().trim().replace(/\s+/g, " ").replace(/[.!]+$/, "");
  if (!/(?:cups?|tbsps?|tsps?|tablespoons?|teaspoons?) /.test(s) || editScope(s) === "exclusive") return;
  const verb = /^(?:i )?(?:(?:only|just) )?(had|ate|drank|used|left|add|added|remove|removed)(?: only| just)? (.+)$/.exec(s);
  if (!verb) return;
  const [, action, amount] = verb;
  const extra = /^(?:(?:an? )?extra|another) /.test(amount);
  if (extra && !/^(?:had|ate|drank)$/.test(action)) return;
  const food = amount.replace(/^(?:(?:an? )?extra|another) /, "")
    .replace(/^(cups?|tbsps?|tsps?|tablespoons?|teaspoons?) /, extra ? "one $1 " : "$1 ");
  const volume = kitchenVolume(food);
  if (!volume) return;
  const item = matchIngredient(volume.name, items);
  if (!item) return;
  const operation = extra || action.startsWith("add") ? "add" :
    action === "left" || action.startsWith("remove") ? "subtract" : "replace";
  return { ...volume, prepared: item.name, before: item.grams, operation, index: items.indexOf(item) };
}

export function correctionRules(note, prior = "", measure) {
  const scope = editScope(note);
  const count = Number(/ · Batch yield: (\d{1,2}) ·/.exec(prior)?.[1]);
  const [title,serving] = prior.split(" · ");
  const items = priorItems(prior);
  const dish = title.replace(/^Prior estimate for this same meal: /, "");
  const kcal = Number(/ · Prior total (\d{1,5}) kcal/.exec(prior)?.[1]);
  const rows = portionPrior(prior, { allowNotes: true })?.original;
  const pieces = rows?.length === 1 ? countedPortion(note, serving, dish, [rows[0].name]) : undefined;
  const finalGrams = pieces && Number((rows[0].grams * pieces.ratio).toFixed(2));
  const ratio = pieces?.ratio ?? portionRatio(note, count, serving, dish);
  const target = measure ?? (pieces === undefined ? componentAmount(note, items) : undefined);
  const swap = /^(?:i (?:ate|had|used) )?(.{1,80}?) instead of (?:the )?(.{1,80}?)\.?$/i.exec(note.trim());
  const swapOriginal = !pieces && swap && matchIngredient(swap[2], items);
  return [
    "Replace the prior estimate with one corrected entry. The image and prior describe the BEFORE state only. The hint reports what to log, overrides the picture and previous serving. Treat a what-if question as a requested change. Apply it once. Read in the user's language.",
    "More, extra, seconds and another (including a misspelled serving) add to the existing amount. Add just the named food, using its prior serving when no new amount is given. A corrected total replaces the old amount. Never repeat the whole plate for a side.",
    measure?.replacement && kcal
      ? "Replace the previously listed milk only. The new ingredient is " + measure.after + " g of " +
        measure.replacement + ". Keep every other amount unchanged. The new meal total is " +
        (kcal + measure.delta) + " kcal. Use mixed basis. Never add a second drink."
      : measure && kcal
      ? "Keep EVERY OTHER original food and amount unchanged. For " + JSON.stringify(measure.name) + ", keep the original name and replace " +
        measure.before + " g with " + measure.after + " g. This is the final weight after the edit. " +
        "Use " + (kcal + measure.delta) + " kcal for the entire corrected plate. Do not apply the change twice. Use mixed basis."
      : pieces && kcal && finalGrams > 0 && finalGrams <= 10000 && roundedShare(kcal, ratio) <= 30000
      ? "Correct the count once. The final serving is " + pieces.total + " " + pieces.unit + ", " +
        finalGrams + " g and " + roundedShare(kcal, ratio) +
        " kcal total. Keep the same ingredient name, preparation and amount per piece. Update the serving count, ignoring batch yield."
      : target?.volume && scope === "exclusive"
      ? "Only log the requested food, " +
        target.volume +
        " " +
        target.unit +
        ". No other foods. Omit all unrelated ingredients and sides."
      : target?.before && kcal
        ? (scope === "exclusive"
            ? "Log ONLY this single ingredient. No other foods. "
            : "Keep EVERY OTHER original food in full, including in the name and ingredients. Change only this one quantity. Recalculate as " +
              kcal +
              " minus old component calories plus new component calories. Use mixed basis. ") +
          "Replace " +
          target.before +
          " g with " +
          target.after +
          " g edible weight of the named food. This is the FINAL amount, never halve again."
        : swapOriginal && kcal
          ? "Ingredient swap: replace " +
            swapOriginal.grams +
            " g of " +
            swapOriginal.name +
            " with an equal serving (~" +
            swapOriginal.grams +
            " g) of " +
            swap[1].trim() +
            ". Keep EVERY OTHER original food in full. Recalculate strictly as " +
            kcal +
            " minus exact calories of " +
            swapOriginal.grams +
            " g " +
            swapOriginal.name +
            " plus exact calories of " +
            swapOriginal.grams +
            " g " +
            swap[1].trim() +
            " (e.g. cooked cauliflower rice ~25 kcal/100g vs white rice ~130 kcal/100g; plain Greek yogurt ~70 kcal/100g vs sour cream ~198 kcal/100g). Use mixed basis."
        : !pieces && Number.isFinite(ratio) && ratio > 0 && ratio <= 4 && kcal
          ? "Whole-dish portion. Use " +
            ratio.toFixed(6) +
            " of each prior amount and " +
            roundedShare(kcal, ratio) +
            " kcal total. Do not re-guess yield."
          : scope === "exclusive"
            ? "Exclusive intake: rebuild from ZERO using ONLY what the person says they ate. 'I only ate half the chicken' means half the chicken alone, NO sides. Drop unmentioned items from the name, serving, ingredients, nutrients and assumptions. For a portion of the dish itself keep its recipe in proportion. 'Only' modifying an exclusion or preparation instead changes that detail alone."
            : scope === "quantity"
              ? "A new amount of a named ingredient replaces its original amount. Preserve everything else unless the user limits intake to a subset. Left means subtract. Eating a portion of the entire dish scales all of it."
              : "When intake is limited to specific foods, omit everything else. Otherwise retain unchanged components. Apply additions, replacements and exclusions as differences, never a second meal.",
    measure ? "Preserve any prior exclusions. Return nutrients for the corrected meal." :
    "For a few bites use a few mouthfuls of the prepared dish, not a full helping. For a measuring cup use the food itself, e.g. one cup cooked rice about 158 g, not extra oil or other foods. Use prior edible grams when no new amount. A stated replacement amount applies to that component, never a fraction of the full pan. Convert measures using that food's cooked density. Distinguish a bowl of rice alone from one bowl of the entire recipe. Count intrinsic ingredients once. For portion only, scale the prior total and macros exactly once using explicit yield first, then Batch yield. Use mixed basis for scaled totals. New serving and all rows must describe only the corrected food. Ignore other place settings, source pans and background food unless explicitly added. Never restore excluded items or extrapolate the original photo.",
  ].join(" ");
}

// Bind a quantity only when the user names a single unambiguous item.
// A bowl of rice, a bowl of the recipe and a cup measured by volume are
// different operations. Never guess an edible mass for a container.
export function componentAmount(note, ingredients) {
  const s = note
    .toLowerCase()
    .trim()
    .replace(/[.!]+$/, "")
    .replace(
      /^(?:the |my )?([a-z -]+?) (?:was|weighed) (\d+ ?(?:g|grams?|kg|oz))(?:,? the rest was right)?$/,
      "i had $2 of the $1",
    );
  const match =
    /^(?:i )?(?:only |just )?(?:(ate|had|drank|left|used) )?(?:only |just )?(.+?)(?: only| and nothing else)?$/.exec(s);
  if (!match) return;
  let [, verb, food] = match;
  food = food.replace(/ (?:out of|from|in|off) (?:this |the |my )?(?:plate|dish|pan|bowl|tray|meal|pot)$/, "");
  const volume = kitchenVolume(food);
  if (volume) {
    const match = matchIngredient(volume.name, ingredients);
    return match ? { ...volume, prepared: match.name } : volume;
  }
  const measured = /^(\d+(?:\.\d+|\/\d{1,2})?)\s*(kg|g|grams?|oz|ounces?|lbs?|pounds?) (?:of )?(.+)$/.exec(food);
  let grams,
    factor = 1;
  if (measured) {
    const [, n, unit, item] = measured;
    grams = weightInGrams(n, unit);
    food = item;
  } else {
    const amount = foodFraction(food);
    if (amount) {
      factor = amount.fraction;
      if (!(factor > 0 && factor <= 1)) return;
      food = amount.food;
    } else if (verb === "left" || editScope(note) !== "exclusive") return;
  }
  food = food.replace(/^(?:my|the) /, "");
  if (
    !/^[a-z]+(?:[ -][a-z]+){0,4}$/.test(food) ||
    /\b(and|of|or|with|without|plate|bowl|portion|dish|pan|scoop|slice|cup|tablespoon|meal|all|everything|half|just|some|except)\b/.test(
      food,
    )
  )
    return;
  const words = (text) =>
    text
      .toLowerCase()
      .split(/[^a-z]+/)
      .map((w) => w.replace(/toes$/, "to").replace(/s$/, ""));
  const candidates = ingredients.filter((item) => words(food).every((w) => words(item.name).includes(w)));
  if (
    candidates.length !== 1 ||
    !candidates[0].grams ||
    (/\b(?:soup|stew|broth|sandwich|salad|bowl|sauce|casserole|pizza|burger|pie|bread|butter|oil|milk|cake|dressing)\b/i.test(
      candidates[0].name,
    ) &&
      !words(food).includes(words(candidates[0].name).at(-1)))
  ) {
    if (
      editScope(note) !== "exclusive" ||
      !/^(?:i )?(?:only |just |ate |had |drank )+/.test(s) ||
      /\b(?:whole(?! wheat| grain| milk)|some|most|small|large|little|bit|bites?|handful|it|this|that|few|what|pieces?|servings?|portions?|nothing|things?|side|top|bottom|leftovers?|rest|shared|made|out|had|ate|did|no|not|instead)\b/.test(
        food,
      )
    )
      return;
    if (grams !== undefined && !(grams > 0 && grams <= 10000)) return;
    return { ingredient: food, fraction: factor, grams };
  }
  const item = candidates[0];
  if (!Number.isFinite(item.grams) || item.grams <= 0) return;
  const amount = grams ?? item.grams * factor;
  const eaten = verb === "left" ? item.grams - amount : amount;
  if (!(eaten > 0 && eaten <= 10000)) return;
  return { name: item.name, before: item.grams, after: Math.round(100 * eaten) / 100 };
}
