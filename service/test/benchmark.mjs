import { test } from "node:test";
import assert from "node:assert/strict";
import { fastTrial, expandTrialResult } from "../benchmark/fast-trial.mjs";
function plainPhoto() {
  return {
    store: false,
    input: [
      {
        role: "user",
        content: [
          { type: "input_text", text: JSON.stringify({ product: null, usda: [], photo: "full view" }) },
          { type: "input_image", detail: "auto", image_url: "data:image/jpeg;base64,/9j/YQ==" },
        ],
      },
    ],
    text: {
      format: {
        schema: {
          properties: {
            found: {},
            name: {},
            references: {},
            ingredients: { items: { properties: { name: {}, description: {}, grams: {}, id: {} } } },
          },
        },
      },
    },
  };
}
test("Portion trial passes only one predicted scalar and retains the original control request", () => {
  const photo = plainPhoto();
  const trial = fastTrial(photo, "gpt-6.1-terra", 210);
  assert.deepEqual(photo, plainPhoto());
  assert.equal(trial.store, false);
  assert.equal(trial.reasoning.effort, "none");
  assert.deepEqual(JSON.parse(trial.input[0].content[0].text), { photo: "full view", approximateEdibleGrams: 210 });
  assert.deepEqual(trial.input[0].content[1], photo.input[0].content[1]);
  assert.deepEqual(trial.text.format.schema.required, ["found", "name", "ingredients"]);
  assert.deepEqual(expandTrialResult({ ingredients: [{ name: "peach" }] }), {
    ingredients: [{ name: "peach", id: null }],
    references: [],
    looksEaten: false,
  });
  const control = fastTrial(photo, "gpt-6.2-sol");
  assert.deepEqual(control.input, photo.input);
  assert.doesNotMatch(control.instructions, /independent visual estimator/);
});
test("Portion trial excludes tools, non-photo paths, corrections and malformed estimates", () => {
  for (const grams of [0, 1, -1, "200", NaN, Infinity, 5.3, 10010, null])
    assert.throws(() => fastTrial(plainPhoto(), "gpt-6.2-sol", grams));
  for (const props of [{ store: true }, { tools: [] }, { input: [] }]) {
    assert.throws(() => fastTrial({ ...plainPhoto(), ...props }, "gpt-6.2-sol", 200));
  }
  const photo = plainPhoto();
  photo.input[0].content[1].detail = "high";
  assert.throws(() => fastTrial(photo, "gpt-6.2-sol", 200));
  photo.input[0].content[1].detail = "auto";
  photo.input[0].content[0].text = JSON.stringify({ hint: "half", usda: [], product: null, photo: "full view" });
  assert.throws(() => fastTrial(photo, "gpt-6.2-sol", 200));
});
