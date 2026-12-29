#!/usr/bin/env python3
"""Run a .sql file against PostgreSQL the way ``psql -v ON_ERROR_STOP=1 -f FILE`` does.

psql is not installed on every host that has to apply the migrations (the
validation VM, for one), and the migrations use ``COPY ... FROM STDIN`` with
in-line data, which a plain driver ``execute()`` cannot run. This runner is the
psql-compatible stand-in. Where psql is available,

    psql -v ON_ERROR_STOP=1 -f sql/migrations/V002__load_regions_customers.sql

is equivalent (apart from the --schema-map rewrite described below).

Behaviour
---------
* Connects with psycopg from ``PG_HOST``, ``PG_PORT``, ``PG_DATABASE``,
  ``PG_USER``, ``PG_PASSWORD`` (and optional ``PG_SSLMODE``). Exits 2 if a
  required variable is missing. It never passes its own ``options=``, so a
  ``PGOPTIONS`` search_path set by the caller (e.g. the validation harness)
  is honoured by libpq.
* Splits the file into statements on ``;`` while respecting single-quoted
  strings (including ``E''``), double-quoted identifiers, dollar quoting,
  ``--`` line comments and nested ``/* */`` block comments.
* Autocommit is on, so ``BEGIN`` / ``COMMIT`` in the file control the
  transaction exactly as under psql.
* ``COPY ... FROM STDIN;`` takes the following lines, up to a line holding only
  ``\\.``, as its data and streams them as raw bytes through
  ``cursor.copy()`` (COPY text format), so ``\\N`` and UTF-8 arrive unchanged.
* Prints each command tag (``BEGIN``, ``COPY 3``, ``INSERT 0 3`` ...), like psql.
* Stops at the first error: rolls back an open transaction, prints the error
  and the statement's line number to stderr, exits 1 (ON_ERROR_STOP).
* ``--schema-map orders_app=<schema>`` (repeatable) rewrites the identifier
  token ``orders_app`` (word boundary, only in SQL code: never inside string
  literals, quoted identifiers, comments or COPY data) to ``<schema>``.
  Default: ``orders_app=$BUILD_DATASET`` when ``BUILD_DATASET`` is set, so a
  harness build lands in its scratch schema and never touches a real
  ``orders_app``. Without the flag or the variable the file runs unchanged.
  ``--no-schema-map`` disables the default.

psql backslash meta-commands (``\\set``, ``\\i`` ...) are not supported; a file
that uses them fails with exit 1 rather than being half-applied.
"""
from __future__ import annotations

import argparse
import os
import re
import sys
from dataclasses import dataclass, field

import psycopg

REQUIRED_ENV = ("PG_HOST", "PG_PORT", "PG_DATABASE", "PG_USER", "PG_PASSWORD")
_PLAIN_IDENT = re.compile(r"^[a-z_][a-z0-9_$]*$")
_COPY_STDIN = re.compile(r"^\s*COPY\b.*\bFROM\s+STDIN\b", re.IGNORECASE | re.DOTALL)
_DOLLAR_TAG = re.compile(r"\$([A-Za-z_][A-Za-z0-9_]*)?\$")


@dataclass
class Statement:
    sql: str            # statement text with schema map applied (no trailing ';')
    code_only: str      # comments/literals blanked: used to classify the statement
    line: int           # 1-based line where the statement starts
    copy_data: bytes | None = None
    pieces: list = field(default_factory=list)


def quote_ident(name: str) -> str:
    if _PLAIN_IDENT.match(name):
        return name
    return '"' + name.replace('"', '""') + '"'


