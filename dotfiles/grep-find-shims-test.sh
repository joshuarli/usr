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
mkdir bin
printf 'alpha\0x\nneedle here\n' > bin/zero
{ printf 'needle\n'; yes y | head -n 50000; printf '\0needle\n'; } > bin/late
printf '\377\376n\0e\0e\0d\0l\0e\0' > bin/utf16
printf 'needle\351\n' > bin/latin1
# shellcheck disable=SC2016 # `$b` is text to search for
printf 'a^b\na$b\n*foo\nafoo\n[z]\na&&b\nfoo.bar\n' > signs.txt

nfailed=0
fail() {
    printf 'FAIL: %s\n' "$1"
    nfailed=$((nfailed + 1))
}

# Shows what the last comparison saw, since macOS runs this only on GitHub.
show_difference() {
    diff "$scratch/real.sorted" "$scratch/shim.sorted" | sed -n '1,6s/^/    /p' || :
    sed -n '1,3s/^/    stderr: /p' "$scratch/shim.err"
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
        show_difference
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


# shellcheck disable=SC2016
compare_grep 'dollar in the middle' 'a$b' signs.txt
compare_grep 'caret in the middle' 'a^b' signs.txt
# shellcheck disable=SC2016
compare_grep_sorted 'recursive dollar in the middle' -rn 'a$b' .
compare_grep_sorted 'recursive caret in the middle' -rn 'a^b' .
compare_grep_sorted 'recursive leading star' -r '*foo' .
compare_grep_sorted 'recursive set with a doubled sign' -r 'foo[a&&b.]' .
compare_grep_sorted 'recursive set that starts with a bracket' -r '[]z]' .
for option in -l -n -c -v -o -q -h; do
    compare_grep_sorted "recursive $option in files that are not text" -r $option needle bin
done
compare_grep_sorted 'recursive case' -rin NEEDLE bin sub

# A pipe on standard input is not what `-r` without a path reads.
printf 'x\n' | PATH="$shim_path" "$real_grep" -r alpha > "$scratch/real.out" 2>&1 || :
printf 'x\n' | PATH="$shim_path" "$shim_bin/grep" -r alpha > "$scratch/shim.out" 2>&1 || :
sort "$scratch/real.out" > "$scratch/real.sorted"
sort "$scratch/shim.out" > "$scratch/shim.sorted"
if cmp -s "$scratch/real.sorted" "$scratch/shim.sorted"; then
    printf 'ok: grep recursive with a pipe on standard input\n'
else
    fail 'grep recursive with a pipe on standard input'
fi

# More files than one command line holds.
mkdir many
i=0
while [ "$i" -lt 9000 ]; do
    printf 'many\n' > "many/a-name-that-makes-the-list-of-files-longer-than-one-command-may-be-$i"
    i=$((i + 1))
done
compare_grep_sorted 'recursive with thousands of matching files' -rl many many
rm -r many

if [ "$(id -u)" != 0 ]; then
    mkdir -p shut/sub
    printf 'alpha\n' > shut/sub/a.txt
    chmod 0 shut/sub
    compare_grep_sorted 'recursive with a folder that cannot be read' -r alpha shut a
    compare_find 'folder that cannot be read' shut -name '*.txt'
    chmod 700 shut/sub
fi
compare_find 'character class' . -name '[[:lower:]]*'
compare_find 'name that is not UTF-8' .

# rg only lists files. It must see text that every match contains, and never a call it can't help with.
cat > "$fake_bin/rg" <<EOF
#!/bin/sh
printf '%s\n' "\$*" > "$scratch/rg.args"
exec "$rg_bin" "\$@"
EOF
chmod +x "$fake_bin/rg"
asks_rg() {
    wanted=$1
    shift
    : > "$scratch/rg.args"
    PATH="$fake_path" "$shim_bin/grep" "$@" > /dev/null 2>&1 < /dev/null || :
    got=$(sed 's/.*--fixed-strings //' "$scratch/rg.args")
    if [ "$got" = "$wanted" ]; then
        printf 'ok: rg is asked for "%s" by grep %s\n' "$wanted" "$*"
    else
        fail "grep $* asked rg for \"$got\", not \"$wanted\""
    fi
}
asks_rg '-e alpha -- .' -rn alpha .
asks_rg '--ignore-case -e alpha -- a sub' -rni alpha a sub
asks_rg '-e alpha -e ga -e gamma -- .' -rE 'alpha|gam+a|gamma$' .
asks_rg '-e alpha -e beta -- .' -r 'alpha\|beta' .
asks_rg '-e beta. -- .' -r '^a.*[[:space:]_]beta\.x*' .
asks_rg '-e a.b*c -- .' -rF 'a.b*c' .
asks_rg '--ignore-case -e nclude -- .' -ri include .
asks_rg '' -r 'a.b' .
asks_rg '' -rE '(alpha|beta)' .
asks_rg '' -rv alpha .
asks_rg '' -rc alpha .
asks_rg '' -r alpha a.txt
asks_rg '' alpha a.txt
POSIXLY_CORRECT=1
export POSIXLY_CORRECT
asks_rg '' -rn alpha .
unset POSIXLY_CORRECT
# On macOS /bin/sh is Bash. The `bash` on PATH can be a wrapper.
bash_bin=/bin/bash
[ -x "$bash_bin" ] || bash_bin=/usr/bin/bash
if [ -x "$bash_bin" ]; then
    ln -s "$bash_bin" "$scratch/sh"
    : > "$scratch/rg.args"
    PATH="$fake_path" "$scratch/sh" "$shim_dir/grep" -rn 'alph*a\.b' . > /dev/null 2>&1 < /dev/null || :
    if [ -s "$scratch/rg.args" ]; then
        printf '%s\n' 'ok: grep asks rg when sh is Bash'
    else
        fail 'grep does not ask rg when sh is Bash'
    fi
fi

# The wrappers pass over themselves: another path to them, a copy, and another version.
for tool in grep find; do
    for other in "$shim_dir/$tool" copy version; do
        rm -rf "$scratch/other"
        mkdir "$scratch/other"
        case "$other" in
            copy) cp "$shim_dir/$tool" "$scratch/other/$tool" ;;
            version) { cat "$shim_dir/$tool"; printf '# another version\n'; } > "$scratch/other/$tool" ;;
            *) ln -s "$other" "$scratch/other/$tool" ;;
        esac
        chmod +x "$scratch/other/$tool" 2>/dev/null || :
        if [ "$tool" = grep ]; then set -- -f b.txt a.txt; else set -- a.txt; fi
        for path in "$shim_bin:$scratch/other" "$scratch/other:$shim_bin"; do
            src=0
            (
                # Two wrappers that run each other use processor time until this ends them.
                # shellcheck disable=SC3045 # dash, BusyBox ash, Bash and macOS's sh all have -t.
                ulimit -t 5
                PATH="$path:$tool_bin:/usr/bin:/bin"
                exec "${path%%:*}/$tool" "$@"
            ) > "$scratch/shim.out" 2>&1 || src=$?
            [ "$src" = 0 ] || fail "$tool with another $tool wrapper on PATH ($other): exit $src"
        done
    done
    printf 'ok: %s passes over other wrappers\n' "$tool"
