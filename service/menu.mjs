import { Buffer } from "node:buffer";
import catalog from "./menu-data.json" with { type: "json" };

// Public vocabulary only. No raw model string, restaurant address, order
// number, customer identity, notes or image can become a query or URL.
const chains = [
  "Chick-fil-A",
  "Taco Bell",
  "Five Guys",
  "McDonald's",
  "Wendy's",
  "Burger King",
  "Chipotle",
  "Panda Express",
  "In-N-Out",
  "Whataburger",
  "Jollibee",
  "Subway",
  "Domino's",
  "Starbucks",
  "Dunkin'",
  "Panera Bread",
  "Shake Shack",
  "Raising Cane's",
  "Wingstop",
  "Popeyes",
  "Chili's",
  "Applebee's",
  "Arby's",
  "KFC",
  "Sonic",
  "Pizza Hut",
  "Papa Johns",
  "Little Caesars",
  "Jack in the Box",
  "Culver's",
  "Dairy Queen",
  "Zaxby's",
  "CAVA",
  "Sweetgreen",
  "Jersey Mike's",
  "Jimmy John's",
  "Firehouse Subs",
  "Waffle House",
  "IHOP",
  "Denny's",
  "Texas Roadhouse",
  "Buffalo Wild Wings",
  "Olive Garden",
  "Outback Steakhouse",
  "The Cheesecake Factory",
  "P.F. Chang's",
  "Del Taco",
  "Qdoba",
  "Moe's Southwest Grill",
  "Chipotle Mexican Grill",
  "Tropical Smoothie Cafe",
  "Tim Hortons",
  "Pret A Manger",
  "Nando's",
  "Greggs",
  "Wagamama",
  "PizzaExpress",
  "Chip City",
  "Crumbl",
  "Cook Out",
  "Cheddar's",
  "Bojangles",
  "Wawa",
  "Pei Wei",
  "First Watch",
  "Bahama Breeze",
  "El Pollo Loco",
  "Checkers",
  "Red Robin",
  "Dutch Bros",
  "Panda Inn",
  "Pollo Tropical",
  "Chipotle Mexican Grill",
  "Dave's Hot Chicken",
  "Jamba",
  "Einstein Bros Bagels",
  "Just Salad",
  "Shake Smart",
  "MOD Pizza",
  "Blaze Pizza",
  "Habit Burger",
  "Smashburger",
  "Taco John's",
  "Culvers",
  "White Castle",
  "Steak 'n Shake",
  "Wienerschnitzel",
  "Hungry Jack's",
  "A&W",
  "Baskin-Robbins",
  "Sbarro",
  "Costa Coffee",
  "Pret",
  "Jersey Mike's Subs",
  "Hardee's",
  "Carl's Jr.",
  "Taco Cabana",
  "Tijuana Flats",
  "McAlister's Deli",
  "Potbelly",
  "Fazoli's",
  "Freddy's",
  "The Halal Guys",
  "Church's Chicken",
  "Teriyaki Madness",
  "Portillo's",
];
const specials = [
  "Big Mac",
  "Quarter Pounder with Cheese",
  "Double Quarter Pounder with Cheese",
  "McChicken",
  "McDouble",
  "McNuggets",
  "Filet-O-Fish",
  "Whopper",
  "Baconator",
  "Dave's Single",
  "Double-Double",
  "Animal Style Fries",
  "ShackBurger",
  "Orange Chicken",
  "Honey Walnut Shrimp",
  "Broccoli Beef",
  "Chow Mein",
  "Chicken Burrito Bowl",
  "Chicken Bowl",
  "Steak Bowl",
  "Chicken Burrito",
  "Chicken Sandwich",
  "Chicken Tenders",
  "Chicken Wings",
  "Cheeseburger",
  "Fries",
  "Caesar Salad",
  "Pepperoni Pizza",
  "Cheese Pizza",
  "Fried Rice",
  "Butter Chicken",
  "Pad Thai",
  "Chicken Tikka Masala",
  "Garlic Naan",
  "Spicy Tuna Roll",
  "California Roll",
  "Chicken Teriyaki",
  "Chicken Shawarma",
  "Chicken Kebab",
  "Pho",
  "Ramen",
  "Margherita Pizza",
  "Caramel Macchiato",
  "Iced Latte",
  "Cold Brew",
  "Flat White",
  "Chicken Nuggets",
  "Club Sandwich",
  "Chicken Alfredo",
  "Fettuccine Alfredo",
  "Fried Chicken",
  "Chicken Salad",
  "Burrito Bowl",
  "Falafel Bowl",
  "Gyro",
  "Chicken Platter",
];
const key = (s) => (typeof s === "string" ? s.toLowerCase().replace(/[^a-z0-9]+/g, "") : "");
const clean = (s, brand) => key(s).replace(new RegExp("^" + key(brand)), "");
export const itemSchema = {
  type: "object",
  additionalProperties: false,
  required: ["restaurant", "item", "confidence", "singleStandard"],
  properties: {
    restaurant: { type: "string", maxLength: 60 },
    item: { type: "string", maxLength: 90 },
    confidence: { type: "integer", minimum: 0, maximum: 100 },
    singleStandard: { type: "boolean" },
  },
};
const bbox = {
  type: "object",
  additionalProperties: false,
  required: ["left", "top", "right", "bottom"],
  properties: Object.fromEntries(
    ["left", "top", "right", "bottom"].map((k) => [k, { type: "integer", minimum: 0, maximum: 100 }]),
  ),
};
export const displaySchema = {
  anyOf: [
    { type: "null" },
    {
      type: "object",
      additionalProperties: false,
      required: ["scene", "match", "thumbnail"],
      properties: {
        scene: { type: "string", enum: ["order", "poor"] },
        match: itemSchema,
        thumbnail: { anyOf: [{ type: "null" }, bbox] },
      },
    },
  ],
};
// US packaging guide for breaded nuggets, not grilled tubs or strips.
// https://sites.google.com/view/chick-fil-a-houma-fsr/training/training-boh/secondary
export const packagePrompt =
  "Inventory every distinct package separately before adding. Compare outer panel color, carton dimensions, printing, fill, layers and size codes. Same logo or food does NOT imply same size. For full cartons the top layer undercounts hidden pieces, so prefer a verified size mapping over a rough visual count. Trust stated portions, printed counts and clearly countable contents over packaging. Do not infer a count from color alone. For stacked intact portions allow for hidden pieces. Count loose pieces from a box only once. Put each size and the sum in the serving or ingredient description, even when combining rows. Do not assume identical boxes, sauce use or leftovers.";

