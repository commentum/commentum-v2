-- 057: Discord as a linked Commentum account.
-- Discord is a linked identity only (no comments/client_type='discord').
ALTER TABLE commentum_users
    ADD COLUMN IF NOT EXISTS linked_discord_id TEXT,
    ADD COLUMN IF NOT EXISTS linked_discord_username TEXT;

CREATE INDEX IF NOT EXISTS idx_commentum_users_linked_discord
    ON commentum_users(linked_discord_id)
    WHERE linked_discord_id IS NOT NULL;

-- Include Discord in the batch linked_accounts payload
CREATE OR REPLACE FUNCTION public.get_batch_user_customizations(
    p_client_type TEXT,
    p_user_ids TEXT[]
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
AS $$
DECLARE
    result JSONB;
BEGIN
    SELECT COALESCE(
        jsonb_object_agg(
            cu.commentum_user_id,
            jsonb_build_object(
                'avatar_decoration', cu.avatar_decoration,
                'banner_url', cu.banner_url,
                'banner_theme', cu.banner_theme,
                'nameplate_theme', cu.nameplate_theme,
                'profile_effect_url', cu.profile_effect_url,
                'unlocked_customizations', COALESCE(cu.unlocked_customizations, '{}'::text[]),
                'linked_accounts', jsonb_build_object(
                    'anilist', CASE
                        WHEN cu.linked_anilist_id IS NOT NULL THEN
                            jsonb_build_object('id', cu.linked_anilist_id, 'username', cu.linked_anilist_username)
                        WHEN cu.commentum_client_type = 'anilist' THEN
                            jsonb_build_object('id', cu.commentum_user_id, 'username', cu.commentum_username)
                        ELSE NULL
                    END,
                    'mal', CASE
                        WHEN cu.linked_mal_id IS NOT NULL THEN
                            jsonb_build_object('id', cu.linked_mal_id, 'username', cu.linked_mal_username)
                        WHEN cu.commentum_client_type IN ('mal', 'myanimelist') THEN
                            jsonb_build_object('id', cu.commentum_user_id, 'username', cu.commentum_username)
                        ELSE NULL
                    END,
                    'simkl', CASE
                        WHEN cu.linked_simkl_id IS NOT NULL THEN
                            jsonb_build_object('id', cu.linked_simkl_id, 'username', cu.linked_simkl_username)
                        WHEN cu.commentum_client_type = 'simkl' THEN
                            jsonb_build_object('id', cu.commentum_user_id, 'username', cu.commentum_username)
                        ELSE NULL
                    END,
                    'trakt', CASE
                        WHEN cu.linked_trakt_id IS NOT NULL THEN
                            jsonb_build_object('id', cu.linked_trakt_id, 'username', cu.linked_trakt_username)
                        WHEN cu.commentum_client_type = 'trakt' THEN
                            jsonb_build_object('id', cu.commentum_user_id, 'username', cu.commentum_username)
                        ELSE NULL
                    END,
                    'mangabaka', CASE
                        WHEN cu.linked_mangabaka_id IS NOT NULL THEN
                            jsonb_build_object('id', cu.linked_mangabaka_id, 'username', cu.linked_mangabaka_username)
                        WHEN cu.commentum_client_type = 'mangabaka' THEN
                            jsonb_build_object('id', cu.commentum_user_id, 'username', cu.commentum_username)
                        ELSE NULL
                    END,
                    'mangaupdates', CASE
                        WHEN cu.linked_mangaupdates_id IS NOT NULL THEN
                            jsonb_build_object('id', cu.linked_mangaupdates_id, 'username', cu.linked_mangaupdates_username)
                        WHEN cu.commentum_client_type = 'mangaupdates' THEN
                            jsonb_build_object('id', cu.commentum_user_id, 'username', cu.commentum_username)
                        ELSE NULL
                    END,
                    'kitsu', CASE
                        WHEN cu.linked_kitsu_id IS NOT NULL THEN
                            jsonb_build_object('id', cu.linked_kitsu_id, 'username', cu.linked_kitsu_username)
                        WHEN cu.commentum_client_type = 'kitsu' THEN
                            jsonb_build_object('id', cu.commentum_user_id, 'username', cu.commentum_username)
                        ELSE NULL
                    END,
                    'discord', CASE
                        WHEN cu.linked_discord_id IS NOT NULL THEN
                            jsonb_build_object('id', cu.linked_discord_id, 'username', cu.linked_discord_username)
                        ELSE NULL
                    END
                )
            )
        ),
        '{}'::jsonb
    ) INTO result
    FROM public.commentum_users cu
    WHERE cu.commentum_client_type = p_client_type
      AND cu.commentum_user_id = ANY(p_user_ids);

    RETURN result;
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_batch_user_customizations(TEXT, TEXT[]) TO service_role, anon, authenticated;

-- Re-run the unified role backfill with Discord included in the transitive set
WITH RECURSIVE reach(master_id, uid) AS (
    SELECT id AS master_id, commentum_user_id AS uid FROM commentum_users
    UNION
    SELECT r.master_id, v.x
    FROM reach r
    JOIN commentum_users c ON c.commentum_user_id = r.uid
    CROSS JOIN LATERAL (VALUES
        (c.linked_anilist_id),
        (c.linked_mal_id),
        (c.linked_simkl_id),
        (c.linked_trakt_id),
        (c.linked_mangabaka_id),
        (c.linked_mangaupdates_id),
        (c.linked_kitsu_id),
        (c.linked_discord_id)
    ) AS v(x)
    WHERE v.x IS NOT NULL
),
sets AS (
    SELECT master_id, ARRAY_AGG(DISTINCT uid) AS ids
    FROM reach
    GROUP BY master_id
),
unified AS (
    SELECT
        s.master_id,
        s.ids,
        COALESCE((
            SELECT u.role
            FROM (
                SELECT 'owner' AS role
                WHERE EXISTS (
                    SELECT 1 FROM config WHERE key = 'owner_users'
                      AND value::jsonb ? ANY (s.ids))
                UNION ALL
                SELECT 'app_owner' AS role
                WHERE EXISTS (
                    SELECT 1 FROM config WHERE key = 'app_owner_users'
                      AND value::jsonb ? ANY (s.ids))
                UNION ALL
                SELECT 'super_admin' AS role
                WHERE EXISTS (
                    SELECT 1 FROM config WHERE key = 'super_admin_users'
                      AND value::jsonb ? ANY (s.ids))
                UNION ALL
                SELECT 'admin' AS role
                WHERE EXISTS (
                    SELECT 1 FROM config WHERE key = 'admin_users'
                      AND value::jsonb ? ANY (s.ids))
                UNION ALL
                SELECT 'moderator' AS role
                WHERE EXISTS (
                    SELECT 1 FROM config WHERE key = 'moderator_users'
                      AND value::jsonb ? ANY (s.ids))
                UNION ALL
                SELECT commentum_user_role AS role
                FROM commentum_users
                WHERE commentum_user_id = ANY (s.ids)
                  AND commentum_user_role IS NOT NULL
            ) u
            ORDER BY CASE u.role
                WHEN 'owner' THEN 6
                WHEN 'app_owner' THEN 5
                WHEN 'super_admin' THEN 4
                WHEN 'admin' THEN 3
                WHEN 'moderator' THEN 2
                ELSE 1
            END DESC
            LIMIT 1
        ), 'user') AS role
    FROM sets s
)
UPDATE commentum_users cu
SET commentum_user_role = u.role,
    updated_at = NOW()
FROM unified u
WHERE cu.commentum_user_id = ANY (u.ids)
  AND cu.commentum_user_role IS DISTINCT FROM u.role;
