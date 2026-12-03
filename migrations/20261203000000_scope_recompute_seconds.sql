CREATE OR REPLACE FUNCTION recompute_heartbeat_seconds(
  p_user_id TEXT,
  p_from TIMESTAMPTZ,
  p_to TIMESTAMPTZ
) RETURNS BIGINT AS $$
DECLARE
  v_lo TIMESTAMPTZ;
  v_hi TIMESTAMPTZ;
  v_changed BIGINT;
BEGIN
  SELECT COALESCE(MAX("timestamp"), p_from) INTO v_lo
  FROM "Heartbeats" WHERE "userId" = p_user_id AND "timestamp" < p_from;

  SELECT COALESCE(MIN("timestamp"), p_to) INTO v_hi
  FROM "Heartbeats" WHERE "userId" = p_user_id AND "timestamp" > p_to;

  WITH ordered AS (
    SELECT
      h.id,
      h."timestamp",
      CASE
        WHEN LEAD(h."timestamp") OVER w - h."timestamp" <= tracking_timeout()
          THEN EXTRACT(EPOCH FROM (LEAD(h."timestamp") OVER w - h."timestamp"))::REAL
        ELSE 0
      END AS next_seconds
    FROM "Heartbeats" h
    WHERE h."userId" = p_user_id AND h."timestamp" >= v_lo AND h."timestamp" <= v_hi
    WINDOW w AS (ORDER BY h."timestamp", h.id)
  ),
  changed AS (
    UPDATE "Heartbeats" h SET seconds = o.next_seconds
    FROM ordered o
    WHERE h."userId" = p_user_id AND h."timestamp" >= v_lo AND h."timestamp" <= v_hi
      AND h.id = o.id AND h."timestamp" = o."timestamp" AND h.seconds IS DISTINCT FROM o.next_seconds
      AND (o."timestamp" < v_hi OR v_hi = p_to)
    RETURNING 1
  )
  SELECT COUNT(*) INTO v_changed FROM changed;

  RETURN v_changed;
END
$$ LANGUAGE plpgsql VOLATILE SET plan_cache_mode = force_custom_plan;
