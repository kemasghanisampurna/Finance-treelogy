"""Writes the Singapore copies of the two env files on the VPS, next to the live ones.

    sudo python3 prepare_env.py OLD_REF NEW_REF OLD_POOLER NEW_POOLER NEW_PUBLISHABLE_KEY < secret

The new project's secret key arrives on stdin so it never appears on a command line. The live
files are only read; the switch step copies the .sg files over them.
"""

import os
import shutil
import sys

old_ref, new_ref, old_pooler, new_pooler, new_publishable = sys.argv[1:6]
secret = sys.stdin.read().strip()
if not secret.startswith("sb_secret_"):
    sys.exit("secret key missing or malformed on stdin")

url = f"https://{new_ref}.supabase.co"


def rewrite(src: str, edits: dict) -> None:
    dst = src + ".sg"
    lines = open(src).read().splitlines()
    seen = []
    out = []
    for line in lines:
        key = line.split("=", 1)[0]
        if key in edits and not line.lstrip().startswith("#"):
            out.append(edits[key](line))
            seen.append(key)
        else:
            out.append(line)
    missing = sorted(set(edits) - set(seen))
    if missing:
        sys.exit(f"{src}: expected keys not found: {', '.join(missing)}")
    with open(dst, "w") as handle:
        handle.write("\n".join(out) + "\n")
    shutil.copymode(src, dst)
    st = os.stat(src)
    os.chown(dst, st.st_uid, st.st_gid)
    left = sum(old_ref in line for line in out)
    print(f"  {dst}: changed {', '.join(seen)}; references to the old project left: {left}")


rewrite("/etc/treelogy/env", {
    "SUPABASE_URL": lambda line: f"SUPABASE_URL={url}",
    "SUPABASE_SECRET_KEY": lambda line: f"SUPABASE_SECRET_KEY={secret}",
    "SUPABASE_PUBLISHED_KEY": lambda line: f"SUPABASE_PUBLISHED_KEY={new_publishable}",
})
rewrite("/etc/treelogy-finance/api.env", {
    "DATABASE_URL": lambda line: line.replace(f"fin_app.{old_ref}", f"fin_app.{new_ref}").replace(old_pooler, new_pooler),
    "SUPABASE_URL": lambda line: f"SUPABASE_URL={url}",
    "SUPABASE_PUBLISHABLE_KEY": lambda line: f"SUPABASE_PUBLISHABLE_KEY={new_publishable}",
})
