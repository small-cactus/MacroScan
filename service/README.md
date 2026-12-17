# Scan service candidate

This checkout lacks the original Worker source tree and runbook. Keep the deployed service unchanged until the original source and deployment instructions can be reconciled. No secret or compiled provider code belongs in this repository.

Use Node 22 for the local checks. Run `node --test service/test/*.mjs`. To build the offline candidate run `node service/prepare.mjs /path/to/exported-worker.mjs /tmp/candidate.mjs` with the JavaScript part of the Dec 17 Worker export. The adapter rejects other revisions and existing output files. The generated module includes the existing Apple certificate-chain and ES256 verification code. Never publish the bundle or point a local test at a production database.

For a coordinated rollout, merge access.mjs and the adapter changes into the canonical Worker and run its original tests. Check the database schema accepts the intro counter bucket, verify Apple download and subscription proofs in sandbox and production, and test existing guest and Apple sessions, expiry and account deletion with disposable data. New guest sessions require a signed app transaction. Older clients without this field cannot renew sessions under this policy. Verify a migration plan before deployment. Account deletion deletes server state, and changing Apple accounts gives a distinct identity. Never rely on an installation flag for billing.

The first 24 hours start with the first verified service session. Existing legacy Plus keeps 20 per UTC day. Free use gets three across all modes with the existing one Accurate and one Ultra Accurate sublimits. The separate intro counter prevents crossing the 24-hour boundary with the next allowance already used. Provider throttles still apply.

usage-report.sql is an on-demand snapshot from existing D1 quota state. It requires no analytics upload, background polling, or additional writes. Intro bucket totals span the full intro period and are excluded from calendar-day totals. This query cannot measure onboarding abandonment. The source does not establish consent for usage uploads.

## Estimation

The offline adapter integrates estimator.mjs, portion-evidence.mjs and evidence.mjs with the pinned export's USDA index, portion arithmetic, validation, schema, Open Food Facts client and response formatter. Keep the wire mode `search` for saved meals, old app installs and quota accounting. Run the full offline suite with `SCAN_EXPORT=/path/to/exported-worker.mjs node --test service/test/*.mjs`. It validates the pinned checksum before loading the temporary module. Providers in these tests are fixtures.

Fast uses the local index for explicitly weighed staples and skips inference when all six nutrients are known. Other meals use one inference with local candidates when available. The full serving must match before database arithmetic can replace a model total. A legible label takes precedence. Never interpret missing values as zero.

Accurate and Ultra Accurate share one investigation tool and the same portion calculator. The pinned profile selects Sol medium and high respectively. The default budgets allow 3 or 7 investigation/calculation rounds, 3 or 9 hosted search tool calls and 95 or 205 seconds including synthesis. These are upper limits. A separate stateless browser receives only public USDA titles, public product names, fixed dish names and fixed questions. The estimator sees the evidence and chooses follow-ups. Without the optional Images binding, views use overlapping client quadrants. With it, the tool can crop arbitrary rectangles, rotate and improve contrast. Keep transformations off until cost limits are verified.

For plain 1× camera meals on supported LiDAR devices with iOS 17 or later, the client may attach a rounded `portionGrams` estimate. The phone uses the depth frame from the same still, its focal length, and a Vision feature print. The raw depth frame and feature print stay local. Flat, tilted, poorly sampled, out-of-range and unsupported captures omit the weight estimate. Avoid using weighed-serving arithmetic on this estimate. A mask, correction, barcode, description or invalid value disqualifies the hint. See [calibration](benchmark/README.md).

On eligible shots Fast uses a compact single inference. Detailed routes run one optional, stateless second visual opinion alongside the first food inquiry. The second pass sees the original image alone and returns bounded quantities and predefined categories. It receives no camera estimate, identifiers or search terms. Accurate first identifies foods independently. Ultra Accurate can use the camera estimate to guide its first close-up. For these shots request up to two and four hosted search calls respectively, accounting for the actual calls returned. A timeout or malformed second opinion leaves the first estimate usable.

Before rollout, reconcile the original source and deployment instructions, test real model tool support, measure per-mode latency and cost with public fixtures, and compare calories and individual macros against weighed meals and printed labels. Do not use mock provider tests as accuracy or speed benchmarks.

## Optional activity stream

Detailed scans can request `Accept: application/x-ndjson` on the same authenticated POST. After validation and one reservation, the stream emits only allowlisted stage identifiers before a single result or error. It has no progress storage, polling, second scan request or analytics. Fast and older clients keep ordinary JSON. The iOS client also accepts an ordinary JSON reply from an older service. Never send model reasoning, prompts, tool arguments, or user content as status events.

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
