# MacroScan scan service

The canonical entry is worker.mjs. Its application modules and USDA SR Legacy reference data were reconciled against the live December 17 baseline (SHA-256 eb4a3cbe470198f9fd5dc7aedc10f84c631920fef4bab11618dfdc5288450e0e), its original deployment notes, and D1 revision 5. The Apple Root CA G3 certificate is public. The JWT dependency is installed from the lockfile. Never check in provider bundles, keys, personal data or customer requests.

## Release

Use Node 22. From the repository root, run `npm ci --prefix service --ignore-scripts`, `node --test service/test/*.mjs`, then the iOS checks. The service tests exercise the same modules that run in production, with a disposable database and fixture provider responses. Use schema.sql only to initialize local D1. Do not run migrations on production for this release.

Copy wrangler.example.json to ignored wrangler.json and fill in the existing D1 binding from the service settings. Use Wrangler 4 with usage reporting disabled. Check that the DB and OPENAI_API_KEY bindings are unchanged and that the Images free plan is active. Never enable paid transformations implicitly. From service run `wrangler versions upload --dry-run`. Record the current version using `wrangler deployments list`, then use `wrangler versions upload --keep-vars`. Verify bindings on the staged version and confirm no intervening deployment before running `wrangler versions deploy VERSION@100%`. Verify health, privacy, support, session, usage, local food math, streamed detailed analysis and deletion using a disposable account and public test images. For rollback redeploy the recorded previous version at 100 percent. Never change the D1 profile as a side effect of a code rollback.

The newest D1 scan_profiles row selects the routes for each scan. The bundled scan-profile.json is the validated fallback. Check configuration changes with checkProfile before adding a new revision. D1 and subscription products are unchanged by this source reconciliation.

Signed App Store downloads get a stable guest identity. Sessions from earlier versions continue working. When no verifiable AppTransaction is available, a new legacy guest can still use the regular daily allowance. Unsigned sessions are not proof against reinstall. Deleting an account removes its server record. Test physical StoreKit receipt eligibility separately from session tests.

Free accounts get three scans per UTC day starting immediately, including at most one Accurate and one Ultra Accurate scan. Legacy Plus keeps 20 per UTC day. Verified Unlimited subscriptions and their active StoreKit trials have no daily cap. Circle to Scan requires Plus or Unlimited. Old introductory counters with activity today are retained until midnight UTC. They contain a single total, so they can include scans from the prior date until that first reset. Provider throttles still apply.

usage-report.sql is an on-demand snapshot from existing D1 quota state. It requires no analytics upload, background polling, or additional writes. Intro bucket totals span the full intro period and are excluded from calendar-day totals. This query cannot measure onboarding abandonment. The source does not establish consent for usage uploads.

## Estimation

The Worker integrates estimator.mjs, portion-evidence.mjs and evidence.mjs with the bundled USDA index, portion arithmetic, validation, schema, Open Food Facts client and response formatter. Keep the wire mode `search` for saved meals, old app installs and quota accounting. The 44 supported app languages are allowlisted. The estimator receives only the selected app language and optional two-letter device region preference for localization. These are never authoritative brand evidence.

Fast uses the local index for explicitly weighed English staples in the English UI and skips inference when all six nutrients are known. Other meals use one inference with local candidates when available. The full serving must match before database arithmetic can replace a model total. A legible label takes precedence. Never interpret missing values as zero.

Accurate targets about ten seconds. Its first call requests one batch of up to six foods, one optional close view, one optional region measurement and menu evidence. The independent macro check starts alongside that call on unmasked plain photos. USDA, image processing, hosted public research and a marketplace check for recognized orders share the same scan. The browser uses the configured text route with a short deadline. The primary estimator uses the Accurate model at low effort and makes one final synthesis. Exact components use local arithmetic. The 21 second inference budget reserves nine seconds for the result. Search failures leave the original and local data available. Ultra Accurate keeps up to seven investigation rounds, nine regular hosted search calls and a 205 second ceiling. Each mode can perform one extra restricted listing lookup when a supported marketplace is recognized.

