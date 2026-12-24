-- 058: keep comments.user_role (display snapshot) in sync with the unified
-- role source of truth (commentum_users.commentum_user_role) across ALL
-- linked accounts, not just the single (user_id, client_type) that changed.
--
-- Migration 033's trigger only updated comments matching the changed row's
-- own (user_id, client_type). Migrations 056/057 unified roles across the
-- whole linked set, leaving other linked identities' comments stale.

-- 1) Trigger: propagate a role change to every comment of the unified set.
CREATE OR REPLACE FUNCTION sync_comments_user_role_on_change()
RETURNS TRIGGER AS $$
DECLARE
    v_badge_role TEXT;
    v_ids TEXT[];
BEGIN
    IF lower(COALESCE(NEW.commentum_user_role, '')) =
       lower(COALESCE(OLD.commentum_user_role, '')) THEN
        RETURN NEW;
    END IF;

    v_badge_role := CASE
        WHEN lower(COALESCE(NEW.commentum_user_role, '')) IN
             ('user','moderator','admin','super_admin','app_owner','owner')
        THEN lower(NEW.commentum_user_role)
        ELSE 'user'
    END;

    WITH RECURSIVE reach(uid) AS (
        SELECT NEW.commentum_user_id AS uid
        UNION
        SELECT v.x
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
    )
    SELECT ARRAY_AGG(DISTINCT uid) INTO v_ids FROM reach;

    UPDATE comments
    SET user_role = v_badge_role
    WHERE user_id = ANY (v_ids)
      AND user_role IS DISTINCT FROM v_badge_role;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- 2) One-time drift repair across the whole unified set.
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
UPDATE comments c
SET user_role = u.role
FROM unified u
WHERE c.user_id = ANY (u.ids)
  AND c.user_role IS DISTINCT FROM u.role;
