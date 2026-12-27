-- ====================================
-- Migration 057: Global leaderboard, but prefer requested client's identity
--
-- Keeps leaderboard GLOBAL/merged (no client filter), but if p_client_type is
-- provided it is treated as a PREFERRED DISPLAY CLIENT: when a merged user has
-- that linked service, show that service's profile/client_type/user_id. If not,
-- fall back to the best row.
-- ====================================

CREATE OR REPLACE FUNCTION public.get_points_leaderboard(
    p_client_type TEXT DEFAULT NULL,
    p_page INTEGER DEFAULT 1,
    p_limit INTEGER DEFAULT 50
)
RETURNS JSONB AS $$
DECLARE
    result JSONB;
    effective_limit INTEGER;
    effective_offset INTEGER;
    preferred_client TEXT;
BEGIN
    -- Check if leaderboard is enabled
    IF EXISTS (SELECT 1 FROM config WHERE key = 'points_leaderboard_enabled' AND value::boolean = false) THEN
        RETURN jsonb_build_object(
            'enabled', false,
            'leaderboard', '[]'::jsonb,
            'pagination', NULL
        );
    END IF;

    preferred_client := LOWER(TRIM(COALESCE(p_client_type, '')));
    IF preferred_client = 'myanimelist' THEN
        preferred_client := 'mal';
    END IF;
    IF preferred_client = '' THEN
        preferred_client := NULL;
    END IF;

    effective_limit := LEAST(GREATEST(p_limit, 1), 100);
    effective_offset := (GREATEST(p_page, 1) - 1) * effective_limit;

    WITH entries AS (
        SELECT
            cu.commentum_user_id                                AS user_id,
            cu.commentum_username                               AS username,
            cu.commentum_user_avatar                            AS avatar,
            cu.avatar_decoration,
            cu.nameplate_theme,
            cu.banner_theme,
            cu.banner_url,
            cu.profile_effect_url,
            cu.commentum_client_type                            AS client_type,
            cu.commentum_user_comment_count                     AS comment_count,
            GREATEST(COALESCE(up.real_points, 0), 0)            AS real_points,
            COALESCE(up.total_points, 0)                        AS total_points,
            get_user_role(cu.commentum_client_type, cu.commentum_user_id) AS resolved_role,
            (get_unified_user_record(cu.commentum_client_type, cu.commentum_user_id)).id AS master_id
        FROM public.commentum_users cu
        LEFT JOIN public.user_points up
            ON up.user_id = cu.commentum_user_id
            AND up.client_type = cu.commentum_client_type
        WHERE cu.commentum_user_active = true
        AND cu.commentum_user_banned = false
        AND cu.commentum_user_shadow_banned = false
    ),
    dedup AS (
        SELECT DISTINCT ON (COALESCE(master_id::text, client_type || ':' || user_id))
            *
        FROM entries
        ORDER BY COALESCE(master_id::text, client_type || ':' || user_id),
                 CASE
                     WHEN preferred_client IS NOT NULL AND LOWER(client_type) = preferred_client THEN 0
                     ELSE 1
                 END,
                 real_points DESC,
                 total_points DESC,
                 comment_count DESC
    ),
    ranked_users AS (
        SELECT
            ROW_NUMBER() OVER (
                ORDER BY real_points DESC, total_points DESC, comment_count DESC
            ) AS rank,
            d.*,
            get_role_bonus(d.resolved_role) AS role_bonus,
            (d.resolved_role IN ('owner', 'app_owner')) AS is_infinite,
            CASE
                WHEN real_points >= 5000 THEN 'elite'
                WHEN real_points >= 1500 THEN 'veteran'
                WHEN real_points >= 500  THEN 'active'
                WHEN real_points >= 100  THEN 'regular'
                ELSE 'newcomer'
            END AS tier
        FROM dedup d
    )
    SELECT jsonb_build_object(
        'leaderboard', COALESCE(
            (SELECT jsonb_agg(jsonb_build_object(
                'rank', rank,
                'user_id', user_id,
                'username', username,
                'avatar', avatar,
                'avatar_decoration', avatar_decoration,
                'nameplate_theme', nameplate_theme,
                'banner_theme', banner_theme,
                'banner_url', banner_url,
                'profile_effect_url', profile_effect_url,
                'client_type', client_type,
                'points', real_points,
                'real_points', real_points,
                'role_bonus', role_bonus,
                'is_infinite', is_infinite,
                'tier', tier,
                'role', resolved_role,
                'comment_count', comment_count
            ) ORDER BY rank)
            FROM ranked_users
            OFFSET effective_offset
            LIMIT effective_limit),
            '[]'::jsonb
        ),
        'pagination', jsonb_build_object(
            'page', p_page,
            'limit', effective_limit,
            'total', (SELECT COUNT(*) FROM dedup)
        )
    ) INTO result;

    RETURN COALESCE(result, '{"leaderboard": [], "pagination": null}'::jsonb);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION public.get_points_leaderboard(TEXT, INTEGER, INTEGER) TO service_role, anon, authenticated;
