#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH='' cd -- "$script_dir/.." && pwd)
shim_dir="$repo_root/dotfiles/base/.local/bin"
work_root="$repo_root/.work/tmp"
mkdir -p "$work_root"
scratch=$(mktemp -d "$work_root/grep-find-shims.XXXXXX") || exit 1
trap 'rm -rf "$scratch"' 0
trap 'exit 1' HUP INT TERM

rg_bin=$(command -v rg) || { printf '%s\n' 'grep-find-shims-test: rg is required' >&2; exit 1; }
fd_bin=$(command -v fd) || { printf '%s\n' 'grep-find-shims-test: fd is required' >&2; exit 1; }

real_grep=
for candidate in /usr/bin/grep /bin/grep; do
    if [ -x "$candidate" ]; then
        real_grep=$candidate
        break
    fi
done
[ -n "$real_grep" ] || { printf '%s\n' 'grep-find-shims-test: system grep not found' >&2; exit 1; }

real_find=
for candidate in /usr/bin/find /bin/find; do
    if [ -x "$candidate" ]; then
        real_find=$candidate
        break
    fi
done
[ -n "$real_find" ] || { printf '%s\n' 'grep-find-shims-test: system find not found' >&2; exit 1; }

shim_bin="$scratch/bin"
tool_bin="$scratch/tools"
fake_bin="$scratch/fake"
work="$scratch/work"
mkdir -p "$shim_bin" "$tool_bin" "$fake_bin" "$work"
ln -s "$shim_dir/grep" "$shim_bin/grep"
ln -s "$shim_dir/find" "$shim_bin/find"
ln -s "$rg_bin" "$tool_bin/rg"
ln -s "$fd_bin" "$tool_bin/fd"
shim_path="$shim_bin:$tool_bin:/usr/bin:/bin"
fake_path="$shim_bin:$fake_bin:$tool_bin:/usr/bin:/bin"

cd "$work" || exit 1
mkdir -p a/b sub .hid .git
printf 'alpha\nbeta\nAlpha\n' > a.txt
printf 'beta\ngamma\n' > b.txt
printf 'alpha\nbeta\n' > sub/c.txt
printf 'alpha rs\n' > a/b/g.rs
printf 'alpha hidden\n' > .hid/h.txt
printf 'alpha git\n' > .git/config
printf 'ignored.txt\n' > .gitignore
printf 'alpha ignored\n' > ignored.txt
printf 'a+b\n' > plus.txt
printf 'x\n' > 'sp ace.txt'
ln -s sub linkdir

nfailed=0
fail() {
    printf 'FAIL: %s\n' "$1"
    nfailed=$((nfailed + 1))
}

compare_grep() {
    label=$1
    shift
    rrc=0
    PATH="$shim_path" "$real_grep" "$@" > "$scratch/real.out" 2> "$scratch/real.err" || rrc=$?
    src=0
    PATH="$shim_path" "$shim_bin/grep" "$@" > "$scratch/shim.out" 2> "$scratch/shim.err" || src=$?
    if [ "$rrc" != "$src" ] || ! cmp -s "$scratch/real.out" "$scratch/shim.out"; then
        fail "grep $label (real rc=$rrc shim rc=$src)"
        return
    fi
    printf 'ok: grep %s\n' "$label"
}

compare_grep_sorted() {
    label=$1
    shift
    rrc=0
    PATH="$shim_path" "$real_grep" "$@" > "$scratch/real.out" 2> "$scratch/real.err" || rrc=$?
    src=0
    PATH="$shim_path" "$shim_bin/grep" "$@" > "$scratch/shim.out" 2> "$scratch/shim.err" || src=$?
    sort "$scratch/real.out" > "$scratch/real.sorted"
    sort "$scratch/shim.out" > "$scratch/shim.sorted"
    if [ "$rrc" != "$src" ] || ! cmp -s "$scratch/real.sorted" "$scratch/shim.sorted"; then
        fail "grep $label (real rc=$rrc shim rc=$src)"
        return
    fi
    printf 'ok: grep %s\n' "$label"
}

compare_grep_stdin() {
    label=$1
    input=$2
    shift 2
    rrc=0
    PATH="$shim_path" "$real_grep" "$@" < "$input" > "$scratch/real.out" 2> "$scratch/real.err" || rrc=$?
    src=0
    PATH="$shim_path" "$shim_bin/grep" "$@" < "$input" > "$scratch/shim.out" 2> "$scratch/shim.err" || src=$?
    if [ "$rrc" != "$src" ] || ! cmp -s "$scratch/real.out" "$scratch/shim.out"; then
        fail "grep $label (real rc=$rrc shim rc=$src)"
        return
    fi
    printf 'ok: grep %s\n' "$label"
}

