# Scan service candidate

This checkout lacks the original Worker source tree and runbook. Keep the deployed service unchanged until the original source and deployment instructions can be reconciled. No secret or compiled provider code belongs in this repository.

Use Node 22 for the local checks. Run `node --test service/test/*.mjs`. To build the offline candidate run `node service/prepare.mjs /path/to/exported-worker.mjs /tmp/candidate.mjs` with the JavaScript part of the Dec 17 Worker export. The adapter rejects other revisions and existing output files. The generated module includes the existing Apple certificate-chain and ES256 verification code. Never publish the bundle or point a local test at a production database.

For a coordinated rollout, merge access.mjs and the adapter changes into the canonical Worker and run its original tests. Check the database schema accepts the intro counter bucket, verify Apple download and subscription proofs in sandbox and production, and test existing guest and Apple sessions, expiry and account deletion with disposable data. New guest sessions require a signed app transaction. Older clients without this field cannot renew sessions under this policy. Verify a migration plan before deployment. Account deletion deletes server state, and changing Apple accounts gives a distinct identity. Never rely on an installation flag for billing.

The first 24 hours start with the first verified service session. Existing legacy Plus keeps 20 per UTC day. Free use gets three across all modes with the existing one Accurate and one Ultra Accurate sublimits. The separate intro counter prevents crossing the 24-hour boundary with the next allowance already used. Provider throttles still apply.

usage-report.sql is an on-demand snapshot from existing D1 quota state. It requires no analytics upload, background polling, or additional writes. Intro bucket totals span the full intro period and are excluded from calendar-day totals. This query cannot measure onboarding abandonment. The source does not establish consent for usage uploads.

## Estimation

The offline adapter integrates estimator.mjs and evidence.mjs with the pinned export's USDA index, portion arithmetic, validation, schema, Open Food Facts client and response formatter. Keep the wire mode `search` for saved meals, old app installs and quota accounting. Run the full offline suite with `SCAN_EXPORT=/path/to/exported-worker.mjs node --test service/test/*.mjs`. It validates the pinned checksum before loading the temporary module. Providers in these tests are fixtures.

Fast uses the local index for explicitly weighed staples and skips inference when all six nutrients are known. Other meals use one inference with local candidates when available. The full serving must match before database arithmetic can replace a model total. A legible label takes precedence. Never interpret missing values as zero.

Accurate and Ultra Accurate share one investigation tool and the same portion calculator. The pinned profile selects Sol medium and high respectively. The budgets allow 3 or 7 investigation/calculation rounds, 3 or 9 hosted search tool calls and 95 or 205 seconds including synthesis. These are upper limits. A separate stateless browser receives only public USDA titles, public product names, fixed dish names and fixed questions. The estimator sees the evidence and chooses follow-ups. Without the optional Images binding, views use overlapping client quadrants. With it, the tool can crop arbitrary rectangles, rotate and improve contrast. Keep transformations off until cost limits are verified.

Before rollout, reconcile the original source and deployment instructions, test real model tool support, measure per-mode latency and cost with public fixtures, and compare calories and individual macros against weighed meals and printed labels. Do not use mock provider tests as accuracy or speed benchmarks.

## Optional activity stream

Detailed scans can request `Accept: application/x-ndjson` on the same authenticated POST. After validation and one reservation, the stream emits only allowlisted stage identifiers before a single result or error. It has no progress storage, polling, second scan request or analytics. Fast and older clients keep ordinary JSON. The iOS client also accepts an ordinary JSON reply from an older service. Never send model reasoning, prompts, tool arguments, or user content as status events.
