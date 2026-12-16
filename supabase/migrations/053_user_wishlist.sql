-- =======================================================
-- MIGRATION 053: USER WISHLIST FOR CUSTOMIZATIONS
-- Adds wishlist_customizations (TEXT[]) to commentum_users,
-- mirroring unlocked_customizations.
-- =======================================================

ALTER TABLE public.commentum_users
ADD COLUMN IF NOT EXISTS wishlist_customizations TEXT[] DEFAULT '{}';