compare_find() {
    label=$1
    shift
    rrc=0
    PATH="$shim_path" "$real_find" "$@" > "$scratch/real.out" 2> "$scratch/real.err" || rrc=$?
    src=0
    PATH="$shim_path" "$shim_bin/find" "$@" > "$scratch/shim.out" 2> "$scratch/shim.err" || src=$?
    sort "$scratch/real.out" > "$scratch/real.sorted"
    sort "$scratch/shim.out" > "$scratch/shim.sorted"
    if [ "$rrc" != "$src" ] || ! cmp -s "$scratch/real.sorted" "$scratch/shim.sorted"; then
        fail "find $label (real rc=$rrc shim rc=$src)"
        return
    fi
    printf 'ok: find %s\n' "$label"
}

compare_grep 'basic file' alpha a.txt
compare_grep 'flags' -n -i -v -w -x alpha a.txt
compare_grep_sorted 'count partial' -c alpha a.txt b.txt
compare_grep_sorted 'count zero' -c zzz a.txt b.txt
compare_grep 'files with matches' -l alpha a.txt b.txt
compare_grep 'quiet match' -q alpha a.txt
compare_grep 'quiet miss' -q zzz a.txt
compare_grep_sorted 'only matching' -o 'a.' a.txt b.txt
compare_grep 'max count' -m1 -n a a.txt
compare_grep 'after context' -A1 -n alpha a.txt
compare_grep 'before context' -B1 -n beta a.txt
compare_grep 'context' -C1 -n beta a.txt
compare_grep 'no filename' -h alpha a.txt b.txt
compare_grep 'with filename' -H alpha a.txt
compare_grep 'byte offset' -b -o alpha a.txt
compare_grep 'fixed string' -F 'a.' a.txt plus.txt
compare_grep_sorted 'extended regex' -E 'alpha|gamma' a.txt b.txt
compare_grep_sorted 'multiple patterns' -n -e alpha -e beta a.txt b.txt
compare_grep 'double dash pattern' -- -alpha a.txt
compare_grep 'no messages' -s alpha missing
compare_grep 'missing file' alpha missing
compare_grep 'directory without recursive' alpha sub
compare_grep 'files without match fallback' -L alpha a.txt b.txt
compare_grep 'include fallback' --include='*.txt' -r alpha .
compare_grep 'pattern file fallback' -f /dev/null a.txt
compare_grep 'symlink path fallback' alpha linkdir
compare_grep 'perl regexp fallback' -P 'alpha' a.txt
compare_grep 'bre escape fallback' 'a\+b' plus.txt plus.txt
compare_grep 'ere letter escape fallback' -E '\d' a.txt
compare_grep_sorted 'recursive dot' -r alpha .
compare_grep_sorted 'recursive no path' -r alpha
compare_grep_sorted 'recursive follow fallback' -R alpha .
compare_grep_sorted 'recursive symlink path fallback' -r alpha linkdir
printf 'alpha\nbeta\n' > "$scratch/stdin.txt"
compare_grep_stdin 'stdin implicit' "$scratch/stdin.txt" alpha
compare_grep_stdin 'stdin dash' "$scratch/stdin.txt" alpha -

compare_find 'name' . -name '*.txt'
compare_find 'iname' . -iname '*.txt'
compare_find 'type f' . -type f
compare_find 'type d' . -type d
compare_find 'type l' . -type l
compare_find 'max depth 1' . -maxdepth 1
compare_find 'max depth 0' . -maxdepth 0
compare_find 'max depth 0 type f' . -maxdepth 0 -type f
compare_find 'min depth 1' . -mindepth 1 -maxdepth 1
compare_find 'min depth 2' . -mindepth 2
compare_find 'no expression' .
compare_find 'print action' . -name '*.txt' -print
compare_find 'sub path' sub -name '*.TXT'
compare_find 'sub trailing slash' sub/ -name '*.TXT'
compare_find 'root only trailing slash' sub/ -maxdepth 0
compare_find 'name star root' . -maxdepth 1 -name '*'
compare_find 'name spaces' . -maxdepth 1 -name 'sp ace.txt'
compare_find 'multiple paths' a sub -name '*.txt'
compare_find 'follow symlink' -L . -name '*.txt'
compare_find 'xdev' . -xdev -type f
compare_find 'print before predicate fallback' . -print -name '*.txt'
compare_find 'or fallback' . -name '*.txt' -o -name '*.rs'
compare_find 'exec fallback' . -name '*.txt' -exec printf '%s\n' '{}' ';'
compare_find 'path fallback' . -path './a/*'
compare_find 'regex fallback' . -regex '.*txt'
compare_find 'file path fallback' a.txt
compare_find 'missing path fallback' missing
compare_find 'symlink path fallback' linkdir