For unmasked restaurant photos, Accurate and Ultra Accurate can request a packaging lookup in their first investigation. The public search checks brand-specific carton colors, count markings and size codes. The US catalog returns alternative sizes for Chick-fil-A nuggets, never a default eight count. Fast has the same verified US breaded nugget reference in its single call. Compare each box separately, prefer explicit counts and actual labels, and only sum the selected portions. The carton guide is a clue for standard packaging and can vary. [Packaging reference](https://sites.google.com/view/chick-fil-a-houma-fsr/training/training-boh/secondary) and [nutrition table](https://www.chick-fil-a.com/nutrition-allergens).

For restaurant screenshots, menu.mjs builds public search terms only from known chains, dishes, USDA or product names and fixed platforms. No model URL, user image, order text, identifier or free-form note goes to search. The US menu-data.json snapshot of 17 December 2026 pairs first-party public item links with the images referenced on those menus and available standard nutrition. Only bounded image downloads from recorded item URLs are accepted. Recheck against the linked official pages before updating. Generic photos, custom orders and uncertain matches keep the upload. A high-confidence embedded menu thumbnail can also be cropped locally. The user can revert the display photo and corrections always use the original.

For plain 1× camera meals on supported LiDAR devices with iOS 17 or later, the client may attach a rounded `portionGrams` estimate. The phone uses the depth frame from the same still, its focal length, and a Vision feature print. The raw depth frame and feature print stay local. Flat, tilted, poorly sampled, out-of-range and unsupported captures omit the weight estimate. Avoid using weighed-serving arithmetic on this estimate. A mask, correction, barcode, description or invalid value disqualifies the hint. See [calibration](benchmark/README.md).

On eligible shots Fast uses a compact single inference. Accurate checks total grams and macros alongside the lookup plan. Ultra Accurate requests a separate range from a second look at the first investigation. Only numeric evidence from the check enters the Accurate result prompt. The search context never receives these checks or camera metadata.

Before future rollouts test real model tool support, measure per-mode latency and cost with public fixtures, and compare calories and individual macros against weighed meals and printed labels. Do not use mock provider tests as accuracy or speed benchmarks.

## Portions and edit suggestions

Photo estimates cover the food and drinks shown, including visible remainders. Explicit portions, corrections and masks override that default. A photo alone cannot trigger the already-eaten shortcut. The app defaults to the full estimate and suggests three smaller portions. Only an explicit written correction should increase the serving count.

Photo requests with `includeEditClues: true` ask the same estimator for up to two short, ranked alternatives for uncertain food details in `food.details.editClues`. The app passes these on with the summary. Older clients retain their existing output schema.

A photo estimates the full meal. Visual clues describe what is uncertain without guessing consumption. The editor treats homemade, packed, customized and unknown meals as intentionally assembled. It favors meaningful preparation or identity corrections, reserves leftover suggestions for built-in parts and separate bundled sides, and defers to itemized choices over menu photos. Older clues are hypotheses only. These are product heuristics, not measured diner preferences.

With analysis enabled the app prepares up to two optional first-person edits after displaying a successful scan, or on opening Fix estimate for an uncached meal, using authenticated `POST /edit-suggestions`. The body includes only the result name, serving, up to eight ingredient names, the estimate’s short assumption, optional food clues and app language. The app shares in-flight work with the editor and keeps recent suggestions in memory only. This uses the active fast text model once, with no image, browsing, scan reservation or extra work in the scan response. The endpoint throttles independently. If it fails, the manual note and serving controls still work. Portion-only changes and resets use the original totals on the device without spending a scan. Applying a note or ingredient change still requests another scan. Practice runs locally.

## Optional activity stream

All modes can request `Accept: application/x-ndjson` on the same authenticated POST. After validation and one reservation, the stream emits allowlisted stages before a single result or error. With `X-Scan-Title: 1`, a client can also receive one provisional dish title from the leading structured meal output before the final result. Only the full result can change the journal. It has no progress storage, polling, second scan request or analytics. Fast clients without this header keep ordinary JSON. Older detailed clients keep stage-only events. The iOS client also accepts an ordinary JSON reply from an older service. Never send model reasoning, prompts, tool arguments, or user content as status events.

## Photo inspection

Accurate and Ultra Accurate have a request-scoped `view_image` function. The virtual path `meal.jpg` always resolves to the current input, with the user's selection mask already applied. There is no file access, URL loader, image generation, or shell. The first `investigate` can include a close-up in parallel with research. Follow-up views require no new web request. The original stays in context. Edits never replace the saved photo.

With a configured [Cloudflare Images binding](https://developers.cloudflare.com/images/optimization/binding/), use original percentages, then flip, rotate clockwise and zoom up to 3×. Presets adjust brightness, gamma, saturation, contrast and sharpening. Check colors and apparent size on the original. For example, to inspect a sideways nutrition panel, call `view_image` with these arguments.

```json
{"path":"meal.jpg","crop":{"left":40,"top":10,"right":90,"bottom":80},"rotate":90,"flip":"none","zoom":2,"preset":"label"}
```

Without the binding, the tool accepts only path and crop and returns overlapping phone quadrants. On a refused, stalled, malformed or wrong-size transformation, return clearly labeled original tiles if available. Charges can apply even if a transformed output is discarded. Cap view attempts at two for Accurate and four for Ultra Accurate, including inline edits. These caps do not establish monthly free-tier eligibility. Keep the binding disabled until the account's [transformation allowance](https://developers.cloudflare.com/images/pricing/) and real-device capture quality are verified.

Run the optional local pixel suite with Node 22 and sharp installed outside this checkout, using `NODE_PATH=/path/to/node_modules node service/benchmark/test-images.mjs`. It uses synthetic pixels. The adapter in benchmark/local-images.mjs is a reference renderer and never goes into the Worker. Verify the binding separately before deployment. Local emulation can ignore individual transform options.

## Optional camera measurements

On new unmasked camera meals, Accurate and Ultra Accurate can receive an optional `cameraEvidence` object. It is separate from the JPEG. The phone reads only rounded focal length in mm, 35 mm equivalent focal length, aperture, exposure time, ISO and flash-fired state when available. These readings alone cannot determine distance. Ignore missing fields. Gallery, text, selections, barcode, corrections and Fast never carry this object.

When the same still has calibrated, high-quality absolute depth, the phone aligns it with the decoded image using the orientation tag. It sends the Worker at most 192 median Z samples, in 5 mm steps, and effective focal lengths in grid units. Zero means missing. Fewer than 135 usable cells, incompatible aspect or uncertain orientation disable the grid. These checks are separate from the stricter edible-weight gate.

The Worker validates the typed fields. It computes angular field of view, distance quantiles and rough physical frame dimensions at median distance. The primary estimator gets rounded optics and field of view. It can call `measure_region` with a bounding box in original frame percentages after its first investigation. Accurate has one measurement and Ultra Accurate has two within their existing round limits. The grid itself stays in the Worker for that request. Region results describe the rectangle, including background. They do not establish object dimensions, thickness, food volume or exact weight. Never pass camera readings to public search, independent portion checks, client status events, the saved journal or analytics.

Before release, validate capture-to-grid registration and accuracy on real handsets against known dimensions. Confirm that the service, privacy policy, in-app data description and App Store disclosures cover the selected photo, derived measurements, processors and retention. Keep camera dictionaries, identity, timestamps, GPS and raw depth buffers out of requests.