// Preverified lookup also available to single-pass Fast, without another request.
const nuggetFacts = catalog.filter((r) => r.brand === "Chick-fil-A" && /^\d+ ct Nuggets$/.test(r.name));
export const usPackageGuide =
  "US Chick-fil-A breaded nuggets only: standard large solid red carton usually 12, medium white carton with red logo 8. Compare the outside, not inner lid or red logo. One of each means 12+8=20 if intact. Exclude grilled, strips, small kids or promotional packs from this color rule. Per box, count:g/kcal/protein/carbs/fat/sodium mg, fiber 0: " +
  nuggetFacts
    .map((r) => r.name.split(" ")[0] + ":" + [r.grams, r.kcal, r.protein, r.carbs, r.fat, r.sodium].join("/"))
    .join(", ") +
  ".";

export const menuPrompt =
  "For an identified order start the meal name with the restaurant brand. For order screenshots read purchased lines, quantities, chosen sizes, substitutions and modifiers. Exclude upsells, prices, tax, delivery fees, order status and personal information. Do not assume already eaten. Prefer the restaurant's official nutrition for the exact size to delivery listings. singleStandard=true ONLY for exactly one unmodified standard item at its default size, no combo, sides, substitutions, shared portions or extras. Use canonical public restaurant and menu item names only, no addresses or private text. For display return null for normal photos, ambiguity, multiple items, text-only receipts without a clear restaurant or any mismatch. Only for a screenshot or very poor image with an unmistakable exact menu item, give its restaurant, precise item and identity confidence 0-100. For an order with a clear thumbnail of just that dish, give its tight percent bounds from the top left of the full photo, excluding all text and icons. Otherwise thumbnail=null.";
