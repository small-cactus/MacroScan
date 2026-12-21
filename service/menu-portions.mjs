// US serving references checked 2026-12-21. Keep these separate from the
// thumbnail catalog. All strings sent to the estimator come from this file.
// Rows are one portion, kcal, protein, carbs, fat, fiber (g) and sodium (mg).
// An absent nutrient is unknown. Never fill it with zero.
const chipotle = "https://www.chipotle.com/content/dam/chipotle/menu/nutrition/US-Nutrition-Facts-Paper-Menu-3-2025.pdf";
const panda = "https://www.pandaexpress.com/nutritioninformation";
const inNOut = "https://www.in-n-out.com/docs/default-source/downloads/nutrition_info.pdf";
const burgers = "https://www.fiveguys.com/menu/burgers/";
const fries = "https://www.fiveguys.com/wp-content/uploads/2025/07/five-guys-us-nutrition-allergen-guide-english-1-final.pdf";
const mcd = "https://www.mcdonalds.com/us/en-us/product/";

const token = (value) => typeof value === "string" && value.length <= 100
  ? value.toLowerCase().replace(/[®™'’]/g, "").replace(/[-.\s]+/g, " ").trim()
  : "";
const restaurants = new Map();
const servings = new Map();
function menu(brand, page, entries, alias) {
  restaurants.set(token(brand), brand);
  if (alias) restaurants.set(token(alias), brand);
  const catalog = servings.get(brand) ?? new Map();
  for (const [names, portion, kcal, protein, carbs, fat, fiber, sodium] of entries) {
    const [name, ...other] = names.split("|");
    const entry = { brand, name, portion, kcal, protein, carbs, fat, fiber, sodium, page };
    for (const label of [name, ...other]) catalog.set(token(label), entry);
  }
  servings.set(brand, catalog);
}

menu("Chipotle", chipotle, [
  ["Chicken|grilled chicken", "4 oz", 180, 32, 0, 7, 0, 310],
  ["Steak", "4 oz", 150, 21, 1, 6, 1, 330],
  ["Carnitas", "4 oz", 210, 23, 0, 12, 0, 450],
  ["Barbacoa|beef barbacoa", "4 oz", 170, 24, 2, 7, 1, 530],
  ["Sofritas", "4 oz", 150, 8, 9, 10, 3, 560],
  ["Cilantro lime white rice|white rice", "4 oz", 210, 4, 40, 4, 1, 350],
  ["Cilantro lime brown rice|brown rice", "4 oz", 210, 4, 36, 6, 2, 190],
  ["Black beans", "4 oz", 130, 8, 22, 1.5, 7, 210],
  ["Pinto beans", "4 oz", 130, 8, 21, 1.5, 8, 210],
  ["Fajita vegetables|fajita veggies", "2 oz", 20, 1, 5, 0, 1, 150],
  ["Fresh tomato salsa|pico de gallo", "4 oz", 25, 0, 4, 0, 1, 550],
  ["Roasted chili corn salsa|corn salsa", "4 oz", 80, 3, 16, 1.5, 3, 330],
  ["Tomatillo green chili salsa|green chili salsa|tomatillo green salsa", "2 fl oz", 15, 0, 4, 0, 0, 260],
  ["Tomatillo red chili salsa|red chili salsa|tomatillo red salsa", "2 fl oz", 30, 0, 4, 0, 1, 500],
  ["Cheese|shredded cheese", "1 oz", 110, 6, 1, 8, 0, 190],
  ["Sour cream", "2 oz", 110, 2, 2, 9, 0, 30],
  ["Guacamole|guac", "4 oz topping or side", 230, 2, 8, 22, 6, 370],
  ["Large guacamole|large guac", "8 oz", 460, 4, 16, 44, 12, 740],
  ["Queso Blanco topping|queso topping", "2 oz topping", 120, 5, 4, 9, 0, 250],
  ["Side of Queso Blanco|side of queso", "4 oz side", 240, 10, 7, 18, 0, 490],
  // The large portion lists fiber as less than 1 g.
  ["Large Queso Blanco|large queso", "8 oz", 480, 20, 14, 37, undefined, 980],
  ["Supergreens Salad Mix|supergreens", "3 oz", 15, 1, 3, 0, 2, 15],
  ["Chipotle Honey Vinaigrette|honey vinaigrette", "2 fl oz", 220, 1, 18, 16, 1, 850],
  ["Burrito flour tortilla|burrito tortilla", "1 burrito wrap", 320, 8, 50, 9, 3, 600],
  ["Chips|regular chips|tortilla chips", "4 oz regular bag", 540, 7, 73, 25, 7, 390],
  ["Large chips", "6 oz bag", 810, 11, 110, 38, 11, 590],
], "Chipotle Mexican Grill");
menu("Panda Express", panda, [
  ["Orange Chicken|the original orange chicken|original orange chicken", "6.2 oz", 560, 19, 63, 25, 1, 1000],
  ["Chow Mein", "12 oz full side", 520, 14, 89, 12, 5, 1040],
  ["Fried Rice", "12 oz full side", 610, 15, 109, 13, 3, 810],
  ["White Steamed Rice|steamed white rice|white rice", "12 oz full side", 570, 11, 129, 0, 0, 0],
  ["Super Greens side|side of super greens", "10 oz full side", 180, 8, 17, 9, 8, 660],
  ["Grilled Teriyaki Chicken|teriyaki chicken", "6.1 oz", 280, 38, 13, 9, 0, 610],
  ["Kung Pao Chicken", "6.7 oz", 270, 20, 16, 14, 2, 1300],
  ["Beijing Beef", "5.6 oz", 480, 14, 46, 27, 2, 600],
  ["Broccoli Beef|beef and broccoli", "6.3 oz", 190, 17, 14, 7, 2, 600],
  ["Honey Walnut Shrimp", "4.4 oz", 340, 13, 28, 20, 1, 790],
  ["Cream Cheese Rangoon|cream cheese rangoons", "3 pieces (2.4 oz)", 190, 5, 24, 8, 2, 180],
  ["Vegetable Spring Roll|vegetable spring rolls", "2 rolls (3.5 oz)", 240, 4, 24, 14, 2, 560],
]);
menu("In-N-Out", inNOut, [
  ["Hamburger", "1 with onion & spread (209 g)", 360, 16, 38, 16, 2, 670],
  ["Cheeseburger", "1 with onion & spread (229 g)", 430, 20, 40, 21, 2, 1080],
  ["Double-Double|double double burger", "1 with onion & spread (287 g)", 610, 34, 42, 34, 2, 1670],
  ["Protein Style Hamburger|hamburger protein style", "1 lettuce wrap (211 g)", 210, 12, 9, 14, 2, 390],
  ["Protein Style Cheeseburger|cheeseburger protein style", "1 lettuce wrap (231 g)", 280, 16, 11, 19, 2, 800],
  ["Protein Style Double-Double|double double protein style", "1 lettuce wrap (289 g)", 460, 30, 12, 32, 2, 1390],
  ["French Fries|fries", "125 g plain", 360, 6, 49, 15, 6, 150],
], "In-N-Out Burger");
menu("Five Guys", burgers, [
  ["Hamburger", "1 before toppings", 840],
  ["Little Hamburger", "1 before toppings", 540],
  ["Cheeseburger", "1 before toppings", 980],
  ["Little Cheeseburger", "1 before toppings", 610],
  ["Bacon Burger", "1 before toppings", 920],
  ["Little Bacon Burger", "1 before toppings", 620],
  ["Bacon Cheeseburger", "1 before toppings", 1060],
  ["Little Bacon Cheeseburger", "1 before toppings", 690],
]);
menu("Five Guys", fries, [
  ["Little Fries|little five guys style fries", "227 g", 526, 8, 72, 23, 8, 531],
  ["Regular Fries|regular five guys style fries", "411 g", 953, 15, 131, 41, 15, 962],
  ["Large Fries|large five guys style fries", "567 g", 1314, 20, 181, 57, 21, 1327],
  // Fat grams conflict with calories from fat for this size. Skip that value
  // and both Mini rows until the conflicting portions in the guide agree.
  ["Little Cajun Fries", "232 g", 540, 8, 75, undefined, 8, 862],
  ["Regular Cajun Fries", "416 g", 967, 15, 134, 41, 15, 1293],
  ["Large Cajun Fries", "572 g", 1328, 20, 184, 57, 21, 1658],
]);
for (const [name, slug, kcal, protein] of [
  ["Big Mac", "big-mac", 580, 25],
  ["McDouble", "mcdouble", 390],
  ["Quarter Pounder with Cheese", "quarter-pounder-with-cheese", 520],
  ["Double Quarter Pounder with Cheese", "double-quarter-pounder-with-cheese", 740],
]) menu("McDonald's", mcd + slug + ".html", [[name, "1 sandwich", kcal, protein]]);
const counts = [[4, 170, 9], [6, 250, 14], [10, 410, 23], [20, 830, 46], [40, 1650, 92]];
for (const [count, kcal, protein] of counts) {
  menu("McDonald's", mcd + "chicken-mcnuggets-" + count + "-piece.html",
    [[count + " pc Chicken McNuggets", count + " pieces without sauce", kcal, protein]]);
}

// A menu thumbnail often uses one default serving. It cannot establish the
// size of a photographed carton. Keep these rates separate from image matching.
// Source for all rows: the US nutrition table, checked 2026-12-21.
// Serving, grams, kcal, protein, carbohydrate, fat, fiber, sodium.
const chickFilA = "Chick-fil-A";
const packets = new Map();
function registerSizes(labels, sizes) {
  const [name, ...aliases] = labels.split("|");
  const options = sizes.map(([size, grams, kcal, protein, carbs, fat, fiber, sodium]) => ({
    brand: chickFilA, name: size ? size + " " + name : name, portion: grams + " g",
    kcal, protein, carbs, fat, fiber, sodium, page: "https://www.chick-fil-a.com/nutrition-allergens",
  }));
  for (const label of [name, ...aliases]) {
    if (sizes.length > 1) packets.set(token(label), options);
    for (const [i, [size]] of sizes.entries()) {
      const row = [options[i]];
      packets.set(token(size + " " + label), row);
      packets.set(token(label + " " + size), row);
      if (size.endsWith(" ct")) packets.set(token(size.slice(0, -3) + " " + label), row);
      if (!size) packets.set(token(label + " packet"), row);
    }
  }
}
registerSizes("Waffle Potato Fries|waffle fries|fries", [
  ["Small", 96, 320, 4, 35, 19, 4, 190],
  ["Medium", 125, 420, 5, 45, 24, 5, 240],
  ["Large", 179, 600, 7, 65, 35, 7, 340],
]);
registerSizes("Hash Browns", [
  ["Small", 77, 270, 3, 23, 18, 3, 440],
  ["Large", 121, 420, 4, 35, 29, 4, 700],
]);
registerSizes("Fruit Cup", [
  ["Small", 107, 60, 1, 14, 0, 2, 0],
  ["Medium", 125, 70, 1, 16, 0, 2, 0],
  ["Large", 215, 120, 1, 28, 0, 4, 0],
]);
registerSizes("Mac & Cheese|mac and cheese", [
  ["Small", 136, 270, 12, 17, 17, 2, 710],
  ["Medium", 227, 450, 20, 28, 29, 3, 1190],
]);
registerSizes("Chicken Noodle Soup", [
  ["Cup", 252, 190, 11, 27, 4.5, 2, 1290],
  ["Bowl", 476, 320, 20, 42, 8, 3, 2280],
]);
registerSizes("Chick-n-Strips|chicken strips", [
  ["2 ct", 91, 200, 19, 11, 9, 0, 580],
  ["3 ct", 136, 310, 29, 16, 14, 0, 870],
  ["4 ct", 181, 410, 39, 22, 19, 0, 1150],
  ["10 ct", 452, 1020, 96, 54, 46, 0, 2870],
]);
registerSizes("Chick-n-Minis", [
  ["4 ct", 127, 360, 20, 41, 13, 2, 1060],
  ["10 ct", 318, 910, 49, 103, 34, 6, 2640],
]);
// Kids' entrées exclude sides and drinks. Require an explicit five count.
registerSizes("Nuggets|chicken nuggets|breaded nuggets|breaded chicken nuggets", [["5 ct", 71, 160, 17, 7, 7, 0, 760]]);
registerSizes("Grilled Nuggets|grilled chicken nuggets", [["5 ct", 59, 80, 16, 1, 2, 0, 270]]);
// Only a named dipping packet qualifies. A generic sauce cup could contain anything.
registerSizes("Chick-fil-A Sauce", [["", 28, 140, 0, 6, 13, 0, 170]]);
registerSizes("Spicy Chick-fil-A Sauce", [["", 28, 130, 0, 6, 12, 0, 210]]);
registerSizes("Barbeque Sauce|barbecue sauce|bbq sauce", [["", 28, 45, 0, 11, 0, 0, 200]]);
registerSizes("Garden Herb Ranch Sauce", [["", 21, 100, 0, 1, 11, 0, 170]]);
registerSizes("Honey Mustard Sauce", [["", 28, 50, 0, 11, 0, 0, 160]]);
registerSizes("Polynesian Sauce", [["", 28, 110, 0, 14, 6, 0, 210]]);
registerSizes("Sweet & Spicy Sriracha Sauce|sweet and spicy sriracha sauce", [["", 28, 45, 0, 11, 0, 0, 380]]);
registerSizes("Zesty Buffalo Sauce", [["", 21, 25, 0, 1, 2.5, 0, 570]]);
registerSizes("Honey Roasted BBQ Sauce", [["", 12, 60, 0, 3, 5, 0, 75]]);

function confirmed(items, accepts) {
  return Array.isArray(items) && items.length > 0 && items.length <= 6 &&
    items.every(item => accepts(item?.restaurant) &&
      typeof item?.item === "string" && item.item.trim() && item.item.length <= 90 &&
      Number.isInteger(item.confidence) && item.confidence >= 92 && item.confidence <= 100);
}

export function packageOptions(order, region) {
  if (region !== "US" || !confirmed(order?.items, brand => token(brand).replaceAll(" ", "") === "chickfila")) return;
  const groups = order.items.map(({ item }) => {
    if (item.trimStart().startsWith("-")) return;
    const label = token(item).replace(/\bchickfila\b/g, "chick fil a")
      .replace(/\b(\d+) ?(?:pcs?|pieces?|ct|count)\b/g, "$1 ct")
      .replace(/^(cup|bowl) of /, "$1 ");
    return packets.get(label) ?? packets.get(label.replace(/^((?:small|medium|large|cup|bowl|\d+(?: ct)?) )?chick fil a /, "$1"));
  });
  // Share repeated rates. Prioritize explicit servings, then whole sets of
  // alternatives. Never truncate a range and leave a misleading default.
  const selected = new Set(groups.filter(group => group?.length === 1).flat());
  return groups.map(group => {
    if (!group || group.length === 1) return group;
    if (selected.size + group.filter(option => !selected.has(option)).length > 8) return [];
    for (const option of group) selected.add(option);
    return group;
  });
}

// Only local exact matches can nominate a reference. Do not put a model's
// order text or food queries into a reference, URL or public search term.
export function menuPortions(order, foods, region) {
  const items = order?.items;
  if (region !== "US" || !Array.isArray(items)) return [];
  const brand = restaurants.get(token(items[0]?.restaurant));
  if (!brand || !confirmed(items, name => restaurants.get(token(name)) === brand)) return [];
  const catalog = servings.get(brand), matches = new Set();
  const add = (name) => {
    const row = catalog.get(name);
    if (row) matches.add(row);
  };
  let assembled = false;
  for (const { item, restaurant } of items) {
    const raw = token(item), prefix = token(restaurant) + " ";
    const name = raw.startsWith(prefix) ? raw.slice(prefix.length) : raw;
    add(name);
    if (brand === "McDonald's") {
      const size = name.match(/^(4|6|10|20|40) ?(?:(?:pcs?|ct|pieces?|count) )?(?:chicken )?mcnuggets$/)
        ?? name.match(/^(?:chicken )?mcnuggets (4|6|10|20|40)(?: ?(?:pcs?|ct|pieces?|count))?$/);
      if (size) add(size[1] + " pc chicken mcnuggets");
      else if (order.platform === "packaging" && /^(?:chicken )?mcnuggets$/.test(name)) {
        for (const [n] of counts) add(n + " pc chicken mcnuggets");
      }
    } else if (brand === "Chipotle") {
      const bowl = name.match(/^(?:(chicken|steak|barbacoa|carnitas|sofritas) )?(burrito bowl|bowl|burrito|salad)$/);
      if (!bowl) continue;
      assembled = true;
      if (bowl[1]) add(bowl[1]);
      if (bowl[2] === "burrito") add("burrito tortilla");
    } else if (brand === "Panda Express" && /^(?:bowl|plate|bigger plate)$/.test(name)) {
      assembled = true;
    }
  }
  // Ingredient queries can describe the contents of a custom order. Never
  // infer a complete recipe or take a full portion of each half-and-half side.
  if (assembled && Array.isArray(foods)) {
    for (const food of foods.slice(0, 6)) {
      const ingredient = token(food);
      // Also recognize named half sides. Their reference is still a full side.
      add(brand === "Panda Express" ? ingredient.replace(/^half (?:side of )?/, "") : ingredient);
    }
  }
  return [...matches].slice(0, 8);
}
