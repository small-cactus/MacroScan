# Scan access release candidate

This checkout lacks the original Worker source tree and runbook. Keep the deployed service unchanged until the original source and deployment instructions can be reconciled. No secret or compiled provider code belongs in this repository.

Use Node 22 for the local checks. Run `node --test service/test/*.mjs`. To build the offline candidate run `node service/prepare.mjs /path/to/exported-worker.mjs /tmp/candidate.mjs` with the JavaScript part of the Dec 17 Worker export. The adapter rejects other revisions and existing output files. The generated module includes the existing Apple certificate-chain and ES256 verification code. Never publish the bundle or point a local test at a production database.

For a coordinated rollout, merge access.mjs and the adapter changes into the canonical Worker and run its original tests. Check the database schema accepts the intro counter bucket, verify Apple download and subscription proofs in sandbox and production, and test existing guest and Apple sessions, expiry and account deletion with disposable data. New guest sessions require a signed app transaction. Older clients without this field cannot renew sessions under this policy. Verify a migration plan before deployment. Account deletion deletes server state, and changing Apple accounts gives a distinct identity. Never rely on an installation flag for billing.

The first 24 hours start with the first verified service session. Existing legacy Plus keeps 20 per UTC day. Free use gets three across all modes with the existing one Accurate and one Deep Search sublimits. The separate intro counter prevents crossing the 24-hour boundary with the next allowance already used. Provider throttles still apply.

usage-report.sql is an on-demand snapshot from existing D1 quota state. It requires no analytics upload, background polling, or additional writes. Intro bucket totals span the full intro period and are excluded from calendar-day totals. This query cannot measure onboarding abandonment. The source does not establish consent for usage uploads.