rrc=0
PATH="$shim_path" "$real_find" . -name '*.txt' -print0 > "$scratch/real.out" || rrc=$?
src=0
PATH="$shim_path" "$shim_bin/find" . -name '*.txt' -print0 > "$scratch/shim.out" || src=$?
tr '\0' '\n' < "$scratch/real.out" | sort > "$scratch/real.sorted"
tr '\0' '\n' < "$scratch/shim.out" | sort > "$scratch/shim.sorted"
if [ "$rrc" != "$src" ] || ! cmp -s "$scratch/real.sorted" "$scratch/shim.sorted"; then
    fail "find print0 (real rc=$rrc shim rc=$src)"
else
    printf 'ok: find print0\n'
fi

cat > "$fake_bin/rg" <<'EOF'
#!/bin/sh
printf 'RG:'
for arg in "$@"; do
    printf ' [%s]' "$arg"
done
printf '\n'
EOF
cat > "$fake_bin/fd" <<'EOF'
#!/bin/sh
printf 'FD:'
for arg in "$@"; do
    printf ' [%s]' "$arg"
done
printf '\n'
EOF
chmod +x "$fake_bin/rg" "$fake_bin/fd"

got=$(PATH="$fake_path" "$shim_bin/grep" -ni -E 'alpha|beta' a.txt b.txt)
wanted='RG: [--no-config] [--color=never] [--no-ignore] [--hidden] [--line-number] [--ignore-case] [-e] [alpha|beta] [a.txt] [b.txt]'
if [ "$got" = "$wanted" ]; then
    printf 'ok: grep translates through rg\n'
else
    fail "grep translated arguments differ: $got"
fi

got=$(PATH="$fake_path" "$shim_bin/grep" -F 'a.' plus.txt)
wanted='RG: [--no-config] [--color=never] [--no-ignore] [--hidden] [--fixed-strings] [-e] [a.] [plus.txt]'
if [ "$got" = "$wanted" ]; then
    printf 'ok: grep passes fixed-string mode to rg\n'
else
    fail "grep fixed-string arguments differ: $got"
fi

got=$(PATH="$fake_path" "$shim_bin/grep" -L alpha a.txt b.txt)
if [ "$got" = 'b.txt' ]; then
    printf 'ok: grep unsupported invocation falls back to real grep\n'
else
    fail "grep unsupported invocation did not fall back: $got"
fi

got=$(PATH="$fake_path" "$shim_bin/find" . -name '*.txt' -type f -maxdepth 2)
wanted='FD: [--hidden] [--no-ignore] [--color=never] [--format] [{}] [-t] [f] [-s] [--glob] [--max-depth=2] [--] [*.txt] [.]'
if [ "$got" = "$wanted" ]; then
    printf 'ok: find translates through fd\n'
else
    fail "find translated arguments differ: $got"
fi

got=$(PATH="$fake_path" "$shim_bin/find" -L . -iname '*.TXT' -print0)
wanted='FD: [--hidden] [--no-ignore] [--color=never] [--format] [{}] [-L] [-i] [--glob] [--print0] [--] [*.TXT] [.]'
if [ "$got" = "$wanted" ]; then
    printf 'ok: find passes follow, case, and print0 modes to fd\n'
else
    fail "find translated arguments differ: $got"
fi

got=$(PATH="$fake_path" "$shim_bin/find" . -name '*.txt' -o -name '*.rs')
case "$got" in
    'FD:'*)
        fail "find unsupported invocation unexpectedly reached fd: $got"
        ;;
    *)
        printf 'ok: find unsupported invocation falls back to real find\n'
        ;;
esac

if [ "$nfailed" -ne 0 ]; then
    printf '%s grep/find shim check(s) failed\n' "$nfailed" >&2
    exit 1
fi
