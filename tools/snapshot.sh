#!/bin/bash
set -euo pipefail
umask 077
src="$HOME/Library/Application Support/com.wiheads.paste-setapp"
out=${1:?Supply a new private directory on FileVault}
mkdir -m 700 "$out"
cd "$out"
python3 - "$src/db.sqlite" <<'PYTHON'
from pathlib import Path
import sqlite3,sys
src=sqlite3.connect(Path(sys.argv[1]).as_uri()+'?mode=ro',uri=True)
dest=sqlite3.connect("db.sqlite")
src.backup(dest,pages=128)
src.close()
assert dest.execute("pragma journal_mode=delete").fetchone()[0]=="delete"
assert dest.execute("pragma quick_check").fetchall()==[("ok",)]
dest.close()
PYTHON
if test -d "$src/.db_SUPPORT"; then cp -cR "$src/.db_SUPPORT" .; fi
chmod -R go-rwx .
