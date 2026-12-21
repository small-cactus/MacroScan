import { compactPortionRequest, expandPortionResult } from "../portion-evidence.mjs";

// Frozen v3 experiment. No network, keys, customer data, or production routing.
// Only use on the benchmark's unmasked, single-image Fast requests.
const efforts = new Map([
  ["gpt-6.1-terra", "none"],
  ["gpt-6.2-sol", "low"],
  ["gpt-6-luna", "none"],
  ["gpt-6.3-astra", "low"],
]);

export function fastTrial(source, model, grams) {
  const content = source.input?.[0]?.content;
  const meta = JSON.parse(content?.[0]?.text ?? "{}");
  if (
    !efforts.has(model) ||
    source.store !== false ||
    source.tools ||
    source.input?.length !== 1 ||
    content?.length !== 2 ||
    content[1]?.type !== "input_image" ||
    content[1].detail !== "auto" ||
    meta.photo !== "full view" ||
    meta.product !== null ||
    meta.hint ||
    meta.description ||
    meta.usda?.length !== 0
  )
    throw Error("Expected a plain Fast benchmark photo");
  if (grams !== undefined && (!Number.isSafeInteger(grams) || grams < 10 || grams > 10000 || grams % 10))
    throw Error("Expected a predicted weight rounded to 10 g");

  const body = structuredClone(source);
  body.model = model;
  body.reasoning = { effort: efforts.get(model) };
  body.max_output_tokens = 1900;
  compactPortionRequest(body);
  if (grams !== undefined) {
    body.input[0].content[0].text = JSON.stringify({ photo: "full view", approximateEdibleGrams: grams });
    body.instructions +=
      "\nAn independent visual estimator suggests approximate total grams of edible food. It can be off by 30% or more. Combine with your own estimate, favor visible counts and labels and ignore it when implausible or multiple dishes compete. Never mention the estimator.";
  }
  return body;
}

export const expandTrialResult = expandPortionResult;
