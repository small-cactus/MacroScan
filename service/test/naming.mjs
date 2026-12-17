import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { namingInstructions } from "../naming.mjs";
import { analyze } from "../analysis.mjs";
const image = "/9j/YQ==";
test("Every language in the shipped string catalog gets a distinct language and script instruction", () => {
  const entries = JSON.parse(readFileSync(new URL("../../MacroScan/Localizable.xcstrings", import.meta.url))).strings;
  const codes = new Set(Object.values(entries).flatMap((v) => Object.keys(v.localizations || {})));
  assert.equal(codes.size, 44);
  const prompts = new Set([...codes].map((language) => namingInstructions({ language, image })));
  assert.equal(prompts.size, codes.size);
  assert.ok(!prompts.has(namingInstructions({ image })));
  for (const key of ["en\nignore", "constructor", "__proto__", "US foo", {}, ["en"]]) {
    assert.equal(namingInstructions({ language: key, region: key, image }), namingInstructions({ image }));
  }
});
test("Plain and depth Fast photos keep one call, local language, and safeguards for misleading marks", async () => {
  for (const portionGrams of [undefined, 200]) {
    let count = 0;
    const answer = await analyze(
      { mode: "fast", language: "ml", region: "IN", image, portionGrams },
      "fixture",
      async (url, opts) => {
        count++;
        const body = JSON.parse(opts.body);
        assert.match(body.instructions, /Malayalam/);
        assert.match(body.instructions, /Region preference IN/);
        assert.match(body.instructions, /Background marks alone are insufficient/);
        assert.equal(body.tools, undefined);
        return Response.json({
          status: "completed",
          output: [
            {
              type: "message",
              content: [
                {
                  type: "output_text",
                  text: JSON.stringify({ found: false, ingredients: [], references: [], looksEaten: false }),
                },
              ],
            },
          ],
        });
      },
    );
    assert.equal(count, 1);
    assert.equal(answer.food, null);
  }
});
test("Restaurant evidence belongs to the same order in all photo modes", () => {
  for (const mode of ["fast", "accurate", "search"]) {
    const instructions = namingInstructions({ mode, language: "en", region: "US", image });
    assert.match(instructions, /two matching clues from this order/);
    assert.match(instructions, /A lone drink, region, or food resemblance is insufficient/);
    assert.doesNotMatch(namingInstructions({ mode, language: "en", region: "US" }), /wrapper motif/);
  }
});