done

# Generated calls. The sequence is fixed, so a failure repeats.
seed=20261226
pick() {
    seed=$(((seed * 1103515245 + 12345) % 2147483648))
    shift $((seed / 65536 % $#))
    picked=$1
}
nonascii=$(printf '\303\251')
kelvin=$(printf '\342\204\252')
dotless=$(printf '\304\261')
byte=$(printf '\377')
mkdir -p gen/d/e gen/.hid 'gen/-dir'
for name in gen/one gen/-n 'gen/sp ace' "gen/q'u" gen/.dot gen/d/two "gen/d/$nonascii" gen/d/e/three gen/.hid/four gen/-dir/five "gen/d/$byte"; do
    text=
    count=0
    while [ "$count" -lt 40 ]; do
        pick a b i I k s foo bar Foo ab '.' '*' '^' '$' '+' '|' '(' '{' '[' ']' "\\" ' ' _ '
' '
' "$nonascii" "$kelvin" "$dotless" "$byte"
        text=$text$picked
        count=$((count + 1))
    done
    # Some file systems refuse a name that is not UTF-8.
    { printf '%s\n' "$text" > "$name"; } 2>/dev/null || :
done
printf 'foo\0bar\nab\n' > gen/d/zero
printf 'gen\none\n' > .ignore

generated=0
listed=0
while [ "$generated" -lt 700 ]; do
    pattern=
    pick 1 1 2 3 4
    length=$picked
    while [ "$length" -gt 0 ]; do
        # shellcheck disable=SC1003 # a pattern that ends in a backslash
        pick foo bar ab Foo a b i k _ . '*' '^' '$' '+' '?' '|' '(' ')' '{' '[' ']' ' ' "$nonascii" '.*' '\.' '\*' '\$' '\[' '\\' \
            '\b' '\<' '\w' '\|' '[ab]' '[^a]' '[[:alpha:]]' '[a-c_]' '[]a]' 'a*' 'foo*' '\(ab\)' '(a|b)' 'a\{1\}' '&&' foo bar ab
        pattern=$pattern$picked
        length=$((length - 1))
    done
    set --
    pick '' '' -E -E -F -G
    [ -z "$picked" ] || set -- "$@" "$picked"
    for option in -i -n -w -x -l -o -q -h -H -a -s -c -v; do
        pick "$option" '' '' '' '' '' ''
        [ -z "$picked" ] || set -- "$@" "$picked"
    done
    pick '' '' '' -A1 -B1 -C1 -m1
    [ -z "$picked" ] || set -- "$@" "$picked"
    pick -r -r -r -r --recursive ''
    [ -z "$picked" ] || set -- "$@" "$picked"
    set -- "$@" -e "$pattern"
    pick '' '' '' foo 'ab\|k'
    [ -z "$picked" ] || set -- "$@" -e "$picked"
    pick gen gen gen/ gen/d gen/one ./gen
    set -- "$@" "$picked"
    pick C C.UTF-8 en_US.UTF-8
    locale=$picked
    rrc=0
    LC_ALL=$locale PATH="$fake_path" "$real_grep" "$@" > "$scratch/real.out" 2> "$scratch/real.err" < /dev/null || rrc=$?
    : > "$scratch/rg.args"
    src=0
    LC_ALL=$locale PATH="$fake_path" "$shim_bin/grep" "$@" > "$scratch/shim.out" 2> "$scratch/shim.err" < /dev/null || src=$?
    [ ! -s "$scratch/rg.args" ] || listed=$((listed + 1))
    # Files come in another order, which moves the separators between groups of lines.
    for side in real shim; do
        LC_ALL=C sed '/^--$/d' "$scratch/$side.out" | LC_ALL=C sort > "$scratch/$side.sorted"
        LC_ALL=C sort "$scratch/$side.err" >> "$scratch/$side.sorted"
    done
    if [ "$rrc" != "$src" ] || ! cmp -s "$scratch/real.sorted" "$scratch/shim.sorted"; then
        fail "generated grep in $locale (real rc=$rrc shim rc=$src): $*"
        show_difference
    fi
    generated=$((generated + 1))
done
printf '%s generated grep calls compared, %s of them through rg\n' "$generated" "$listed"
[ "$listed" -ge 50 ] || fail "only $listed generated calls reached rg"

if [ "$nfailed" -ne 0 ]; then
    printf '%s grep/find shim check(s) failed\n' "$nfailed" >&2
    exit 1
fi