class SqlFileParser:
    """psql-like splitter: yields Statement objects, with COPY data attached."""

    def __init__(self, text: str, schema_map: dict[str, str]):
        self.text = text
        self.n = len(text)
        self.pos = 0
        self.line = 1
        self.map_re = None
        self.schema_map = schema_map
        if schema_map:
            alts = "|".join(re.escape(k) for k in sorted(schema_map, key=len, reverse=True))
            self.map_re = re.compile(r"(?<![A-Za-z0-9_$])(" + alts + r")(?![A-Za-z0-9_$])")

    def _map_code(self, chunk: str) -> str:
        if not self.map_re:
            return chunk
        return self.map_re.sub(lambda m: quote_ident(self.schema_map[m.group(1)]), chunk)

    def statements(self):
        while True:
            st = self._next_statement()
            if st is None:
                return
            if _COPY_STDIN.match(st.code_only):
                st.copy_data = self._read_copy_data(st.line)
            yield st

    def _next_statement(self) -> Statement | None:
        t, n = self.text, self.n
        out: list[str] = []       # mapped SQL text
        code: list[str] = []      # code-only view (comments/literals replaced by spaces)
        code_buf: list[str] = []  # pending unmapped code chunk
        start_line = None

        def flush_code():
            if code_buf:
                chunk = "".join(code_buf)
                out.append(self._map_code(chunk))
                code.append(chunk)
                code_buf.clear()

        def other(s: str, keep_in_out: bool = True):
            flush_code()
            if keep_in_out:
                out.append(s)
            code.append(" ")

        while self.pos < n:
            c = t[self.pos]
            if start_line is None and not c.isspace():
                # psql meta-command at statement start
                if c == "\\":
                    raise SyntaxError(f"line {self.line}: psql meta-commands are not supported")
                if not t.startswith("--", self.pos) and not t.startswith("/*", self.pos):
                    start_line = self.line
            if c == "-" and t.startswith("--", self.pos):
                end = t.find("\n", self.pos)
                end = n if end == -1 else end
                other(t[self.pos:end], keep_in_out=start_line is not None)
                self.pos = end
                continue
            if c == "/" and t.startswith("/*", self.pos):
                depth, i = 1, self.pos + 2
                while i < n and depth:
                    if t.startswith("/*", i):
                        depth, i = depth + 1, i + 2
                    elif t.startswith("*/", i):
                        depth, i = depth - 1, i + 2
                    else:
                        i += 1
                if depth:
                    raise SyntaxError(f"line {self.line}: unterminated /* comment")
                seg = t[self.pos:i]
                other(seg, keep_in_out=start_line is not None)
                self.line += seg.count("\n")
                self.pos = i
                continue
            if c == "'":
                backslash = self.pos > 0 and t[self.pos - 1] in "eE" and (
                    self.pos < 2 or not (t[self.pos - 2].isalnum() or t[self.pos - 2] == "_"))
                i = self.pos + 1
                while True:
                    if i >= n:
                        raise SyntaxError(f"line {self.line}: unterminated string literal")
                    if backslash and t[i] == "\\":
                        i += 2
                        continue
                    if t[i] == "'":
                        if i + 1 < n and t[i + 1] == "'":
                            i += 2
                            continue
                        i += 1
                        break
                    i += 1
                seg = t[self.pos:i]
                other(seg)
                self.line += seg.count("\n")
                self.pos = i
                continue
            if c == '"':
                i = self.pos + 1
                while True:
                    if i >= n:
                        raise SyntaxError(f"line {self.line}: unterminated quoted identifier")
                    if t[i] == '"':
                        if i + 1 < n and t[i + 1] == '"':
                            i += 2
                            continue
                        i += 1
                        break
                    i += 1
                seg = t[self.pos:i]
                other(seg)
                self.line += seg.count("\n")
                self.pos = i
                continue
            if c == "$":
                prev = t[self.pos - 1] if self.pos else " "
                m = _DOLLAR_TAG.match(t, self.pos)
                if m and not (prev.isalnum() or prev == "_"):
                    tag = m.group(0)
                    end = t.find(tag, m.end())
                    if end == -1:
                        raise SyntaxError(f"line {self.line}: unterminated dollar-quoted string")
                    seg = t[self.pos:end + len(tag)]
                    other(seg)
                    self.line += seg.count("\n")
                    self.pos = end + len(tag)
                    continue
            if c == ";":
                self.pos += 1
                flush_code()
                sql = "".join(out).strip()
                if not sql:
                    start_line = None
                    out.clear(); code.clear()
                    continue
                return Statement(sql=sql, code_only="".join(code).strip(), line=start_line or self.line)
            if c == "\n":
                self.line += 1
            if start_line is not None:
                code_buf.append(c)
            self.pos += 1

        flush_code()
        sql = "".join(out).strip()
        if sql:
            return Statement(sql=sql, code_only="".join(code).strip(), line=start_line or self.line)
        return None

    def _read_copy_data(self, stmt_line: int) -> bytes:
        """Data starts on the line after the COPY command and ends at a line '\\.'."""
        t = self.text
        nl = t.find("\n", self.pos)
        if nl == -1:
            raise SyntaxError(f"line {stmt_line}: COPY FROM STDIN without data")
        rest_of_line = t[self.pos:nl].strip()
        if rest_of_line and not rest_of_line.startswith("--"):
            raise SyntaxError(f"line {self.line}: unexpected text after COPY FROM STDIN: {rest_of_line!r}")
        self.pos = nl + 1
        self.line += 1
        rows: list[str] = []
        while True:
            if self.pos >= self.n:
                raise SyntaxError(f"line {stmt_line}: COPY data not terminated by '\\.'")
            nl = t.find("\n", self.pos)
            end = self.n if nl == -1 else nl
            raw = t[self.pos:end]
            self.pos = end + 1 if nl != -1 else self.n
            self.line += 1
            if raw.rstrip("\r") == "\\.":
                break
            rows.append(raw + "\n")
        return "".join(rows).encode("utf-8")


