#!/usr/bin/env python3
"""Generate migration 055: extend points/identity unification to the new
linked providers (trakt, mangabaka, mangaupdates, kitsu).

Source of truth is the *latest* definition of each function:
  - 048: get_unified_user_record, get_user_points(-> base), refresh_user_points,
         spend_user_points
  - 052: get_user_points (wrapper over get_user_points_base)
  - 047: claim_ad_points

Transformations:
  * every `linked_simkl_id` reference gets 4 sibling lines/blocks for the new
    providers (textual `simkl` -> provider substitution keeps formatting),
  * master-lookup OR clauses gain the new providers,
  * the linked-accounts column list is widened to all 7.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MIG = ROOT / "supabase" / "migrations"

NEW_PROVIDERS = ["trakt", "mangabaka", "mangaupdates", "kitsu"]


def extract(path: Path, fn: str) -> str:
    text = path.read_text()
    m = re.search(rf"CREATE OR REPLACE FUNCTION (public\.)?{fn}\(", text)
    if not m:
        sys.exit(f"{fn} not found in {path}")
    start = m.start()
    open_idx = text.index("$$", start) + 2
    close_idx = text.index("$$", open_idx) + 2
    # include the trailing "LANGUAGE ...;" clause on the same line
    line_end = text.index("\n", close_idx)
    return text[start:line_end]


def indent_of(line: str) -> str:
    return line[: len(line) - len(line.lstrip())]


def widen_column_list(line: str) -> str:
    return line.replace(
        "linked_anilist_id, linked_mal_id, linked_simkl_id",
        "linked_anilist_id, linked_mal_id, linked_simkl_id,\n"
        "                   linked_trakt_id, linked_mangabaka_id,\n"
        "                   linked_mangaupdates_id, linked_kitsu_id",
    )


def transform(block: str) -> str:
    lines = block.split("\n")
    out: list[str] = []
    i = 0
    while i < len(lines):
        line = lines[i]

        # 1. column list in claim_ad_points SELECT
        if "linked_anilist_id, linked_mal_id, linked_simkl_id" in line:
            out.append(widen_column_list(line))
            i += 1
            continue

        # 2. master lookup OR clauses:  OR (v_norm_client = 'x' AND linked_x_id = p_user_id)
        m = re.match(
            r"^(\s*)OR \(v_norm_client = '(anilist|mal|simkl)'(\s*)AND linked_\w+_id = p_user_id\)(;?)$",
            line,
        )
        if m:
            out.append(line)
            if m.group(2) == "simkl":
                ind, semi = m.group(1), m.group(4)
                for n, p in enumerate(NEW_PROVIDERS):
                    s = ";" if (n == len(NEW_PROVIDERS) - 1 and semi) else ""
                    out.append(f"{ind}OR (v_norm_client = '{p}' AND linked_{p}_id = p_user_id){s}")
            i += 1
            continue

        # 3. IF-blocks keyed on linked_simkl_id -> clone per new provider
        if re.match(r"^\s*IF .*linked_simkl_id.* THEN\s*$", line):
            depth = 1
            j = i + 1
            while j < len(lines):
                if re.match(r"^\s*IF\b", lines[j]):
                    depth += 1
                elif re.match(r"^\s*END IF;", lines[j]):
                    depth -= 1
                    if depth == 0:
                        break
                j += 1
            block_lines = lines[i : j + 1]
            out.extend(block_lines)
            for p in NEW_PROVIDERS:
                out.append("")
                out.extend(l.replace("simkl", p) for l in block_lines)
            i = j + 1
            continue

        # 4. plain lines mentioning linked_simkl_id -> sibling lines
        if "linked_simkl_id" in line:
            stripped = line.rstrip()
            ends_semi = stripped.endswith(";")
            body = stripped[:-1] if ends_semi else stripped
            starts_or = body.lstrip().startswith("OR ")
            siblings = [body.replace("simkl", p) for p in NEW_PROVIDERS]
            # the original line is no longer the last clause: drop its ';'
            # (the final sibling gets it back below)
            line = body
            if not starts_or:
                # boolean chain continuation: the original line is no longer
                # last, so it needs an OR, and the final sibling must not have
                # one unless the original chain continued past it.
                orig_continues = body.rstrip().endswith("OR")
                if not body.rstrip().endswith("OR"):
                    body = body + " OR"
                line = body
                fixed = []
                for idx, s in enumerate(siblings):
                    last = idx == len(siblings) - 1
                    if last and not orig_continues:
                        fixed.append(s.rstrip()[:-2].rstrip() if s.rstrip().endswith("OR") else s)
                    else:
                        fixed.append(s if s.rstrip().endswith("OR") else s + " OR")
                siblings = fixed
            if ends_semi:
                siblings[-1] += ";"
            out.append(line)
            out.extend(siblings)
            i += 1
            continue

        out.append(line)
        i += 1
    return "\n".join(out)


def main() -> None:
    parts: list[str] = []

    header = """-- ============================================================
-- MIGRATION 055: POINTS / IDENTITY UNIFICATION FOR NEW SERVICES
-- Extends the linked-account unification added in 045-052 from
-- (anilist, mal, simkl) to all 7 commentum providers:
--   anilist, mal, simkl, trakt, mangabaka, mangaupdates, kitsu
--
-- Re-creates the *latest* definition of every function that walks
-- linked_* columns (old migration files are immutable):
--   get_unified_user_record   (048)
--   get_user_points_base      (048, renamed by 052)
--   get_user_points           (052 wrapper, unchanged body)
--   refresh_user_points       (048)
--   spend_user_points         (048)
--   claim_ad_points           (047)
-- ============================================================

"""
    parts.append(header)

    # --- 048 functions -------------------------------------------------
    f = extract(MIG / "048_unify_points_for_linked_accounts.sql", "get_unified_user_record")
    parts.append("-- 1. get_unified_user_record: resolve master row across all providers\n")
    parts.append(transform(f))
    parts.append("\n\n")

    f = extract(MIG / "048_unify_points_for_linked_accounts.sql", "get_user_points")
    f = re.sub(
        r"CREATE OR REPLACE FUNCTION (public\.)?get_user_points\(",
        "CREATE OR REPLACE FUNCTION public.get_user_points_base(",
        f,
        count=1,
    )
    parts.append("-- 2. get_user_points_base: comment/vote/ad counting across linked accounts\n")
    parts.append(transform(f))
    parts.append("\n\n")

    f = extract(MIG / "048_unify_points_for_linked_accounts.sql", "refresh_user_points")
    parts.append("-- 3. refresh_user_points: recompute cache for the whole linked family\n")
    parts.append(transform(f))
    parts.append("\n\n")

    f = extract(MIG / "048_unify_points_for_linked_accounts.sql", "spend_user_points")
    parts.append("-- 4. spend_user_points: spend from the shared balance across providers\n")
    parts.append(transform(f))
    parts.append("\n\n")

    # --- 052 wrapper ---------------------------------------------------
    f = extract(MIG / "052_point_adjustments.sql", "get_user_points")
    parts.append("-- 5. get_user_points: 052 adjustment wrapper (linked match widened)\n")
    parts.append(transform(f))
    parts.append("\n\n")

    # --- 047 claim_ad_points -------------------------------------------
    f = extract(MIG / "047_rename_from_bonus_to_from_ads.sql", "claim_ad_points")
    parts.append("-- 6. claim_ad_points: ad rewards propagate to every linked account\n")
    parts.append(transform(f))
    parts.append("\n")

    out = MIG / "055_new_service_points_unification.sql"
    out.write_text("".join(parts))
    print(f"wrote {out}")


if __name__ == "__main__":
    main()