export function resolveMenu(match) {
  if (!match || !Number.isInteger(match.confidence) || match.confidence < 92 || match.confidence > 100) return;
  const restaurant = chains.find((c) => key(c) === key(match.restaurant));
  if (!restaurant) return;
  let item = clean(match.item, restaurant);
  if (restaurant === "Chick-fil-A") {
    const normalized = item.replace("chickfila", "").replace("chicken", "").replace("breaded", "").replace("fried", "");
    const size =
      normalized.match(/^(8|12|30)(?:ct|count|pc|pieces?)?((?:grilled)?nuggets)$/) ??
      normalized.match(/^((?:grilled)?nuggets)(8|12|30)(?:ct|count|pc|pieces?)?$/);
    if (size) {
      item = size[1].endsWith("nuggets") ? size[2] + "ct" + size[1] : size[1] + "ct" + size[2];
    } else if (["nuggets", "grillednuggets"].includes(normalized)) {
      return { restaurant, name: normalized === "nuggets" ? "Nuggets" : "Grilled Nuggets" };
    }
  }
  if (restaurant === "Chick-fil-A" && ["mediumwafflefries", "mediumwafflepotatofries", "wafflefries"].includes(item))
    item = "wafflepotatofries";
  if (!item) return;
  const record = catalog.find((r) => r.brand === restaurant && clean(r.name, restaurant) === item);
  const name = record?.name ?? specials.find((s) => key(s) === item);
  return { restaurant, name, record };
}
export function orderContext(order, refs, region) {
  if (
    !order ||
    !["DoorDash", "Uber Eats", "Grubhub", "menu", "packaging"].includes(order.platform) ||
    !Array.isArray(order.items)
  )
    return;
  const verified = order.items.slice(0, 6).map(resolveMenu).filter(Boolean);
  const names = verified.map(({ restaurant, name }) =>
    name && key(name).startsWith(key(restaurant)) ? name : [restaurant, name].filter(Boolean).join(" "),
  );
  const facts = [];
  // Package rows are alternative sizes, never extra portions. Do not anchor
  // a photograph to the default menu size before evaluating the actual boxes.
  const choices = new Set();
  for (const { restaurant, name, record } of verified) {
    if (order.platform === "packaging" && restaurant === "Chick-fil-A" && name?.endsWith("Nuggets")) {
      for (const option of catalog)
        if (
          option.brand === restaurant &&
          option.name.endsWith("Nuggets") &&
          option.name.includes("Grilled") === name.includes("Grilled")
        )
          choices.add(option);
    } else if (record) choices.add(record);
  }
  for (const record of choices) {
    if (!record || (region && region !== "US") || !record.kcal) continue;
    const { image, page, ...nutrition } = record;
    const id = -(refs.size + 1);
    refs.set(id, { url: page, title: record.brand + " · " + record.name });
    facts.push({ ...nutrition, id });
  }
  return { platform: order.platform, names, facts };
}
export const orderSchema = {
  anyOf: [
    { type: "null" },
    {
      type: "object",
      additionalProperties: false,
      required: ["platform", "items"],
      properties: {
        platform: { type: "string", enum: ["DoorDash", "Uber Eats", "Grubhub", "menu", "packaging"] },
        items: { type: "array", maxItems: 6, items: itemSchema },
      },
    },
  ],
};
export function photoMatch(display) {
  if (
    !display ||
    !["order", "poor"].includes(display.scene) ||
    display.match?.confidence < 97 ||
    display.match?.singleStandard !== true
  )
    return;
  const found = resolveMenu(display.match);
  if (!found?.name) return;
  return found;
}
export function thumbnailBox(display) {
  if (
    display?.scene !== "order" ||
    !display.thumbnail ||
    display.match?.singleStandard !== true ||
    !Number.isInteger(display.match.confidence) ||
    display.match.confidence < 97 ||
    display.match.confidence > 100 ||
    !display.match.item?.trim() ||
    !display.match.restaurant?.trim()
  )
    return;
  const box = display.thumbnail;
  const values = ["left", "top", "right", "bottom"].map((k) => box[k]);
  if (!values.every((v) => Number.isInteger(v) && v >= 0 && v <= 100)) return;
  const [l, t, r, b] = values;
  if (r - l < 10 || b - t < 5 || (r - l) * (b - t) > 5500) return;
  return values;
}
export async function fetchPicture(record, fetcher, signal) {
  // Only static first-party item URLs from the reviewed catalog. Do not
  // follow redirects, forward authorization, or send user-controlled data.
  if (!catalog.includes(record)) return;
  const limit = 650000;
  try {
    const timer = AbortSignal.timeout(1700);
    const res = await fetcher(record.image, {
      redirect: "manual",
      headers: { "User-Agent": "MealAnalyzer/1.0" },
      signal: signal ? AbortSignal.any([timer, signal]) : timer,
    });
    if (
      !res.ok ||
      !/^image\/(png|jpeg|webp)\b/i.test(res.headers.get("content-type")) ||
      Number(res.headers.get("content-length")) > limit
    ) {
      await res.body?.cancel();
      return;
    }
    const reader = res.body.getReader(),
      chunks = [];
    let length = 0;
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      length += value.byteLength;
      if (length > limit) {
        await reader.cancel();
        return;
      }
      chunks.push(value);
    }
    const data = Buffer.concat(chunks);
    if (
      length < 512 ||
      !(
        data.readUInt16BE(0) === 0xffd8 ||
        data.readUInt32BE(0) === 0x89504e47 ||
        data.toString("ascii", 8, 12) === "WEBP"
      )
    )
      return;
    return { data: data.toString("base64"), source: record.page };
  } catch {
    return;
  }
}