def connect() -> psycopg.Connection:
    missing = [v for v in REQUIRED_ENV if not os.environ.get(v)]
    if missing:
        print(f"run_sql_file: missing connection variable(s): {', '.join(missing)}", file=sys.stderr)
        sys.exit(2)
    kwargs = dict(
        host=os.environ["PG_HOST"], port=os.environ["PG_PORT"], dbname=os.environ["PG_DATABASE"],
        user=os.environ["PG_USER"], password=os.environ["PG_PASSWORD"],
        application_name="run_sql_file",
    )
    if os.environ.get("PG_SSLMODE"):
        kwargs["sslmode"] = os.environ["PG_SSLMODE"]
    # No options= on purpose: libpq picks up PGOPTIONS (the harness search_path).
    return psycopg.connect(autocommit=True, **kwargs)


def parse_schema_map(values: list[str] | None, use_default: bool) -> dict[str, str]:
    mapping: dict[str, str] = {}
    if values:
        for v in values:
            if "=" not in v:
                raise SystemExit(f"run_sql_file: bad --schema-map {v!r}, expected FROM=TO")
            src, dst = (s.strip() for s in v.split("=", 1))
            if not src or not dst:
                raise SystemExit(f"run_sql_file: bad --schema-map {v!r}, expected FROM=TO")
            mapping[src] = dst
    elif use_default and os.environ.get("BUILD_DATASET"):
        mapping["orders_app"] = os.environ["BUILD_DATASET"]
    return {k: v for k, v in mapping.items() if k != v}


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("file", help="SQL file to run")
    ap.add_argument("--schema-map", action="append", metavar="FROM=TO",
                    help="rewrite schema identifier FROM to TO (default orders_app=$BUILD_DATASET)")
    ap.add_argument("--no-schema-map", action="store_true", help="never rewrite schema names")
    args = ap.parse_args(argv)

    schema_map = {} if args.no_schema_map else parse_schema_map(args.schema_map, use_default=True)
    with open(args.file, "rb") as fh:
        text = fh.read().decode("utf-8")
    if text.startswith("\ufeff"):
        text = text[1:]
    if schema_map:
        print("run_sql_file: schema map " + ", ".join(f"{k} -> {v}" for k, v in schema_map.items()),
              file=sys.stderr)

    parser = SqlFileParser(text, schema_map)
    conn = connect()
    st = None
    try:
        with conn.cursor() as cur:
            for st in parser.statements():
                if st.copy_data is not None:
                    with cur.copy(st.sql) as cp:
                        cp.write(st.copy_data)
                else:
                    cur.execute(st.sql)
                print(cur.statusmessage or "", flush=True)
    except (psycopg.Error, SyntaxError) as exc:
        where = f" (statement at {args.file}:{st.line})" if st is not None and isinstance(exc, psycopg.Error) else ""
        print(f"run_sql_file: ERROR{where}: {str(exc).strip()}", file=sys.stderr)
        try:
            if conn.info.transaction_status != psycopg.pq.TransactionStatus.IDLE:
                conn.execute("ROLLBACK")
                print("run_sql_file: transaction rolled back", file=sys.stderr)
        except psycopg.Error:
            pass
        return 1
    finally:
        conn.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
