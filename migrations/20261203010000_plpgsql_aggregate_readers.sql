CREATE OR REPLACE FUNCTION daily_summaries(
  p_user_id TEXT,
  p_start DATE,
  p_end DATE
) RETURNS TABLE (day DATE, summary JSONB) AS $$
#variable_conflict use_column
BEGIN
  RETURN QUERY
    WITH rows AS (
      SELECT
        (bucket AT TIME ZONE 'UTC')::DATE AS day,
        project, language, editor, os, file, branch, seconds
      FROM heartbeat_stats_daily
      WHERE "userId" = p_user_id
        AND bucket >= p_start::TIMESTAMP AT TIME ZONE 'UTC'
        AND bucket < (p_end + 1)::TIMESTAMP AT TIME ZONE 'UTC'
    ),
    grouped AS (
      SELECT
        day, project, language, editor, os, file, branch,
        GROUPING(project, language, editor, os, file, branch) AS g,
        SUM(seconds) AS seconds
      FROM rows
      GROUP BY GROUPING SETS ((day), (day, project), (day, language), (day, editor), (day, os), (day, file), (day, branch))
    )
    SELECT
      g.day,
      jsonb_build_object(
        'date', TO_CHAR(g.day, 'YYYY-MM-DD'),
        'totalSeconds', ROUND(COALESCE(MAX(g.seconds) FILTER (WHERE g.g = 63), 0))::INT,
        'projects', COALESCE(jsonb_object_agg(g.project, ROUND(g.seconds)::INT) FILTER (WHERE g.g = 31 AND g.project IS NOT NULL), '{}'::JSONB),
        'languages', COALESCE(jsonb_object_agg(g.language, ROUND(g.seconds)::INT) FILTER (WHERE g.g = 47 AND g.language IS NOT NULL), '{}'::JSONB),
        'editors', COALESCE(jsonb_object_agg(g.editor, ROUND(g.seconds)::INT) FILTER (WHERE g.g = 55 AND g.editor IS NOT NULL), '{}'::JSONB),
        'os', COALESCE(jsonb_object_agg(g.os, ROUND(g.seconds)::INT) FILTER (WHERE g.g = 59 AND g.os IS NOT NULL), '{}'::JSONB),
        'files', COALESCE(jsonb_object_agg(g.file, ROUND(g.seconds)::INT) FILTER (WHERE g.g = 61 AND g.file IS NOT NULL), '{}'::JSONB),
        'branches', COALESCE(jsonb_object_agg(g.branch, ROUND(g.seconds)::INT) FILTER (WHERE g.g = 62 AND g.branch IS NOT NULL), '{}'::JSONB),
        'hourlyData', (SELECT jsonb_agg(jsonb_build_object('seconds', 0)) FROM generate_series(0, 23))
      )
    FROM grouped g
    GROUP BY g.day;
END
$$ LANGUAGE plpgsql STABLE SET plan_cache_mode = force_custom_plan;

CREATE OR REPLACE FUNCTION get_leaderboard_stats()
RETURNS TABLE (
  user_id TEXT,
  total_minutes INT,
  top_editor TEXT,
  top_os TEXT,
  top_language TEXT
) AS $$
BEGIN
  RETURN QUERY EXECUTE $query$
    WITH per_user AS MATERIALIZED (
      SELECT
        d."userId" AS uid, d.editor, d.os, d.language,
        GROUPING(d.editor, d.os, d.language) AS g,
        SUM(d.seconds) AS seconds
      FROM heartbeats_daily d
      JOIN "User" u ON u.id = d."userId" AND u."leaderboardEnabled" = true
      GROUP BY GROUPING SETS ((d."userId"), (d."userId", d.editor), (d."userId", d.os), (d."userId", d.language))
    ),
    ranked AS (
      SELECT p.uid, p.seconds
      FROM per_user p
      WHERE p.g = 7 AND p.seconds > 0
      ORDER BY p.seconds DESC
      LIMIT 100
    ),
    top_category AS (
      SELECT DISTINCT ON (p.uid, p.g) p.uid, p.g, COALESCE(p.editor, p.os, p.language) AS name
      FROM per_user p
      JOIN ranked r ON r.uid = p.uid
      WHERE p.g <> 7 AND COALESCE(p.editor, p.os, p.language) <> ''
      ORDER BY p.uid, p.g, p.seconds DESC, COALESCE(p.editor, p.os, p.language)
    )
    SELECT
      r.uid::TEXT,
      ROUND(r.seconds / 60.0)::INT,
      MAX(t.name) FILTER (WHERE t.g = 3)::TEXT,
      MAX(t.name) FILTER (WHERE t.g = 5)::TEXT,
      MAX(t.name) FILTER (WHERE t.g = 6)::TEXT
    FROM ranked r
    LEFT JOIN top_category t ON t.uid = r.uid
    GROUP BY r.uid, r.seconds
    ORDER BY r.seconds DESC
  $query$;
END
$$ LANGUAGE plpgsql STABLE;
