+++
name = "compact-storage"
summary = "Measure storage before compressing: one canonical store, derived exports regenerable, bulky opaque payloads packed at rest and unpacked at every read boundary, with a one-time repack for older data."

[[trigger]]
paths = ["migrations/", "migration/", "*.sql", "*.proto", "*.avsc", "schema.*", "!*.md"]

[[trigger]]
paths = ["*.rs", "*.py", "*.xsh", "*.ts", "*.tsx", "*.go", "*.rb", "*.java", "*.kt", "*.swift", "*.sh", "!*.md"]
content = ['(?i)\b(CREATE|ALTER|DROP)\s+(TABLE|INDEX|VIEW)\b', '\b(sqlite3|rusqlite|sqlx|diesel|psycopg|sqlalchemy|prisma|drizzle)\b', '(?i)\b(zlib|gzip|deflate|compress|VACUUM)\b', '(?i)\b(raw_[a-z_]+|payload|blob)\b']

[examples]
match = ["db/migrations/0001_init.sql", { path = "src/store.rs", text = "use rusqlite::Connection;\n" }, { path = "app/store.py", text = "import sqlite3\n" }, { path = "src/archive.xsh", text = "compression.transform(dir / \"raw\", dir / \"packed\", format: \"zlib\")\n" }]
skip = [{ path = "fixtures/data.json", text = "CREATE TABLE posts\n" }, { path = "src/math.rs", text = "fn add() {}\n" }, { path = "docs/storage.md", text = "gzip the payload\n" }]
+++

# Compact Storage

Storage footprint is a behavior contract, not an afterthought. Measure it
before changing it, and keep exactly one canonical store.

## Code

- **Measure first.** Byte-account the store before touching it: which
  columns, tables, or files hold the bytes, and what fraction is redundant.
  A 36 MB column in a 48 MB store is a different problem than a 36 MB file
  among 500 MB of media. Do not optimize the second when the first is the
  win, and do not optimize either without numbers.
- **One canonical store, derived exports.** Keep one authoritative store
  (usually the database) and generate every other representation — JSON
  dumps, HTML, single-file bundles — from it on demand. Exports are
  regenerable; never let an export become a second authority that can drift.
- **Pack bulky opaque payloads at rest.** A raw API response, embedded
  document, or other opaque blob that is stored verbatim and only decoded
  when re-derived belongs packed (zlib or gzip, level 6). Mark packed values
  with an unambiguous prefix (`gz:`) so old plain values still decode;
  plain values pass through the unpacker unchanged. Pack on write, unpack
  at every read boundary — enumerate all readers (write path, export path,
  render path) and convert each one; a missed reader serves packed bytes
  as if they were content.
- **Repack lazily, once.** When a format gains packing, repack existing
  rows on the first open after the change: paginated (never materialize a
  whole table), inside one transaction, then `VACUUM` outside the
  transaction to reclaim the space. Rows already packed skip the work, so
  later opens are a no-op scan.
- **Deduplicate media by hash before packing.** Identical files share one
  inode (hard link) keyed by digest. Packing a file that is already
  deduplicated buys nothing, and packing changes identity — dedupe first,
  then decide whether the remainder still needs packing.
- **Do not rebuild a columnar format for a mutable archive.** A compact
  segment format (dictionary-encoded columns, block compression) fits an
  immutable, searchable catalog. A mutable archive with resume, merge,
  and re-derivation semantics keeps a plain database; packing the bulky
  columns captures most of the win without giving up the invariants.

**The test:** the archive re-exports byte-identically (or post-identically)
after packing, and an archive written by the previous version still opens
and re-exports. Measure the store before and after, and report both sizes.

**Report:** the byte accounting you measured, the packing scheme and its
marker, and the store size before and after.
