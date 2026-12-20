-- Private read-only report input. No batch identifiers, user data, or account joins.
SELECT date(day * 86400, 'unixepoch') AS day, channel, build, batches, counts
FROM totals
WHERE day >= CAST(unixepoch() / 86400 AS INTEGER) - 89
ORDER BY day DESC, build DESC;
