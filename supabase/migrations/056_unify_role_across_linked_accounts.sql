-- 056: unify commentum_user_role across a user's linked accounts.
--
-- A "unified user" is the master commentum_users row plus all rows
-- reachable from it via the linked_*_id columns (transitively).
-- Each service has its own user id, so rows do NOT share a
-- commentum_user_id; the set is linked via the linked_*_id columns.
--
-- This migration backfills: every row in a unified set is set to the
-- highest role among
--   (a) the config role lists (owner_users, app_owner_users,
--       super_admin_users, admin_users, moderator_users) for every id
--       in the set, and
--   (b) the stored commentum_user_role of every row in the set.
--
-- After this, get_user_role (which reads a single row for
-- (client_type, user_id)) and the TS getUserRole (which takes the max
-- across rows with the same user_id) agree with the unified role.

-- 1) Compute the transitive closure of ids per master row.
WITH RECURSIVE reach(master_id, uid) AS (
    -- seed: each row's own id
    SELECT id AS master_id, commentum_user_id AS uid FROM commentum_users
    UNION
    -- recursive: from a uid, follow the row's linked ids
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
        (c.linked_kitsu_id)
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
-- Update every row in each unified set to the unified role.
UPDATE commentum_users cu
SET commentum_user_role = u.role,
    updated_at = NOW()
FROM unified u
WHERE cu.commentum_user_id = ANY (u.ids)
  AND cu.commentum_user_role IS DISTINCT FROM u.role;
