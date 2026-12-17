const units = {
  calories: "kcal",
  proteins: "g",
  carbohydrates: "g",
  fats: "g",
  fiber: "g",
  sodium: "mg",
};
const nutrients = Object.keys(units);
const maxPortions = 12;
const portionTool = {
  type: "function",
  name: "scale_portions",
  strict: true,
  description:
    "Calculate nutrient totals from edible grams and per-100 g records. Use only IDs from lookup_foods or 0 for the matched barcode. A null total means incomplete data.",
  parameters: {
    type: "object",
    properties: {
      portions: {
        type: "array",
        minItems: 1,
        maxItems: maxPortions,
        items: {
          type: "object",
          properties: {
            id: { type: "integer", minimum: 0 },
            grams: { type: "number", exclusiveMinimum: 0 },
          },
          required: ["id", "grams"],
          additionalProperties: false,
        },
      },
    },
    required: ["portions"],
    additionalProperties: false,
  },
};
function hasFields(value, fields) {
  return (
    value !== null &&
    typeof value === "object" &&
    !Array.isArray(value) &&
    Object.keys(value).length === fields.length &&
    fields.every((name) => Object.hasOwn(value, name))
  );
}
function scalePortions(args, records) {
  if (!(records instanceof Map) || !hasFields(args, ["portions"])) throw new Error("bad_tool");
  const { portions } = args;
  if (!Array.isArray(portions) || !portions.length || portions.length > maxPortions) throw new Error("bad_tool");
  const ids = new Set();
  const totals = Object.fromEntries(nutrients.map((key) => [key, 0]));
  for (const portion of portions) {
    if (!hasFields(portion, ["id", "grams"])) throw new Error("bad_tool");
    const { id, grams } = portion;
    if (!Number.isSafeInteger(id) || id < 0 || !Number.isFinite(grams) || grams <= 0) throw new Error("bad_tool");
    const row = records.get(id);
    if (
      !Array.isArray(row) ||
      row.length !== nutrients.length + 2 ||
      row[0] !== id ||
      typeof row[1] !== "string" ||
      !row[1].trim()
    )
      throw new Error("bad_tool");
    ids.add(id);
    for (const [index, key] of nutrients.entries()) {
      const value = row[index + 2];
      if (value === null) totals[key] = null;
      else if (!Number.isFinite(value) || value < 0) throw new Error("bad_tool");
      else if (totals[key] !== null) {
        totals[key] += (value * grams) / 100;
        if (!Number.isFinite(totals[key])) throw new Error("bad_tool");
      }
    }
  }
  for (const key of nutrients) {
    if (totals[key] !== null) totals[key] = Number(totals[key].toPrecision(8));
  }
  return { totals, units: { ...units }, ids: [...ids] };
}

export { portionTool, scalePortions };
