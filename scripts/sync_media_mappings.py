#!/usr/bin/env python3
"""
sync_media_mappings.py — build public.media_id_map seed SQL.

Sources:
  ANIME: Fribb/anime-lists anime-list-mini.json (~6MB, weekly)
         has anilist_id + mal_id + simkl_id + kitsu_id per row.
  MANGA: itsmechinmoy/dartotsu_manga_mapper manga-list-mini.json
         (the same dataset Dartotsu's IdMapper loads) with mangabaka_id,
         anilist_id, mal_id, mangaupdates_id and kitsu_id per row.
         Optional: --manga crawls AniList GraphQL instead (slow, rate limited).

Output: single .sql file with batched
  INSERT ... ON CONFLICT (client_type, media_id) DO UPDATE
so re-running is idempotent and map_keys converge (they are
deterministic: first present id in mal > anilist > simkl > kitsu >
mangabaka > mangaupdates order).

Usage:
  python3 scripts/sync_media_mappings.py --out /tmp/seed.sql
      --anime              include anime mappings from Fribb (default: on)
      --no-anime           skip anime
      --no-manga-dataset   skip the dartotsu_manga_mapper manga dataset
      --manga              include AniList manga crawl (takes ~20 min)
      --manga-pages N      cap manga pages (0 = unlimited, default 0)
"""
import json
import re
import sys
import time
import urllib.request
import urllib.error

FRIBB_URL = "https://raw.githubusercontent.com/Fribb/anime-lists/master/anime-list-mini.json"
MANGA_DATASET_URL = "https://raw.githubusercontent.com/itsmechinmoy/dartotsu_manga_mapper/main/manga-list-mini.json"
ANILIST_API = "https://graphql.anilist.co"

VALID_ID = re.compile(r"^[A-Za-z0-9_.\-:]+$")  # SQL + PostgREST safe
BATCH = 1000
# Cloudflare (AniList) blocks the default "Python-urllib/x" user-agent with 403.
USER_AGENT = ("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
              "(KHTML, like Gecko) Chrome/124.0 Safari/537.36")

# Every commentum client_type that can appear in media_id_map, in canonical
# map_key preference order (same rule Dartotsu's IdMapper uses: mal first).
CLIENT_ORDER = ["mal", "anilist", "simkl", "kitsu", "mangabaka", "mangaupdates"]


def sql_str(v: str) -> str:
    return "'" + v.replace("'", "''") + "'"


def build_map_key(media_type: str, ids: dict) -> str | None:
    """Deterministic group key: first present id in CLIENT_ORDER wins."""
    for client in CLIENT_ORDER:
        val = ids.get(client)
        if val is not None and str(val).strip().isdigit():
            return f"{media_type}:{client}:{val}"
    return None


class Mapper:
    """Claims (client_type, media_id) -> map_key. First claim wins; conflicts skipped."""

    def __init__(self):
        self.claims = {}   # (client_type, media_id) -> map_key
        self.rows = set()  # (client_type, media_id, map_key, media_type)
        self.conflicts = 0

    def add(self, media_type: str, **ids):
        """ids: mapping of client_type -> raw id (mal=..., anilist=..., ...)."""
        found = []
        for client, val in ids.items():
            if val is None:
                continue
            val = str(val).strip()
            if not val or not val.isdigit():
                continue
            if client not in CLIENT_ORDER:
                continue
            found.append((client, val))
        if len(found) < 2:
            return  # nothing to merge
        key = build_map_key(media_type, ids)
        if not key:
            return
        for client, i in found:
            if not VALID_ID.match(i):
                continue
            claim = (client, i)
            prev = self.claims.get(claim)
            if prev is not None:
                if prev != key:
                    self.conflicts += 1
                continue  # first claim wins
            self.claims[claim] = key
            self.rows.add((client, i, key, media_type))

    def stats(self) -> str:
        by_client = {}
        groups = set()
        for c, _i, k, _m in self.rows:
            by_client[c] = by_client.get(c, 0) + 1
            groups.add(k)
        return (
            f"rows={len(self.rows)} groups={len(groups)} "
            f"by_client={by_client} conflicts_skipped={self.conflicts}"
        )


def load_json_url(url: str, label: str):
    print(f"⬇️  Downloading {label} ({url}) ...", flush=True)
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=180) as r:
        data = json.loads(r.read().decode("utf-8"))
    print(f"   {len(data)} {label} entries", flush=True)
    return data


def load_fribb():
    return load_json_url(FRIBB_URL, "anime")


def seed_anime(mapper: Mapper):
    # Fribb rows carry anilist/mal/simkl/kitsu (+ imdb/tvdb/tmdb, which are
    # not commentum client types and are skipped by Mapper.add).
    for row in load_fribb():
        mapper.add(
            "anime",
            mal=row.get("mal_id"),
            anilist=row.get("anilist_id"),
            simkl=row.get("simkl_id"),
            kitsu=row.get("kitsu_id"),
        )


