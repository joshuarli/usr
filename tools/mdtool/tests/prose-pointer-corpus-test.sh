#!/bin/sh
set -eu
root=$(git rev-parse --show-toplevel)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
cat > "$scratch/oracle.py" <<'PY'
import collections, importlib.util, json, pathlib, subprocess, sys

root = pathlib.Path(sys.argv[1])
scratch = pathlib.Path(sys.argv[2])
p = root / "tools/mdtool/src/mdtool.py"
spec = importlib.util.spec_from_file_location("mdtool", p)
md = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = md
spec.loader.exec_module(md)
selected = {}
count = collections.Counter()
paths = [p for raw in subprocess.check_output(["git", "ls-files", "-z"], cwd=root).split(b"\0")
         if raw and (p := raw.decode("utf-8")) and "\n" not in p and
         not (root / p).is_symlink() and (root / p).is_file()]
for p in sorted(paths):
    ext = pathlib.Path(p).suffix.lower()
    if ext not in md.COMMENT_EXTS or md.VENDORED.search(p) or count[ext] >= 5:
        continue
    entry = root / p
    if entry.stat().st_size > 32768:
        continue
    try:
        selected[p] = entry.read_bytes().decode("utf-8")
    except UnicodeDecodeError:
        continue
    count[ext] += 1
assert len(selected) >= 10 and len(count) >= 3, count
raw_comments = md.source_comments
audit = collections.Counter()
span_ledger = {}
def lexical_only(file, text, docstrings=True):
    lexical = raw_comments(file, text, docstrings=False)
    if pathlib.Path(file).suffix.lower() == ".py":
        with_ast = raw_comments(file, text, docstrings=True)
        # The oracle appends its documented AST-selected spans after lexical
        # spans. Explicitly separate just that trailing contribution; don't
        # remove lexical findings by line or message (which could collide).
        assert with_ast[:len(lexical)] == lexical, file
        audit["ast_spans_excluded"] += len(with_ast) - len(lexical)
    span_ledger[file] = [{"line": line, "text": value} for line, value in lexical]
    return lexical
md.source_comments = lexical_only
findings = md.pointer_findings(paths, selected)
(scratch / "paths").write_text("".join(p + "\n" for p in paths))
(scratch / "selected").write_text("".join(p + "\n" for p in selected))
(scratch / "old-spans").write_text(json.dumps(span_ledger, ensure_ascii=False))
with (scratch / "old").open("w") as output:
    original = sys.stdout
    try:
        sys.stdout = output
        assert md.emit(findings, len(selected), quiet=True, json_mode=True) == 0
    finally:
        sys.stdout = original
print("files", len(selected), "types", dict(sorted(count.items())),
      "tracked", len(paths), "document_paths", sum(md.markdown(p) for p in paths),
      "oracle_findings", len(findings), "excluded", dict(audit))
PY
PYTHONDONTWRITEBYTECODE=1 python3 "$scratch/oracle.py" "$root" "$scratch"
sh "$root/bootstrap/xsh-run" x86_64-unknown-linux-musl "$root/bootstrap/xsh-runtime.lock" --startup
export XSH_MODULE_PATH="$root/tools/mdtool"
status=0
sh "$root/bootstrap/xsh-run" x86_64-unknown-linux-musl "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/tests/prose-pointer-corpus-driver.xsh" -- "$root" "$scratch/paths" "$scratch/selected" "$scratch/new-spans" >"$scratch/new" 2>"$scratch/new.err" || status=$?
if test "$status" -ne 0 || test -s "$scratch/new.err"; then
  printf 'native exit=%s\n' "$status" >&2
  head -n 60 "$scratch/new.err" >&2
  exit 1
fi
python3 - "$scratch/old" "$scratch/new" "$scratch/old-spans" "$scratch/new-spans" <<'PY'
import collections, json, pathlib, sys
a,b=(pathlib.Path(p).read_bytes() for p in sys.argv[1:3])
old,new=(collections.Counter(s.splitlines()) for s in (a,b))
def by_kind(rows):
    totals=collections.Counter()
    for row, n in rows.items():
        f=json.loads(row)
        totals[f["code"], pathlib.Path(f["file"]).suffix] += n
    return dict(sorted(totals.items()))
print("oracle",by_kind(old), "native",by_kind(new))
print("missing",by_kind(old-new),"extra",by_kind(new-old),"byte_identical",a==b)
for side, rows in (("missing", old-new), ("extra", new-old)):
    for row in sorted(rows)[:10]:
        print(side,row.decode("utf-8"))
old_spans,new_spans=(json.loads(pathlib.Path(p).read_bytes()) for p in sys.argv[3:5])
changed=[p for p in sorted(old_spans.keys() | new_spans.keys()) if old_spans.get(p)!=new_spans.get(p)]
print("comment_spans", sum(map(len, old_spans.values())), sum(map(len, new_spans.values())),
      "span_mismatch_files", dict(collections.Counter(pathlib.Path(p).suffix for p in changed)))
for p in changed[:10]:
    a_rows,b_rows=old_spans.get(p, []),new_spans.get(p, [])
    first=next((i for i,(src,dst) in enumerate(zip(a_rows,b_rows)) if src!=dst),min(len(a_rows),len(b_rows)))
    print("span mismatch", p, "old/new lengths",len(a_rows),len(b_rows),"first index",first,
          "old/new lines",[row[first]["line"] if first<len(row) else None for row in (a_rows,b_rows)])
sys.exit(a!=b or bool(changed))
PY
