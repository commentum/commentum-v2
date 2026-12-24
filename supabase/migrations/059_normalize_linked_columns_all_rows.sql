-- 059: normalize linked_*_id/username across EVERY commentum_users row of a
-- unified person, and backfill linked_discord_id/username from discord_users.
--
-- Historically link_account wrote linked_* columns only on the primary row,
-- so other rows of the same person had NULL links (and Discord registered
-- through the bot's /register lived only in discord_users). This backfill
-- makes every row self-describing: reading any row shows all linked accounts.

DO $$
DECLARE
    r RECORD;
    v_ids TEXT[];
    v_merged JSONB;
BEGIN
    FOR r IN SELECT id, commentum_user_id FROM commentum_users LOOP
        -- Transitive unified id set (all linked_*_id columns + bot registrations)
        WITH RECURSIVE reach(uid) AS (
            SELECT r.commentum_user_id AS uid
            UNION
            SELECT v.x
            FROM reach u
            CROSS JOIN LATERAL (
                SELECT x
                FROM commentum_users c,
                     LATERAL (VALUES
                         (c.linked_anilist_id), (c.linked_mal_id), (c.linked_simkl_id),
                         (c.linked_trakt_id), (c.linked_mangabaka_id),
                         (c.linked_mangaupdates_id), (c.linked_kitsu_id), (c.linked_discord_id)
                     ) AS v(x)
                WHERE c.commentum_user_id = u.uid AND x IS NOT NULL
                UNION ALL
                SELECT d.discord_user_id AS x
                FROM discord_users d
                WHERE d.platform_user_id = u.uid
                  AND d.is_active = true AND d.discord_user_id IS NOT NULL
            ) AS v(x)
        )
        SELECT ARRAY_AGG(DISTINCT uid) INTO v_ids FROM reach;

        IF v_ids IS NULL OR array_length(v_ids, 1) IS NULL THEN
            CONTINUE;
        END IF;

        -- Merge: primary identities first, then explicit linked_* columns,
        -- then discord_users fallback.
        SELECT COALESCE(jsonb_object_agg(provider, jsonb_build_object('id', id, 'username', username)), '{}'::jsonb)
        INTO v_merged
        FROM (
            SELECT provider, id, username FROM (
                SELECT ROW_NUMBER() OVER (PARTITION BY provider ORDER BY priority, id) AS rn, *
                FROM (
                    -- 1. rows whose own primary identity is in the set
                    SELECT LOWER(commentum_client_type) AS provider,
                           commentum_user_id AS id, commentum_username AS username, 1 AS priority
                    FROM commentum_users
                    WHERE commentum_user_id = ANY(v_ids)
                      AND LOWER(commentum_client_type) IN
                          ('anilist','mal','myanimelist','simkl','trakt','mangabaka','mangaupdates','kitsu')
                    UNION ALL
                    -- 2. explicit linked_* columns on any row of the set
                    SELECT 'anilist' AS provider, linked_anilist_id AS id, linked_anilist_username AS username, 0 AS priority FROM commentum_users WHERE linked_anilist_id = ANY(v_ids)
                    UNION ALL
                    SELECT 'mal', linked_mal_id, linked_mal_username, 0 FROM commentum_users WHERE linked_mal_id = ANY(v_ids)
                    UNION ALL
                    SELECT 'simkl', linked_simkl_id, linked_simkl_username, 0 FROM commentum_users WHERE linked_simkl_id = ANY(v_ids)
                    UNION ALL
                    SELECT 'trakt', linked_trakt_id, linked_trakt_username, 0 FROM commentum_users WHERE linked_trakt_id = ANY(v_ids)
                    UNION ALL
                    SELECT 'mangabaka', linked_mangabaka_id, linked_mangabaka_username, 0 FROM commentum_users WHERE linked_mangabaka_id = ANY(v_ids)
                    UNION ALL
                    SELECT 'mangaupdates', linked_mangaupdates_id, linked_mangaupdates_username, 0 FROM commentum_users WHERE linked_mangaupdates_id = ANY(v_ids)
                    UNION ALL
                    SELECT 'kitsu', linked_kitsu_id, linked_kitsu_username, 0 FROM commentum_users WHERE linked_kitsu_id = ANY(v_ids)
                    UNION ALL
                    SELECT 'discord', linked_discord_id, linked_discord_username, 0 FROM commentum_users WHERE linked_discord_id = ANY(v_ids)
                    UNION ALL
                    -- 3. bot registration fallback (discord_users)
                    SELECT 'discord', d.discord_user_id, d.discord_username, 2 AS priority
                    FROM discord_users d
                    WHERE d.platform_user_id = ANY(v_ids) AND d.is_active = true
                ) candidates
                WHERE id IS NOT NULL
            ) ranked WHERE rn = 1
        ) final_map;

        UPDATE commentum_users cu
        SET
            linked_anilist_id       = v_merged->'anilist'->>'id',
            linked_anilist_username = v_merged->'anilist'->>'username',
            linked_mal_id           = v_merged->'mal'->>'id',
            linked_mal_username     = v_merged->'mal'->>'username',
            linked_simkl_id         = v_merged->'simkl'->>'id',
            linked_simkl_username   = v_merged->'simkl'->>'username',
            linked_trakt_id         = v_merged->'trakt'->>'id',
            linked_trakt_username   = v_merged->'trakt'->>'username',
            linked_mangabaka_id     = v_merged->'mangabaka'->>'id',
            linked_mangabaka_username = v_merged->'mangabaka'->>'username',
            linked_mangaupdates_id  = v_merged->'mangaupdates'->>'id',
            linked_mangaupdates_username = v_merged->'mangaupdates'->>'username',
            linked_kitsu_id         = v_merged->'kitsu'->>'id',
            linked_kitsu_username   = v_merged->'kitsu'->>'username',
            linked_discord_id       = v_merged->'discord'->>'id',
            linked_discord_username = v_merged->'discord'->>'username',
            updated_at = NOW()
        WHERE cu.commentum_user_id = ANY(v_ids)
          AND (
            cu.linked_anilist_id IS DISTINCT FROM v_merged->'anilist'->>'id' OR
            cu.linked_mal_id IS DISTINCT FROM v_merged->'mal'->>'id' OR
            cu.linked_simkl_id IS DISTINCT FROM v_merged->'simkl'->>'id' OR
            cu.linked_trakt_id IS DISTINCT FROM v_merged->'trakt'->>'id' OR
            cu.linked_mangabaka_id IS DISTINCT FROM v_merged->'mangabaka'->>'id' OR
            cu.linked_mangaupdates_id IS DISTINCT FROM v_merged->'mangaupdates'->>'id' OR
            cu.linked_kitsu_id IS DISTINCT FROM v_merged->'kitsu'->>'id' OR
            cu.linked_discord_id IS DISTINCT FROM v_merged->'discord'->>'id'
          );
    END LOOP;
END $$;