def seed_manga_dataset(mapper: Mapper):
    """Manga mappings from the same dataset Dartotsu's IdMapper loads.

    Covers mangabaka, anilist, mal, mangaupdates and kitsu in one shot —
    no AniList crawl, no rate limits, ~570k rows.
    """
    for row in load_json_url(MANGA_DATASET_URL, "manga"):
        mapper.add(
            "manga",
            mangabaka=row.get("mangabaka_id"),
            anilist=row.get("anilist_id"),
            mal=row.get("mal_id"),
            mangaupdates=row.get("mangaupdates_id"),
            kitsu=row.get("kitsu_id"),
        )


def seed_manga(mapper: Mapper, max_pages: int = 0):
    query = """
    query ($page: Int) {
      Page(page: $page, perPage: 50) {
        pageInfo { lastPage hasNextPage }
        media(type: MANGA, sort: ID) { id idMal }
      }
    }"""
    page = 1
    last_page = None
    while True:
        body = json.dumps({"query": query, "variables": {"page": page}}).encode()
        req = urllib.request.Request(
            ANILIST_API,
            data=body,
            headers={"Content-Type": "application/json", "User-Agent": USER_AGENT},
        )
        payload = None
        hard_stop = False
        for _attempt in range(5):
            try:
                with urllib.request.urlopen(req, timeout=30) as r:
                    payload = json.loads(r.read().decode())
                break
            except urllib.error.HTTPError as e:
                if e.code == 429:
                    wait = int(e.headers.get("Retry-After", "10") or 10)
                    print(f"   429 on page {page}, waiting {wait}s", flush=True)
                    time.sleep(wait)
                    continue
                # Non-429 (e.g. 400 beyond AniList's page cap) — keep the
                # data collected so far instead of throwing the whole run away.
                print(f"   HTTP {e.code} on page {page} — stopping crawl, keeping {len(mapper.rows)} rows", flush=True)
                hard_stop = True
                break
            except (urllib.error.URLError, TimeoutError, OSError) as e:
                print(f"   network error on page {page} (attempt {_attempt + 1}/5): {e}", flush=True)
                time.sleep(5)
        if payload is None:
            if not hard_stop:
                print(f"   giving up on page {page} — keeping {len(mapper.rows)} rows", flush=True)
            break
        pg = payload.get("data", {}).get("Page", {})
        media = pg.get("media", [])
        info = pg.get("pageInfo", {})
        last_page = info.get("lastPage") or last_page
        for m in media:
            if m.get("idMal"):
                mapper.add("manga", mal=m["idMal"], anilist=m["id"])
        print(f"   manga page {page}/{last_page or '?'} (+{len(media)})", flush=True)
        if hard_stop or info.get("hasNextPage") is False or not media:
            break
        if max_pages and page >= max_pages:
            print(f"   --manga-pages cap reached ({max_pages})", flush=True)
            break
        page += 1
        time.sleep(1.4)  # stay under AniList 90 req/min with margin


def write_sql(mapper: Mapper, out_path: str):
    rows = sorted(mapper.rows)
    with open(out_path, "w", encoding="utf-8") as f:
        f.write("-- Generated by scripts/sync_media_mappings.py\n")
        f.write("BEGIN;\n")
        for i in range(0, len(rows), BATCH):
            chunk = rows[i: i + BATCH]
            values = ",\n".join(
                f"({sql_str(c)}, {sql_str(m)}, {sql_str(k)}, {sql_str(mt)})"
                for c, m, k, mt in chunk
            )
            f.write(
                "INSERT INTO public.media_id_map (client_type, media_id, map_key, media_type) VALUES\n"
                + values
                + "\nON CONFLICT (client_type, media_id) DO UPDATE\n"
                "SET map_key = EXCLUDED.map_key, media_type = EXCLUDED.media_type, updated_at = NOW();\n"
            )
        f.write("COMMIT;\n")
    print(f"📝 wrote {out_path} ({len(rows)} rows)", flush=True)


def main():
    args = sys.argv[1:]
    do_anime = "--no-anime" not in args
    do_manga_dataset = "--no-manga-dataset" not in args
    do_manga = "--manga" in args  # optional AniList crawl (slow, rate limited)
    max_pages = 0
    if "--manga-pages" in args:
        max_pages = int(args[args.index("--manga-pages") + 1])
    out = "/tmp/media_mappings_seed.sql"
    if "--out" in args:
        out = args[args.index("--out") + 1]

    mapper = Mapper()
    t0 = time.time()
    if do_anime:
        seed_anime(mapper)
        print(f"anime: {mapper.stats()}", flush=True)
    if do_manga_dataset:
        seed_manga_dataset(mapper)
        print(f"anime+manga dataset: {mapper.stats()}", flush=True)
    if do_manga:
        seed_manga(mapper, max_pages)
        print(f"anime+manga: {mapper.stats()}", flush=True)
    if not mapper.rows:
        print("❌ no rows produced — refusing to write SQL", flush=True)
        sys.exit(1)
    write_sql(mapper, out)
    print(f"✅ done in {time.time() - t0:.0f}s", flush=True)


if __name__ == "__main__":
    main()
