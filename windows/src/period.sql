-- ?1 = now, ?2 = inclusive start, ?3 = exclusive end (local ISO timestamps).
-- Seek directly to the first day. Only open or overnight entries can overlap
-- from an earlier date. The two disjoint ranges can be merged in index order.
WITH period_entries AS (
    SELECT * FROM entries
    WHERE start >= substr(?2, 1, 10) AND start < ?3
      AND coalesce(end, ?1) > ?2
    UNION ALL
    SELECT * FROM entries
    WHERE (end IS NULL OR substr(start, 1, 10) <> substr(end, 1, 10))
      AND start < substr(?2, 1, 10) AND start < ?3
      AND coalesce(end, ?1) > ?2
)
