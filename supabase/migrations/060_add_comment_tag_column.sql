ALTER TABLE public.comments
  ADD COLUMN IF NOT EXISTS tag NUMERIC;

CREATE OR REPLACE FUNCTION public.set_comment_tag_from_tags()
RETURNS TRIGGER AS $$
BEGIN
  NEW.tag := substring(NEW.tags from '([0-9]+(?:\.[0-9]+)?)') ::numeric;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_set_comment_tag ON public.comments;
CREATE TRIGGER trg_set_comment_tag
  BEFORE INSERT OR UPDATE OF tags ON public.comments
  FOR EACH ROW
  EXECUTE FUNCTION public.set_comment_tag_from_tags();

UPDATE public.comments
SET tag = substring(tags from '([0-9]+(?:\.[0-9]+)?)') ::numeric
WHERE tags IS NOT NULL AND tags <> '';

UPDATE public.comments
SET tag = NULL
WHERE id IN (98424, 98359);

CREATE INDEX IF NOT EXISTS idx_comments_media_tag
  ON public.comments (client_type, media_id, tag)
  WHERE tag IS NOT NULL AND parent_id IS NULL;
