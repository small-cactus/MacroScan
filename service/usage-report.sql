-- Existing operational state only. Counts current account rows, never people or renewals.
-- At most 10,001 rows are sampled. A true truncated flag makes this a partial result.
WITH sample AS (SELECT created, day, scans, accurate, searches FROM accounts LIMIT 10001),
limited AS (SELECT * FROM sample LIMIT 10000)
SELECT count(*) AS accounts_examined,
       (SELECT count(*) FROM sample) > 10000 AS truncated,
       count(*) FILTER (WHERE created >= unixepoch('now','-24 hours')*1000) AS first_day_accounts,
       count(*) FILTER (WHERE day=date('now') AND scans>0) AS accounts_with_usage_today,
       count(*) FILTER (WHERE day=date('now') AND scans>=2) AS accounts_at_two_today,
       count(*) FILTER (WHERE day=date('now') AND scans>=3) AS accounts_at_three_today,
       count(*) FILTER (WHERE day=date('now') AND scans>=4) AS accounts_past_three_today,
       coalesce(sum(scans) FILTER (WHERE day=date('now')),0) AS scans_today,
       coalesce(sum(accurate) FILTER (WHERE day=date('now')),0) AS accurate_today,
       coalesce(sum(searches) FILTER (WHERE day=date('now')),0) AS searches_today
FROM limited;
