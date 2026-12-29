"""Apply the Flyway-style migrations (sql/migrations/V###__*.sql) to a PostgreSQL schema.

Used by the MVS harness as a `kind: external` build step:

    "$PYTHON" scripts/apply_migrations.py [extra.sql ...]

The migration files hard-code the production schema `orders_app`. The harness only builds
into scratch `dmt_build*` schemas, so this runner rewrites every literal `orders_app`
identifier to the schema named by BUILD_DATASET before executing. The migration files
themselves are never modified (V001 must stay byte-identical).

Each file runs in ONE transaction (autocommit off) — the same semantics as
`psql -v ON_ERROR_STOP=1 --single-transaction -f`. On any error the transaction is rolled
back and the process exits 1. Extra files given as arguments (e.g. the AC4 rejection-test
script) run after the migrations, with the same substitution and the same transaction rule.

Connection: PG_HOST / PG_PORT / PG_DATABASE / PG_USER / PG_PASSWORD (+ optional
PG_SSLMODE) from the environment. Missing variables fail the run.
"""
from __future__ import annotations

import os
import re
import sys
from pathlib import Path

import psycopg

PROD_SCHEMA = "orders_app"
ROOT = Path(__file__).resolve().parent.parent
MIGRATIONS_DIR = ROOT / "sql" / "migrations"
_VERSION_RE = re.compile(r"^V(\d+)__.+\.sql$")
# Whole-word match so e.g. `orders_application` would not be touched.
_SCHEMA_RE = re.compile(r"\b" + PROD_SCHEMA + r"\b")
_IDENT_RE = re.compile(r"^[a-z_][a-z0-9_]{0,62}$")


def _require_env(name: str) -> str:
    val = os.environ.get(name)
    if not val:
        print(f"[apply_migrations] FAIL: missing environment variable {name}", file=sys.stderr)
        sys.exit(1)
    return val


def migration_files() -> list[Path]:
    files = []
    for p in MIGRATIONS_DIR.iterdir():
        m = _VERSION_RE.match(p.name)
        if m:
            files.append((int(m.group(1)), p))
    return [p for _, p in sorted(files)]


def main(argv: list[str]) -> int:
    schema = _require_env("BUILD_DATASET")
    if not _IDENT_RE.match(schema):
        print(f"[apply_migrations] FAIL: BUILD_DATASET {schema!r} is not a plain lower-case "
              f"identifier", file=sys.stderr)
        return 1
    conninfo = dict(
        host=_require_env("PG_HOST"),
        port=_require_env("PG_PORT"),
        dbname=_require_env("PG_DATABASE"),
        user=_require_env("PG_USER"),
        password=_require_env("PG_PASSWORD"),
    )
    if os.environ.get("PG_SSLMODE"):
        conninfo["sslmode"] = os.environ["PG_SSLMODE"]

    files = migration_files() + [Path(a) if Path(a).is_absolute() else ROOT / a for a in argv]
    if not files:
        print("[apply_migrations] FAIL: no migration files found", file=sys.stderr)
        return 1

    with psycopg.connect(**conninfo, autocommit=False) as conn:
        # Surface RAISE NOTICE output (the check scripts report their evidence this way).
        conn.add_notice_handler(lambda d: print(f"  NOTICE: {d.message_primary}"))
        for path in files:
            sql = _SCHEMA_RE.sub(schema, path.read_text(encoding="utf-8"))
            rel = path.relative_to(ROOT) if path.is_relative_to(ROOT) else path
            try:
                # No bind parameters -> simple query protocol, so a multi-statement file
                # (and DO blocks) run as-is, inside this one transaction.
                conn.execute(sql)
                conn.commit()
            except psycopg.Error as e:
                conn.rollback()
                diag = getattr(e, "diag", None)
                state = getattr(e, "sqlstate", None)
                print(f"[apply_migrations] FAIL {rel} (rolled back): SQLSTATE {state}: "
                      f"{str(e).strip()}", file=sys.stderr)
                if diag is not None and diag.context:
                    print(f"  context: {diag.context}", file=sys.stderr)
                return 1
            print(f"[apply_migrations] OK   {rel} -> schema {schema}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
