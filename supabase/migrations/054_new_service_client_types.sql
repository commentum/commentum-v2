-- ============================================================
-- MIGRATION 054: NEW SERVICE CLIENT TYPES
-- AnymeX now ships 7 services with their own commentum identity
-- (anilist, mal, simkl, trakt, mangabaka, mangaupdates, kitsu)
-- plus the context-only ones (extensions, offline).
--
-- 1. Widen the client_type CHECKs (the old 3-value lists made
--    every comment from a new service fail on the
--    sync_commentum_user_on_comment trigger, and 'mal' too).
-- 2. Add linked_<service>_id / _username columns so a user's
--    accounts can be linked across services like anilist/mal/simkl.
-- 3. Redefine get_batch_user_customizations to expose the new
--    linked accounts.
-- ============================================================

-- 1. commentum_users.commentum_client_type ------------------
ALTER TABLE commentum_users
    DROP CONSTRAINT IF EXISTS commentum_users_commentum_client_type_check;
ALTER TABLE commentum_users
    DROP CONSTRAINT IF EXISTS commentum_client_type_check;

ALTER TABLE commentum_users
    ADD CONSTRAINT commentum_users_commentum_client_type_check
    CHECK (commentum_client_type IN (
        'anilist', 'myanimelist', 'mal', 'simkl',
        'trakt', 'mangabaka', 'mangaupdates', 'kitsu',
        'other'
    ));

-- 2. discord_users.platform_type ----------------------------
ALTER TABLE discord_users
    DROP CONSTRAINT IF EXISTS discord_users_platform_type_check;
ALTER TABLE discord_users
    DROP CONSTRAINT IF EXISTS platform_type_check;

ALTER TABLE discord_users
    ADD CONSTRAINT discord_users_platform_type_check
    CHECK (platform_type IN (
        'anilist', 'myanimelist', 'mal', 'simkl',
        'trakt', 'mangabaka', 'mangaupdates', 'kitsu',
        'other'
    ));

-- 3. Linked accounts for the new services -------------------
ALTER TABLE commentum_users
    ADD COLUMN IF NOT EXISTS linked_trakt_id TEXT,
    ADD COLUMN IF NOT EXISTS linked_trakt_username TEXT,
    ADD COLUMN IF NOT EXISTS linked_mangabaka_id TEXT,
    ADD COLUMN IF NOT EXISTS linked_mangabaka_username TEXT,
    ADD COLUMN IF NOT EXISTS linked_mangaupdates_id TEXT,
    ADD COLUMN IF NOT EXISTS linked_mangaupdates_username TEXT,
    ADD COLUMN IF NOT EXISTS linked_kitsu_id TEXT,
    ADD COLUMN IF NOT EXISTS linked_kitsu_username TEXT;

CREATE INDEX IF NOT EXISTS idx_commentum_users_linked_trakt
    ON commentum_users(linked_trakt_id)
    WHERE linked_trakt_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_commentum_users_linked_mangabaka
    ON commentum_users(linked_mangabaka_id)
    WHERE linked_mangabaka_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_commentum_users_linked_mangaupdates
    ON commentum_users(linked_mangaupdates_id)
    WHERE linked_mangaupdates_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_commentum_users_linked_kitsu
    ON commentum_users(linked_kitsu_id)
    WHERE linked_kitsu_id IS NOT NULL;

-- 4. get_batch_user_customizations with the new linked accounts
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
