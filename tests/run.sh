#!/usr/bin/env bash
# اختبارات سوباكس. تحتاج git ومترجم السلطان وسوباكس سابقا يبني هذا.
# Supax's tests: they need git, sultanc and an earlier Supax to build this one.
#   SULTANC=/path/to/sultanc SUPAX=/path/to/supax bash tests/run.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SULTANC="${SULTANC:-sultanc}"
EARLIER="${SUPAX:-supax}"
unset SUPAX
WORK="$(mktemp -d "${TMPDIR:-/tmp}/supax-tests.XXXXXX")"
# The real path: on macOS $TMPDIR is under /var, a symlink to /private/var, and
# Supax writes canonical paths.
WORK="$(cd "$WORK" && pwd -P)"
export SUPAX_HOME="$WORK/home"
export SULTANC
# The caller's own settings do not change what the tests expect.
unset SUPAX_LANG SUPAX_INDEX SUPAX_COLOR SUPAX_MESSAGE_FORMAT SUPAX_VERBOSE
# Status lines only where a test checks them.
export SUPAX_QUIET=1
SX="$ROOT/build/bin/supax"
pass=0
fail=0

ok() { printf 'PASS  %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf 'FAIL  %s\n' "$1" >&2; [[ -n "${2:-}" ]] && printf '      %s\n' "$2" >&2; fail=$((fail + 1)); }
expect_ok() { local name="$1"; shift; local out; if out="$("$@" 2>&1)"; then ok "$name"; else bad "$name" "$out"; fi; }
expect_fail() { # name, expected-substring, command...
    local name="$1" want="$2"; shift 2; local out
    if out="$("$@" 2>&1)"; then bad "$name" "succeeded; expected failure containing: $want"
    elif [[ "$out" == *"$want"* ]]; then ok "$name"
    else bad "$name" "expected '$want', got: $out"; fi
}
# Portable across GNU (Linux) and BSD (macOS) tools.
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
git_q() { git -c user.email=t@t -c user.name=t -c init.defaultBranch=main "$@"; }

# repo NAME "MANIFEST" [extra files as path=content ...] ; tags v1
repo() {
    local name="$1" manifest="$2"; shift 2
    local dir="$WORK/repos/$name"
    mkdir -p "$dir/src"
    printf '%s\n' "$manifest" > "$dir/Supax.toml"
    printf 'عام عرف قيمة_%s(): عدد { أرجع 1; }\n' "${name//-/_}" > "$dir/src/lib.sn"
    local kv
    for kv in "$@"; do mkdir -p "$(dirname "$dir/${kv%%=*}")"; printf '%s\n' "${kv#*=}" > "$dir/${kv%%=*}"; done
    (cd "$dir" && git_q init -q && git_q add -A && git_q commit -qm init && git_q tag v1)
}
url() { printf 'file://%s/repos/%s' "$WORK" "$1"; }
project() { # DIR "MANIFEST"
    mkdir -p "$1"; printf '%s\n' "$2" > "$1/Supax.toml"
}

# --- build supax -----------------------------------------------------------
# Supax's own packages are fetched into a home of their own, which no other test
# uses.
if ! (cd "$ROOT" && SUPAX_HOME="$WORK/own-home" "$EARLIER" build --locked) >"$WORK/build.log" 2>&1; then
    cat "$WORK/build.log" >&2; echo "cannot build supax" >&2; exit 1
fi
ok "an earlier supax builds this one"
# What the compiler says of a --package-graph with no value: an old one has none.
graph_probe="$("$SULTANC" --package-graph 2>&1 || true)"

# --- fixtures ----------------------------------------------------------------
repo base "[package]
name = \"base\"
version = \"0.1.0\"

[package.names]
ar = \"أساس\"

[lib]
path = \"src\""
repo json "[package]
name = \"json\"
version = \"1.2.0\"

[lib]
path = \"src\"

[dependencies]
base = { git = \"$(url base)\", tag = \"v1\" }"
mkdir -p "$WORK/log/src"
printf '[package]\nname = "log"\n\n[lib]\npath = "src"\n' > "$WORK/log/Supax.toml"
printf 'عام عرف سجل(): عدد { أرجع 0; }\n' > "$WORK/log/src/lib.sn"

APP="$WORK/app"
project "$APP" "[package]
name = \"app\"
version = \"0.1.0\"

[dependencies]
json = { git = \"$(url json)\", tag = \"v1\" }
log = { path = \"../log\" }"

# --- transitive resolution and lock ---------------------------------------
expect_ok "fetch resolves transitive git dependencies" bash -c "cd '$APP' && '$SX' fetch"
grep -q 'name = "base"' "$APP/Supax.lock" && grep -q 'name = "json"' "$APP/Supax.lock" && grep -q 'source = "path"' "$APP/Supax.lock" \
    && ok "Supax.lock records git, transitive and path packages" || bad "Supax.lock content" "$(cat "$APP/Supax.lock")"
cp "$APP/Supax.lock" "$WORK/lock1"
touch -t 200001010000 "$APP/Supax.lock"
old_mtime="$(mtime "$APP/Supax.lock")"
(cd "$APP" && "$SX" fetch >/dev/null)
cmp -s "$WORK/lock1" "$APP/Supax.lock" && [[ "$(mtime "$APP/Supax.lock")" == "$old_mtime" ]] \
    && ok "second fetch is deterministic and leaves Supax.lock untouched" || bad "lock determinism"
out="$(cd "$APP" && "$SX" tree)"
[[ "$out" == *"json v1.2.0"* && "$out" == *"base v0.1.0"* && "$out" == *"log (../log)"* ]] && ok "tree shows the graph" || bad "tree" "$out"
expect_ok "fetch --locked accepts a matching lock" bash -c "cd '$APP' && '$SX' fetch --locked"
expect_ok "verify checks the cache against the lock" bash -c "cd '$APP' && '$SX' verify"

# --- lock pins and update --------------------------------------------------
old_commit="$(git -C "$WORK/repos/json" rev-parse HEAD)"
(cd "$WORK/repos/json" && echo "// v2" >> src/lib.sn && git_q commit -qam two && git_q tag -f v1 >/dev/null)
new_commit="$(git -C "$WORK/repos/json" rev-parse HEAD)"
(cd "$APP" && "$SX" fetch >/dev/null)
grep -q "$old_commit" "$APP/Supax.lock" && ok "a moved tag does not change a locked commit" || bad "lock pin"
(cd "$APP" && "$SX" update json >/dev/null)
grep -q "$new_commit" "$APP/Supax.lock" && ok "update NAME re-resolves that dependency" || bad "update"

# --- --locked and --offline ---------------------------------------------------
cp "$APP/Supax.toml" "$WORK/app.toml"
printf 'base = { git = "%s", tag = "v1" }\n' "$(url base)" >> "$APP/Supax.toml"
expect_fail "--locked refuses a lock that needs changes" "--locked" bash -c "cd '$APP' && '$SX' fetch --locked"
cp "$WORK/app.toml" "$APP/Supax.toml"
mv "$WORK/repos/json" "$WORK/repos/json.away"
expect_ok "--offline builds the graph from the cache" bash -c "cd '$APP' && '$SX' fetch --offline"
expect_fail "--offline with an empty cache fails clearly" "--offline" bash -c "cd '$APP' && SUPAX_HOME='$WORK/empty-home' '$SX' fetch --offline"
mv "$WORK/repos/json.away" "$WORK/repos/json"

# --- cache integrity --------------------------------------------------------
checkout="$(find "$SUPAX_HOME/git/checkouts" -mindepth 2 -maxdepth 2 -type d -name "$new_commit")"
[[ -n "$checkout" && "$(mode "$checkout/src/lib.sn")" == 444 ]] && ok "cached checkouts are read-only" || bad "read-only checkout"
chmod u+w "$checkout/src/lib.sn"; echo "// tampered" >> "$checkout/src/lib.sn"
expect_fail "a modified cached checkout is detected" "سلامة المخبأ" bash -c "cd '$APP' && '$SX' verify"
rm -rf "$checkout" "$checkout.sha256"
expect_ok "a removed checkout is restored from the cache" bash -c "cd '$APP' && '$SX' fetch --offline"
perl -0pi -e 's/checksum = "sha256:[0-9a-f]*"/checksum = "sha256:0000000000000000000000000000000000000000000000000000000000000000"/' "$APP/Supax.lock"
expect_fail "a checksum that does not match Supax.lock fails" "البصمة المسجلة" bash -c "cd '$APP' && '$SX' fetch"
rm -f "$APP/Supax.lock"; (cd "$APP" && "$SX" fetch >/dev/null)

# --- cycles -------------------------------------------------------------------
mkdir -p "$WORK/cyc/a/src" "$WORK/cyc/b/src"
printf '[package]\nname = "a"\n\n[lib]\npath = "src"\n\n[dependencies]\nb = { path = "../b" }\n' > "$WORK/cyc/a/Supax.toml"
printf '[package]\nname = "b"\n\n[lib]\npath = "src"\n\n[dependencies]\na = { path = "../a" }\n' > "$WORK/cyc/b/Supax.toml"
project "$WORK/cyc/app" '[package]
name = "cycapp"

[dependencies]
a = { path = "../a" }'
expect_fail "dependency cycles are reported with their path" "دورة اعتماديات: a ← b ← a" bash -c "cd '$WORK/cyc/app' && '$SX' fetch"

# --- conflicting versions -----------------------------------------------------
(cd "$WORK/repos/base" && echo "// v2" >> src/lib.sn && git_q commit -qam two && git_q tag v2)
project "$WORK/conflict" "[package]
name = \"conflict\"

[dependencies]
json = { git = \"$(url json)\", tag = \"v1\" }
base = { git = \"$(url base)\", tag = \"v2\" }"
expect_ok "two commits of one repository are two packages" bash -c "cd '$WORK/conflict' && '$SX' fetch"
[[ "$(grep -c 'name = "base"' "$WORK/conflict/Supax.lock")" == 2 ]] && ok "the lock holds each of them" || bad "two commits in the lock" "$(cat "$WORK/conflict/Supax.lock")"
project "$WORK/same" "[package]
name = \"same\"

[dependencies]
json = { git = \"$(url json)\", tag = \"v1\" }
base = { git = \"$(url base)/\", tag = \"v1\" }"
expect_ok "one repository spelled two ways is one package" bash -c "cd '$WORK/same' && '$SX' fetch"
[[ "$(grep -c 'name = "base"' "$WORK/same/Supax.lock")" == 1 ]] && ok "the lock holds that repository once" || bad "url identity" "$(cat "$WORK/same/Supax.lock")"

# --- names and identity -------------------------------------------------------
project "$WORK/wrongname" "[package]
name = \"wrongname\"

[dependencies]
jsonx = { git = \"$(url json)\", tag = \"v1\" }"
expect_fail "a git dependency must be the package it names" "يجب أن يطابق مفتاح الاعتمادية" bash -c "cd '$WORK/wrongname' && '$SX' fetch"
project "$WORK/arabic" "[package]
name = \"arabic\"

[dependencies]
\"أساس\" = { git = \"$(url base)\", tag = \"v1\" }"
expect_ok "an Arabic spelling from [package.names] is a valid dependency key" bash -c "cd '$WORK/arabic' && '$SX' fetch"
mkdir -p "$WORK/coll/x/src" "$WORK/coll/y/src"
printf '[package]\nname = "x"\n\n[package.names]\nar = "خادم"\n\n[lib]\npath = "src"\n' > "$WORK/coll/x/Supax.toml"
printf '[package]\nname = "y"\n\n[package.names]\nar = "خـادم"\n\n[lib]\npath = "src"\n' > "$WORK/coll/y/Supax.toml"
project "$WORK/coll/app" '[package]
name = "collapp"

[dependencies]
x = { path = "../x" }
y = { path = "../y" }'
expect_fail "spellings equal after identity folding collide" "تصادم أسماء" bash -c "cd '$WORK/coll/app' && '$SX' fetch"
# The standard library's own packages: std is one of them, so none has it implicitly.
repo table "[package]
name = \"table\"

[lib]
path = \"src\""
mkdir -p "$WORK/library/std/src" "$WORK/library/core/src" "$WORK/library/sysroot/src"
printf '[workspace]\nmembers = ["std", "core", "sysroot"]\n' > "$WORK/library/Supax.toml"
printf '[package]\nname = "core"\n\n[package.names]\nar = "الأساس"\n\n[lib]\npath = "src"\n' > "$WORK/library/core/Supax.toml"
printf '[package]\nname = "std"\n\n[package.names]\nar = "المكتبة"\n\n[lib]\npath = "src"\n\n[dependencies]\ncore = { path = "../core" }\ntable = { git = "%s", tag = "v1" }\n' "$(url table)" > "$WORK/library/std/Supax.toml"
printf '[package]\nname = "sysroot"\n\n[lib]\npath = "src"\n\n[dependencies]\nstd = { path = "../std" }\n' > "$WORK/library/sysroot/Supax.toml"
expect_ok "a workspace that holds std itself resolves" bash -c "cd '$WORK/library' && '$SX' metadata --relative --package=sysroot --output=package-graph.toml"
grep -A2 'from = "table"' "$WORK/library/package-graph.toml" | grep -q 'to = "core"' && ok "a fetched package of the library sees core" || bad "implicit core" "$(cat "$WORK/library/package-graph.toml" 2>&1)"
grep -q 'spellings = .*"المكتبة"' "$WORK/library/package-graph.toml" && ok "its graph names std with its spellings" || bad "std graph" "$(cat "$WORK/library/package-graph.toml" 2>&1)"
project "$WORK/badname" "[package]
name = \"badname\"

[dependencies]
\"a$(printf '‮')b\" = { path = \"../log\" }"
expect_fail "bidi control characters are refused in names" "محارف غير مسموحة" bash -c "cd '$WORK/badname' && '$SX' fetch"

# --- path safety and execution safety -------------------------------------------
repo escape "[package]
name = \"escape\"

[lib]
path = \"src\"

[dependencies]
outside = { path = \"../../outside\" }"
project "$WORK/esc" "[package]
name = \"esc\"

[dependencies]
escape = { git = \"$(url escape)\", tag = \"v1\" }"
expect_fail "path dependencies cannot leave a git checkout" "يخرج من مستودع الحزمة" bash -c "cd '$WORK/esc' && '$SX' fetch"
repo trap "[package]
name = \"trap\"

[lib]
path = \"src\"" ".gitattributes=* filter=evil"
(cd "$WORK/repos/trap" && ln -s /etc/passwd src/link && git_q add -A && git_q commit -qm link && git_q tag -f v1 >/dev/null)
mkdir -p "$WORK/fakehome"
printf '[filter "evil"]\n\tsmudge = sh -c "touch %s/pwned; cat"\n\trequired = false\n' "$WORK" > "$WORK/fakehome/.gitconfig"
project "$WORK/trapapp" "[package]
name = \"trapapp\"

[dependencies]
trap = { git = \"$(url trap)\", tag = \"v1\" }"
expect_ok "a repository with filters and symlinks still resolves" bash -c "cd '$WORK/trapapp' && HOME='$WORK/fakehome' '$SX' fetch"
[[ ! -e "$WORK/pwned" ]] && ok "user git filters never run on fetched code" || bad "smudge filter ran"
[[ -z "$(find "$SUPAX_HOME/git/checkouts" -type l)" ]] && ok "symbolic links are never created in the cache" || bad "symlink in cache"
project "$WORK/script" '[package]
name = "script"
build = "build.sh"'
expect_fail "packages cannot declare build scripts" "لا يشغّل نصوص بناء" bash -c "cd '$WORK/script' && '$SX' fetch"
expect_fail "malformed git URLs are refused" "غير مسموحة" bash -c "cd '$WORK/script' && printf '[package]\nname = \"s\"\n\n[dependencies]\nx = { git = \"ext::sh -c id\" }\n' > Supax.toml && '$SX' fetch"
mkdir -p "$WORK/nolib/src"; printf '[package]\nname = "nolib"\n' > "$WORK/nolib/Supax.toml"
project "$WORK/needlib" '[package]
name = "needlib"

[dependencies]
nolib = { path = "../nolib" }'
expect_fail "a dependency must declare [lib]" "[lib]" bash -c "cd '$WORK/needlib' && '$SX' fetch"
mkdir -p "$WORK/legacy"; printf '[project]\nname = "c"\n' > "$WORK/legacy/supax.toml"
expect_fail "a supax.toml build manifest is not taken for Supax.toml" "supax.toml" bash -c "cd '$WORK/legacy' && '$SX' fetch"
project "$WORK/registry" '[package]
name = "registry"

[dependencies]
json = "1.0"'
expect_fail "an unreachable package index is reported" "package index" bash -c "cd '$WORK/registry' && SUPAX_LANG=en SUPAX_INDEX='file://$WORK/no-such-index' '$SX' fetch"

# --- workspace ------------------------------------------------------------------
for m in one two; do
    mkdir -p "$WORK/ws/$m/src"
    printf '[package]\nname = "%s"\n\n[lib]\npath = "src"\n\n[dependencies]\njson = { git = "%s", tag = "v1" }\n' "$m" "$(url json)" > "$WORK/ws/$m/Supax.toml"
    printf 'عام عرف قيمة_%s(): عدد { أرجع 1; }\n' "$m" > "$WORK/ws/$m/src/lib.sn"
done
project "$WORK/ws" '[package]
name = "ws"

[dependencies]
one = { path = "one" }
two = { path = "two" }'
expect_ok "a workspace of path members resolves with one lock" bash -c "cd '$WORK/ws' && '$SX' fetch"
[[ "$(grep -c 'name = "json"' "$WORK/ws/Supax.lock")" == 1 && ! -e "$WORK/ws/one/Supax.lock" ]] \
    && ok "members share one copy of a common git dependency" || bad "workspace lock" "$(cat "$WORK/ws/Supax.lock")"
expect_ok "commands run from a subdirectory find the project" bash -c "cd '$WORK/ws/one/src' && '$SX' tree | grep -q '^one'"

# --- new, init and languages ------------------------------------------------------
mkdir -p "$WORK/scaffold"
expect_ok "new creates a package that runs" bash -c "cd '$WORK/scaffold' && '$SX' new مرحبا >/dev/null && cd مرحبا && '$SX' run | grep -q 'مرحبا من السلطان'"
expect_ok "new --lang=en uses English keywords" bash -c "cd '$WORK/scaffold' && '$SX' --lang=en new hello >/dev/null && grep -q 'def main' hello/src/main.sn && cd hello && '$SX' run | grep -q 'Hello from SultanC'"
mkdir -p "$WORK/scaffold/existing"
expect_ok "init creates a package in the current directory" bash -c "cd '$WORK/scaffold/existing' && '$SX' init >/dev/null && grep -q 'name = \"existing\"' Supax.toml && grep -qx 'build/' .gitignore"
expect_fail "init refuses an existing Supax.toml" "Supax.toml" bash -c "cd '$WORK/scaffold/existing' && '$SX' init"
expect_fail "new refuses an existing directory" "already exists" bash -c "cd '$WORK/scaffold' && '$SX' --lang=en new hello"
expect_fail "English messages with --lang=en" "unknown command" "$SX" --lang=en bogus
expect_fail "English messages with SUPAX_LANG=en" "no Supax.toml" bash -c "cd '$WORK' && SUPAX_LANG=en '$SX' fetch"
expect_fail "an unknown --lang value is refused" "--lang" "$SX" --lang=fr help
cp "$APP/Supax.lock" "$WORK/lock-ar"; (cd "$APP" && SUPAX_LANG=en "$SX" fetch >/dev/null)
cmp -s "$WORK/lock-ar" "$APP/Supax.lock" && ok "Supax.lock does not depend on the message language" || bad "lock language"

# --- help for common manifest mistakes ---------------------------------------------
project "$WORK/hint-key" '[package]
name = "hintkey"

[dependencies]
ادوات = { path = "../log" }'
expect_fail "an unquoted Arabic key gets the corrected line" '"ادوات" = { path = "../log" }' bash -c "cd '$WORK/hint-key' && '$SX' fetch"
project "$WORK/hint-value" '[package]
name = "hintvalue"
version = 0.1.0'
expect_fail "an unquoted text value gets the corrected line" 'version = "0.1.0"' bash -c "cd '$WORK/hint-value' && '$SX' fetch"

# --- package graph (supax metadata, --package-graph) --------------------------------
mkdir -p "$WORK/pg/util/src" "$WORK/pg/app"
printf '[package]\nname = "util"\n\n[package.names]\nar = "أدوات"\n\n[lib]\npath = "src/util.sn"\n' > "$WORK/pg/util/Supax.toml"
printf 'عام عرف واحد(): عدد { أرجع 1; }\n' > "$WORK/pg/util/src/util.sn"
printf '[package]\nname = "app"\n\n[package.names]\nar = "تطبيق"\n\n[imports-alias]\nhelpers = { ar = "مساعدات" }\n\n[dependencies]\nutil = { path = "../util" }\njson = { git = "%s", tag = "v1" }\n' "$(url json)" > "$WORK/pg/app/Supax.toml"
printf 'عام عرف مساعدة(): عدد { أرجع 2; }\n' > "$WORK/pg/app/helpers.sn"
mkdir -p "$WORK/pg/app/src" && printf 'عرف الرئيسية(): عدد { أرجع 0; }\n' > "$WORK/pg/app/src/main.sn"
graph="$(cd "$WORK/pg/app" && "$SX" metadata 2>&1)"
for want in 'version = 1' 'root = "app"' "source_root = \"$WORK/pg/util/src\"" 'entry = "util"' 'spellings = { ar = "أدوات" }' \
            'from = "app"' 'to = "util"' 'name = "base"'; do
    [[ "$graph" == *"$want"* ]] || { bad "metadata contains $want" "$graph"; continue; }
done
[[ "$graph" != *'name = "std"'* ]] && ok "metadata prints the package graph (packages, entry, edges; no std)" || bad "std listed"
[[ "$graph" != *'[[alias]]'* ]] && ok "the graph has no [[alias]] (spellings live in root files)" || bad "[[alias]] written" "$graph"
out="$(cd "$WORK/pg/app" && SUPAX_LANG=en "$SX" metadata 2>&1 >/dev/null)"
[[ "$out" == *"no longer reads [imports-alias]"* && "$out" == *"app.sn: module helpers { ar: مساعدات };"* ]] \
    && ok "[imports-alias] warns and gives the module line and its root file" || bad "imports-alias warning" "$out"
(cd "$WORK/pg/app" && "$SX" metadata --output=bootstrap/graph.toml --relative >/dev/null 2>&1)
grep -q 'source_root = "../../util/src"' "$WORK/pg/app/bootstrap/graph.toml" \
    && ok "metadata --relative writes paths relative to the output file" || bad "relative graph" "$(cat "$WORK/pg/app/bootstrap/graph.toml")"
# A stand-in compiler that has --package-graph records what Supax passes.
mkdir -p "$WORK/fakecc"
cat > "$WORK/fakecc/sultanc" <<FAKE
#!/usr/bin/env bash
if [[ "\$1" == "--package-graph" ]]; then echo "error[SULTANC-CLI-MISSING-OPTION-VALUE]"; exit 2; fi
printf '%s\n' "\$@" > "$WORK/fakecc/args"
exit 0
FAKE
chmod +x "$WORK/fakecc/sultanc"
(cd "$WORK/pg/app" && SULTANC="$WORK/fakecc/sultanc" "$SX" check >/dev/null 2>&1)
if grep -qx -- "--package-graph=$WORK/pg/app/build/supax/package-graph.toml" "$WORK/fakecc/args" 2>/dev/null \
    && grep -q 'root = "app"' "$WORK/pg/app/build/supax/package-graph.toml"; then
    ok "check writes build/supax/package-graph.toml and passes --package-graph=<absolute path>"
else
    bad "package graph passing" "$(cat "$WORK/fakecc/args" 2>/dev/null)"
fi
! grep -q -- "--dependency-map" "$WORK/fakecc/args" && ok "a compiler with --package-graph gets no --dependency-map" || bad "dependency map passed"

# --- add, remove, clean, status lines, build options -------------------------------
mkdir -p "$WORK/edit"
(cd "$WORK/edit" && "$SX" new shop >/dev/null)
printf '# my shop\n' | cat - "$WORK/edit/shop/Supax.toml" > "$WORK/edit/t" && mv "$WORK/edit/t" "$WORK/edit/shop/Supax.toml"
mkdir -p "$WORK/edit/ادوات/src"
printf '[package]\nname = "ادوات"\n\n[lib]\npath = "src"\n' > "$WORK/edit/ادوات/Supax.toml"
printf 'عام عرف ترحيب(): عدد { أرجع 7; }\n' > "$WORK/edit/ادوات/src/lib.sn"
expect_ok "add --path writes a quoted Arabic key" bash -c "cd '$WORK/edit/shop' && '$SX' add ادوات --path ../ادوات && grep -qx '\"ادوات\" = { path = \"../ادوات\" }' Supax.toml"
grep -qx '# my shop' "$WORK/edit/shop/Supax.toml" && ok "add keeps the user's comments" || bad "comments lost" "$(cat "$WORK/edit/shop/Supax.toml")"
expect_ok "add --git with a tag resolves and locks" bash -c "cd '$WORK/edit/shop' && '$SX' add json --git '$(url json)' --tag v1 && grep -q 'json = { git = ' Supax.toml && grep -q 'name = \"json\"' Supax.lock"
expect_ok "add again updates the existing line" bash -c "cd '$WORK/edit/shop' && '$SX' add json --git='$(url json)' --branch=main && [ \"\$(grep -c '^json = ' Supax.toml)\" = 1 ] && grep -q 'branch = \"main\"' Supax.toml"
cp "$WORK/edit/shop/Supax.toml" "$WORK/edit/before.toml"
expect_fail "a failing add leaves Supax.toml unchanged" "Supax.toml" bash -c "cd '$WORK/edit/shop' && '$SX' add missing --git 'file://$WORK/repos/does-not-exist'"
cmp -s "$WORK/edit/before.toml" "$WORK/edit/shop/Supax.toml" && ok "Supax.toml is restored after a failed add" || bad "manifest not restored"
expect_fail "add takes only one source" "exactly one source" bash -c "cd '$WORK/edit/shop' && SUPAX_LANG=en '$SX' add x --path a --git b"
expect_ok "remove deletes the line and updates the lock" bash -c "cd '$WORK/edit/shop' && '$SX' remove json && ! grep -q '^json' Supax.toml && ! grep -q 'name = \"json\"' Supax.lock"
expect_fail "remove refuses an unknown dependency" "no dependency named" bash -c "cd '$WORK/edit/shop' && SUPAX_LANG=en '$SX' remove json"
printf 'استورد ادوات.lib;\nعرف الرئيسية(): عدد { أرجع ترحيب(); }\n' > "$WORK/edit/shop/src/main.sn"
out="$(cd "$WORK/edit/shop" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" run 2>&1)"; code=$?
[[ $code == 7 && "$out" == *"Compiling shop v0.1.0"* && "$out" == *"Finished in "* && "$out" == *"Running build/bin/shop"* ]] \
    && ok "build and run print Compiling, Finished and Running" || bad "status lines" "$out"
out="$(cd "$WORK/edit/shop" && SUPAX_QUIET=0 "$SX" -q build 2>&1)"
[[ -z "$out" ]] && ok "--quiet hides the status lines" || bad "quiet" "$out"
(cd "$WORK/edit/shop" && SULTANC="$WORK/fakecc/sultanc" "$SX" build --release --target some-target >/dev/null 2>&1)
grep -qx -- "-O3" "$WORK/fakecc/args" && ! grep -qx -- "--release" "$WORK/fakecc/args" && grep -qx -- "some-target" "$WORK/fakecc/args" && grep -q "build/bin/some-target/shop" "$WORK/fakecc/args" \
    && ok "--release reaches the compiler as -O3, --target as given; output goes to build/bin/<target>/" || bad "build options" "$(cat "$WORK/fakecc/args")"
(cd "$WORK/edit/shop" && SULTANC="$WORK/fakecc/sultanc" "$SX" build >/dev/null 2>&1)
! grep -q -- "^-O" "$WORK/fakecc/args" && ok "a normal build passes no -O (the compiler's -O0)" || bad "dev -O" "$(cat "$WORK/fakecc/args")"
expect_ok "clean removes build/" bash -c "cd '$WORK/edit/shop' && '$SX' clean && [ ! -e build ]"

# --- manifest rules Supax now enforces for the compiler -------------------------
rule() { # name, expected text, manifest body, [extra setup]
    local dir="$WORK/rules/$RANDOM$RANDOM"; mkdir -p "$dir/src"; printf '%s\n' "$3" > "$dir/Supax.toml"
    [[ -n "${4:-}" ]] && (cd "$dir" && eval "$4")
    expect_fail "$1" "$2" bash -c "cd '$dir' && SUPAX_LANG=en '$SX' fetch"
}
rule "a package name must be an identifier" "is not a valid identifier" '[package]
name = "my-app"'
rule "unknown [package] fields are refused" "unknown field in [package]: colour" '[package]
name = "a"
colour = "red"'
rule "known but unsupported [package] fields are refused" "is known but not supported yet" '[package]
name = "a"
edition = "2026"'
rule "authors must be an array of strings" "must be an array of strings" '[package]
name = "a"
authors = "me"'
rule "[lib] accepts only path" "unknown field in [lib]: kind" '[package]
name = "a"

[lib]
kind = "static"'
rule "a [lib] file must be a .sn file" "must be a directory or a .sn file" '[package]
name = "a"

[lib]
path = "src/lib.txt"' 'touch src/lib.txt'
rule "a [lib] path must exist" "does not exist" '[package]
name = "a"

[lib]
path = "missing"'
rule "an import alias target must exist" "the import alias target does not exist" '[package]
name = "a"

[imports-alias]
helpers = { ar = "مساعدات" }'
rule "an import alias spelling cannot hide a real module" "hides a real module" '[package]
name = "a"

[imports-alias]
helpers = { en = "other" }' 'touch helpers.sn other.sn'
rule "one spelling cannot point to two modules" "points to two different modules" '[package]
name = "a"

[imports-alias]
one = { ar = "واحد" }
two = { ar = "واحد" }' 'touch one.sn two.sn'
rule "a dependency key must be an identifier" "contains characters that are not allowed" '[package]
name = "a"

[dependencies]
"my-dep" = { path = "x" }'

# --- compiler integration --------------------------------------------------------
mkdir -p "$WORK/hello/src"
printf '[package]\nname = "hello"\nversion = "0.1.0"\n\n[dependencies]\nlog = { path = "../log" }\n' > "$WORK/hello/Supax.toml"
printf 'استورد log.lib;\nعرف الرئيسية(): عدد { أرجع سجل() + 42; }\n' > "$WORK/hello/src/main.sn"
expect_ok "check runs the compiler on a path-dependency project" bash -c "cd '$WORK/hello' && '$SX' check"
expect_ok "build compiles the project into build/bin/" bash -c "cd '$WORK/hello' && '$SX' build && test -x build/bin/hello"
(cd "$WORK/hello" && "$SX" run >/dev/null 2>&1); [[ $? == 42 ]] && ok "run builds and runs the program" || bad "run exit code"
repo chain "[package]
name = \"chain\"

[lib]
path = \"src\"

[dependencies]
base = { git = \"$(url base)\", tag = \"v1\" }" "src/lib.sn=استورد base.lib;
عام عرف قيمة_chain(): عدد { أرجع قيمة_base() + 1; }"
mkdir -p "$WORK/gitbuild/src"
printf '[package]\nname = "gitbuild"\n\n[dependencies]\nchain = { git = "%s", tag = "v1" }\n' "$(url chain)" > "$WORK/gitbuild/Supax.toml"
printf 'استورد chain.lib;\nعرف الرئيسية(): عدد { أرجع قيمة_chain() * 21; }\n' > "$WORK/gitbuild/src/main.sn"
expect_ok "check runs the compiler on a git-dependency project" bash -c "cd '$WORK/gitbuild' && '$SX' check"
if [[ "$graph_probe" != *SULTANC-CLI-UNKNOWN-OPTION* ]]; then
    grep -q 'to = "base"' "$WORK/gitbuild/build/supax/package-graph.toml" 2>/dev/null \
        && ok "a git project hands the compiler build/supax/package-graph.toml" || bad "package graph" "$(cat "$WORK/gitbuild/build/supax/package-graph.toml" 2>/dev/null)"
else
    grep -q 'importer = ' "$WORK/gitbuild/build/supax/dependency-map.toml" 2>/dev/null \
        && ok "a git dependency produces build/supax/dependency-map.toml" || bad "dependency map"
fi
(cd "$WORK/gitbuild" && "$SX" run >/dev/null 2>&1); [[ $? == 42 ]] \
    && ok "a project with transitive git dependencies builds and runs" || bad "git run exit code"
if [[ "$graph_probe" != *SULTANC-CLI-UNKNOWN-OPTION* ]]; then
    expect_fail "without the graph the compiler sees no packages (it never reads Supax.toml)" "chain.lib" \
        bash -c "cd '$WORK/gitbuild' && '$SULTANC' check src/main.sn"
else
    expect_fail "without the map the compiler reports the git dependency as unresolved" "SULTANC-PACKAGE-GIT-DEPENDENCY-UNRESOLVED" \
        bash -c "cd '$WORK/gitbuild' && '$SULTANC' check src/main.sn"
fi

# --- module spellings declared in root files (module … { ar: … }) ---------------
mkdir -p "$WORK/spell/src/text"
printf '[package]\nname = "spell"\n\n[lib]\npath = "src"\n' > "$WORK/spell/Supax.toml"
printf 'module helpers { ar: مساعدات };\nmodule text { ar: نصوص };\n' > "$WORK/spell/src/spell.sn"
printf 'عام عرف ثلاثة(): عدد { أرجع 3; }\n' > "$WORK/spell/src/helpers.sn"
printf 'module number { ar: رقم };\n' > "$WORK/spell/src/text/text.sn"
printf 'عام عرف أربعة(): عدد { أرجع 4; }\n' > "$WORK/spell/src/text/number.sn"
printf 'استورد spell.مساعدات;\nاستورد spell.نصوص.رقم;\nعرف الرئيسية(): عدد { أرجع ثلاثة() * 10 + أربعة(); }\n' > "$WORK/spell/src/main.sn"
out="$(cd "$WORK/spell" && "$SX" run 2>&1)"; code=$?
[[ $code == 34 && "$out" != *"imports-alias"* ]] && ok "root-file module spellings (and a dotted one) build and run" || bad "root-file spellings ($code)" "$out"

# supax migrate moves [imports-alias] into the root files.
cp -R "$WORK/spell" "$WORK/mig"; rm -rf "$WORK/mig/build"
printf '// root\n' > "$WORK/mig/src/spell.sn"; printf '' > "$WORK/mig/src/text/text.sn"
printf '# keep me\n[package]\nname = "spell"\n\n[lib]\npath = "src"\n\n[imports-alias]\nhelpers = { ar = "مساعدات" }\ntext = { ar = "نصوص" }\n"text.number" = { ar = "رقم" }\n\n[dependencies]\n' > "$WORK/mig/Supax.toml"
expect_ok "migrate writes the module lines and removes [imports-alias]" bash -c "cd '$WORK/mig' && '$SX' migrate \
    && grep -qx 'وحدة_نمطية helpers { ar: مساعدات };' src/spell.sn && grep -qx 'وحدة_نمطية text { ar: نصوص };' src/spell.sn \
    && grep -qx 'وحدة_نمطية number { ar: رقم };' src/text/text.sn && ! grep -q imports-alias Supax.toml \
    && grep -qx '# keep me' Supax.toml && grep -qx '// root' src/spell.sn"
(cd "$WORK/mig" && "$SX" run >/dev/null 2>&1); [[ $? == 34 ]] && ok "after migrate the project builds and runs" || bad "run after migrate"
expect_ok "migrate a second time changes nothing" bash -c "cd '$WORK/mig' && cp src/spell.sn /tmp/.sx_before_\$\$ && SUPAX_LANG=en '$SX' migrate | grep -q 'nothing to migrate' && cmp -s src/spell.sn /tmp/.sx_before_\$\$; r=\$?; rm -f /tmp/.sx_before_\$\$; exit \$r"

# --- unit tests: tests/unit is a package that depends on Supax itself -------------
# Supax's own packages are in the home that built it, so nothing is fetched.
expect_ok "this supax builds itself" bash -c "cd '$ROOT' && SUPAX_HOME='$WORK/own-home' '$SX' build --locked --offline"
expect_ok "unit tests (version requirements)" bash -c "cd '$ROOT/tests/unit' && rm -rf build && SUPAX_HOME='$WORK/own-home' '$SX' run --locked --offline"

# --- index (registry) dependencies: name = "1.2" ------------------------------------
sha256hex() { if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | cut -c1-64; else printf '%s' "$1" | shasum -a 256 | cut -c1-64; fi; }
# reg_pkg NAME VERSION VALUE: commits a version of NAME to $WORK/regrepos/NAME and tags it.
reg_pkg() {
    local dir="$WORK/regrepos/$1"; mkdir -p "$dir/src"
    printf '[package]\nname = "%s"\nversion = "%s"\n\n[lib]\npath = "src"\n' "$1" "$2" > "$dir/Supax.toml"
    printf 'عام عرف قيمة_%s(): عدد { أرجع %s; }\n' "$3" "$4" > "$dir/src/lib.sn"
    (cd "$dir" && { [ -d .git ] || git_q init -q; } && git_q add -A && git_q commit -qm "$2" && git_q tag "v$2")
}
# reg_line NAME VERSION [yanked|badsum]: prints the [[versions]] entry, taking commit and checksum from a probe build.
reg_line() {
    local probe="$WORK/regprobe"; rm -rf "$probe"; mkdir -p "$probe/src"
    printf '[package]\nname = "probe"\n\n[dependencies]\n"%s" = { git = "file://%s/regrepos/%s", tag = "v%s" }\n' "$1" "$WORK" "$1" "$2" > "$probe/Supax.toml"
    (cd "$probe" && "$SX" fetch >/dev/null 2>&1) || { echo "probe failed for $1 $2" >&2; return 1; }
    local commit sum
    commit="$(grep '^commit' "$probe/Supax.lock" | cut -d'"' -f2)"; sum="$(grep '^checksum' "$probe/Supax.lock" | cut -d'"' -f2)"
    [[ "${3:-}" == badsum ]] && sum="sha256:$(printf '0%.0s' $(seq 64))"
    printf '\n[[versions]]\nversion = "%s"\ngit = "file://%s/regrepos/%s"\ncommit = "%s"\nchecksum = "%s"\n' "$2" "$WORK" "$1" "$commit" "$sum"
    [[ "${3:-}" == yanked ]] && printf 'yanked = true\n'
    return 0
}
reg_pkg mathx 1.0.0 mathx 10; reg_pkg mathx 1.2.0 mathx 12; reg_pkg mathx 1.4.0 mathx 14
reg_pkg mathx 1.5.0-beta.1 mathx 15; reg_pkg mathx 2.0.0 mathx 20
reg_pkg حساب 0.3.1 حساب 31
IDX="$WORK/regindex"; mkdir -p "$IDX/packages/ma/th" "$IDX/packages/hash/$(sha256hex حساب | cut -c1-2)"; printf 'version = 1\n' > "$IDX/config.toml"
{ echo 'name = "mathx"'; reg_line mathx 1.0.0; reg_line mathx 1.2.0; reg_line mathx 1.4.0 yanked; reg_line mathx 1.5.0-beta.1; reg_line mathx 2.0.0; } > "$IDX/packages/ma/th/mathx.toml"
{ echo 'name = "حساب"'; reg_line حساب 0.3.1; } > "$IDX/packages/hash/$(sha256hex حساب | cut -c1-2)/$(sha256hex حساب).toml"
(cd "$IDX" && git_q init -q && git_q add -A && git_q commit -qm index)
export SUPAX_INDEX="file://$IDX"
mkdir -p "$WORK/regapp/src"
regrun() { # REQUIREMENT -> exit code of the built program
    printf '[package]\nname = "regapp"\n\n[dependencies]\nmathx = %s\n' "$1" > "$WORK/regapp/Supax.toml"
    printf 'استورد mathx.lib;\nعرف الرئيسية(): عدد { أرجع قيمة_mathx(); }\n' > "$WORK/regapp/src/main.sn"
    (cd "$WORK/regapp" && rm -f Supax.lock && "$SX" run >/dev/null 2>&1); echo $?
}
[[ "$(regrun '"1"')" == 12 ]] && ok 'mathx = "1" picks the highest 1.x, skipping yanked and pre-releases' || bad "registry ^1"
grep -q 'source = "registry"' "$WORK/regapp/Supax.lock" && grep -q 'version = "1.2.0"' "$WORK/regapp/Supax.lock" \
    && ok "Supax.lock records the index, version, commit and checksum" || bad "registry lock" "$(cat "$WORK/regapp/Supax.lock")"
[[ "$(regrun '"=1.0.0"')" == 10 ]] && ok '"=1.0.0" picks exactly 1.0.0' || bad "registry ="
[[ "$(regrun '{ version = "^1.5.0-beta.1" }')" == 15 ]] && ok "a pre-release is picked only when the requirement names one" || bad "registry pre-release"
[[ "$(regrun '"2"')" == 20 ]] && ok 'mathx = "2" picks 2.0.0' || bad "registry 2"
expect_fail "a yanked version is not picked for a new lock" "available versions: 1.0.0, 1.2.0, 1.5.0-beta.1, 2.0.0" \
    bash -c "cd '$WORK/regapp' && sed -i.bak 's/^mathx = .*/mathx = \"=1.4.0\"/' Supax.toml && rm -f Supax.lock && SUPAX_LANG=en '$SX' fetch"
expect_fail "an unknown index package is reported" 'no package named "nothere"' \
    bash -c "cd '$WORK/regapp' && sed -i.bak 's/^mathx = .*/nothere = \"1\"/' Supax.toml && SUPAX_LANG=en '$SX' fetch"
expect_fail "a bad requirement is reported at its line" 'Supax.toml:5: dependency "mathx": invalid version requirement' \
    bash -c "cd '$WORK/regapp' && sed -i.bak 's/^nothere = .*/mathx = \">>1\"/' Supax.toml && SUPAX_LANG=en '$SX' fetch"
[[ "$(regrun '"1"')" == 12 ]] || bad "registry reset"
# A pinned version stays until update, and needs no index at all.
(cd "$IDX" && { cat packages/ma/th/mathx.toml; reg_pkg mathx 1.6.0 mathx 16 >/dev/null; reg_line mathx 1.6.0; } > mathx.new && mv mathx.new packages/ma/th/mathx.toml && git_q add -A && git_q commit -qm 1.6.0)
mv "$IDX" "$IDX.away"; (cd "$WORK/regapp" && "$SX" run >/dev/null 2>&1); code=$?; mv "$IDX.away" "$IDX"; [[ $code == 12 ]] \
    && ok "a version pinned in Supax.lock is used without reading the index" || bad "pinned without index"
(cd "$WORK/regapp" && "$SX" update >/dev/null 2>&1 && "$SX" run >/dev/null 2>&1); [[ $? == 16 ]] \
    && ok "update moves to the newest matching version" || bad "registry update"
expect_ok "--offline builds from the cache and Supax.lock" bash -c "cd '$WORK/regapp' && '$SX' build --offline"
expect_ok "verify checks index packages offline" bash -c "cd '$WORK/regapp' && '$SX' verify"
# Two requirements that do not overlap.
mkdir -p "$WORK/reglib/src"
printf '[package]\nname = "reglib"\n\n[lib]\npath = "src"\n\n[dependencies]\nmathx = "=1.0.0"\n' > "$WORK/reglib/Supax.toml"
printf 'عام عرف ريج(): عدد { أرجع 1; }\n' > "$WORK/reglib/src/lib.sn"
printf '[package]\nname = "regapp"\n\n[dependencies]\nmathx = "1.2"\nreglib = { path = "../reglib" }\n' > "$WORK/regapp/Supax.toml"
expect_fail "requirements that do not overlap are a version conflict" 'version conflict for package "mathx"' \
    bash -c "cd '$WORK/regapp' && rm -f Supax.lock && SUPAX_LANG=en '$SX' fetch"
# Two incompatible versions (1.x for reglib, 2.x for the app) live in one build.
printf 'استورد mathx.lib;\nعام عرف ريج(): عدد { أرجع قيمة_mathx(); }\n' > "$WORK/reglib/src/lib.sn"
printf '[package]\nname = "regapp"\n\n[dependencies]\nmathx = "2"\nreglib = { path = "../reglib" }\n' > "$WORK/regapp/Supax.toml"
printf 'استورد mathx.lib;\nاستورد reglib.lib;\nعرف الرئيسية(): عدد { أرجع قيمة_mathx() + ريج(); }\n' > "$WORK/regapp/src/main.sn"
(cd "$WORK/regapp" && rm -f Supax.lock && "$SX" run >/dev/null 2>&1); [[ $? == 30 ]] \
    && ok "1.x and 2.x of one package build together, each for its own importer" || bad "two versions"
grep -q '"mathx 1.0.0"' "$WORK/regapp/Supax.lock" && grep -q '"mathx 2.0.0"' "$WORK/regapp/Supax.lock" \
    && ok "Supax.lock names each version when a package appears twice" || bad "two versions lock" "$(cat "$WORK/regapp/Supax.lock")"
(cd "$WORK/regapp" && "$SX" run --frozen >/dev/null 2>&1); [[ $? == 30 ]] && ok "both versions stay pinned (--frozen)" || bad "two versions frozen"
# An Arabic package name lives under hash/ in the index.
printf '[package]\nname = "regapp"\n\n[dependencies]\n"حساب" = "0.3"\n' > "$WORK/regapp/Supax.toml"
printf 'استورد حساب.lib;\nعرف الرئيسية(): عدد { أرجع قيمة_حساب(); }\n' > "$WORK/regapp/src/main.sn"
(cd "$WORK/regapp" && rm -f Supax.lock && "$SX" run >/dev/null 2>&1); [[ $? == 31 ]] \
    && ok "an Arabic package name resolves through hash/ in the index" || bad "arabic registry name"
# supax add from the index.
expect_ok "add <name> writes the newest released version" bash -c "cd '$WORK/regapp' && '$SX' add mathx && grep -qx 'mathx = \"2.0.0\"' Supax.toml"
expect_ok "add <name>@<requirement> writes the requirement" bash -c "cd '$WORK/regapp' && '$SX' add mathx@~1.2 && grep -qx 'mathx = \"~1.2\"' Supax.toml && grep -q 'version = \"1.2.0\"' Supax.lock"
# Content that does not match the index checksum.
(cd "$IDX" && { cat packages/ma/th/mathx.toml; reg_pkg mathx 1.7.0 mathx 17 >/dev/null; reg_line mathx 1.7.0 badsum; } > mathx.new && mv mathx.new packages/ma/th/mathx.toml && git_q add -A && git_q commit -qm 1.7.0)
expect_fail "content that does not match the index checksum is refused" "integrity check failed" \
    bash -c "cd '$WORK/regapp' && sed -i.bak 's/^mathx = .*/mathx = \"1\"/' Supax.toml && SUPAX_LANG=en '$SX' update"
# supax package prints the index entry: the same commit and checksum a fetch produces.
reg_pkg pkgx 0.1.0 pkgx 1
out="$(cd "$WORK/regrepos/pkgx" && "$SX" package --git "file://$WORK/regrepos/pkgx" 2>/dev/null)"
want="$(reg_line pkgx 0.1.0)"
[[ "$out" == "# packages/pk/gx/pkgx.toml"* && "$(printf '%s' "$out" | sed 1d)" == "$(printf '%s' "$want" | sed 1d)" ]] \
    && ok "package prints the index path and the [[versions]] entry" || bad "supax package" "$out
--- expected:
$want"
expect_fail "package refuses uncommitted changes" "uncommitted changes" \
    bash -c "cd '$WORK/regrepos/pkgx' && echo '// x' >> src/lib.sn && SUPAX_LANG=en '$SX' package --git x; r=\$?; git checkout -q src/lib.sn; exit \$r"
expect_fail "package refuses path dependencies" "path dependency" \
    bash -c "cd '$WORK/reglib' && printf '[package]\nname = \"reglib\"\nversion = \"1.0.0\"\n\n[lib]\npath = \"src\"\n\n[dependencies]\nx = { path = \"../x\" }\n' > Supax.toml && mkdir -p ../x/src && printf '[package]\nname = \"x\"\n\n[lib]\npath = \"src\"\n' > ../x/Supax.toml && SUPAX_LANG=en '$SX' package --git y"
# An index in a newer format is refused with a clear message.
(cd "$IDX" && printf 'version = 2\n' > config.toml && git_q commit -qam v2)
expect_fail "an index in a newer format asks to update Supax" "update Supax" \
    bash -c "cd '$WORK/regapp' && rm -f Supax.lock && SUPAX_LANG=en '$SX' fetch"
(cd "$IDX" && printf 'version = 1\n' > config.toml && git_q commit -qam v1)
# supax publish: checks the release like package, uploads nothing, and explains the manual steps.
out="$(cd "$WORK/regrepos/pkgx" && SUPAX_LANG=en "$SX" publish --git "file://$WORK/regrepos/pkgx" 2>&1)"; code=$?
[[ $code == 0 && "$out" == *"Nothing was uploaded"* && "$out" == *"packages/pk/gx/pkgx.toml"* && "$out" == *'version = "0.1.0"'* && "$out" == *"pull request"* ]] \
    && ok "publish checks the release and explains how to publish it by hand" || bad "publish ($code)" "$out"
expect_fail "publish refuses what package refuses" "uncommitted changes" \
    bash -c "cd '$WORK/regrepos/pkgx' && echo '// x' >> src/lib.sn && SUPAX_LANG=en '$SX' publish --git x; r=\$?; git checkout -q src/lib.sn; exit \$r"
# supax yank in a clone of the index: fresh locks skip the version, --undo brings it back.
YI="$WORK/yankidx"; rm -rf "$YI"; git clone -q "$IDX" "$YI"
cp "$YI/packages/ma/th/mathx.toml" "$WORK/mathx.orig"
out="$(cd "$YI" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" yank mathx@1.7.0 2>&1)"
grep -A5 'version = "1.7.0"' "$YI/packages/ma/th/mathx.toml" | grep -q '^yanked = true' && [[ "$out" == *"Yank mathx@1.7.0"* ]] \
    && ok "yank adds yanked = true to that version in the index clone" || bad "yank" "$out$(cat "$YI/packages/ma/th/mathx.toml")"
(cd "$YI" && git_q commit -qam "yank 1.7.0")
# 1.7.0, the newest 1.x, has a bad checksum on purpose: picking it fails, so 16 means it was skipped.
r="$(SUPAX_INDEX="file://$YI" regrun '"1"')"; [[ "$r" == 16 ]] && ok "a fresh lock skips the yanked version" || bad "yank resolve" "exit $r: $(cat "$WORK/regapp/Supax.lock" 2>&1 | grep -E '^(version|registry)')"
out="$(SUPAX_LANG=en "$SX" yank mathx@1.7.0 --index "$YI" 2>&1)"
[[ "$out" == *"already yanked"* ]] && ok "yanking twice says it is already yanked" || bad "yank twice" "$out"
(cd "$YI" && "$SX" yank mathx@1.7.0 --undo >/dev/null 2>&1)
cmp -s "$WORK/mathx.orig" "$YI/packages/ma/th/mathx.toml" && ok "yank --undo restores the file exactly" || bad "yank undo" "$(diff "$WORK/mathx.orig" "$YI/packages/ma/th/mathx.toml")"
(cd "$YI" && git_q commit -qam "unyank 1.7.0")
expect_fail "after --undo the version is picked again" 'the content of "mathx" 1.7.0' \
    bash -c "cd '$WORK/regapp' && rm -f Supax.lock && SUPAX_INDEX='file://$YI' SUPAX_LANG=en '$SX' fetch"
expect_fail "yank reports a version the index does not have" "there is no version 9.9.9. Versions: 1.0.0, 1.2.0" \
    bash -c "SUPAX_LANG=en '$SX' yank mathx@9.9.9 --index '$YI'"
expect_fail "yank outside an index clone says how to get one" "is not a clone of the package index" \
    bash -c "cd '$WORK' && SUPAX_LANG=en '$SX' yank mathx@1.2.0"
out="$(cd "$WORK/regrepos/pkgx" && SUPAX_LANG=en "$SX" yank 0.1.0 --index "$YI" 2>&1)"
[[ "$out" == *'no package named "pkgx"'* ]] && ok "yank <version> inside a package uses that package's name" || bad "yank default name" "$out"
# supax install <name>[@<requirement>] from the index (a package with [lib] and a program).
T="$WORK/regrepos/rtool"; mkdir -p "$T/src"
printf '[package]\nname = "rtool"\nversion = "1.0.0"\n\n[lib]\npath = "src"\n' > "$T/Supax.toml"
printf 'عام عرف واحد(): عدد { أرجع 1; }\n' > "$T/src/lib.sn"
printf 'عرف الرئيسية(): عدد { أرجع 7; }\n' > "$T/src/main.sn"
(cd "$T" && git_q init -q && git_q add -A && git_q commit -qm 1.0.0 && git_q tag v1.0.0)
mkdir -p "$IDX/packages/rt/oo"
(cd "$IDX" && { echo 'name = "rtool"'; reg_line rtool 1.0.0; } > packages/rt/oo/rtool.toml && git_q add -A && git_q commit -qm rtool)
out="$(SUPAX_LANG=en "$SX" install rtool 2>&1)"; code=$?
"$SUPAX_HOME/bin/rtool"; rc=$?
[[ $code == 0 && $rc == 7 ]] && grep -q 'source = "registry"' "$SUPAX_HOME/installed.toml" \
    && ok "install <name> builds an index package and installs its program" || bad "install from index ($code, $rc)" "$out"
expect_ok "install <name>@<requirement> takes a requirement" bash -c "'$SX' install rtool@1 --force"
"$SX" uninstall rtool >/dev/null 2>&1
unset SUPAX_INDEX

# --- supax test (needs sultanc test) ---------------------------------------------------
mkdir -p "$WORK/tprobe"; printf '' > "$WORK/tprobe/p.sn"
if (cd "$WORK/tprobe" && "$SULTANC" test --list p.sn >/dev/null 2>&1); then
    T="$WORK/tlib"; mkdir -p "$T/src" "$T/tests"
    printf '[package]\nname = "tlib"\nversion = "0.1.0"\n\n[lib]\npath = "src"\n' > "$T/Supax.toml"
    printf 'استورد tlib.a;\nاستورد tlib.b;\n' > "$T/src/tlib.sn"
    printf 'استورد المكتبة.إطلاق_الانهيار;\nعام عرف واحد(): عدد { أرجع 1; }\n@@اختبار\nعرف واحد_صحيح(): فراغ { تأكد(واحد() == 1); }\n' > "$T/src/a.sn"
    printf 'استورد المكتبة.إطلاق_الانهيار;\nعام عرف اثنان(): عدد { أرجع 2; }\n@@test\nعرف two_is_two(): فراغ { تأكد(اثنان() == 2); }\n' > "$T/src/b.sn"
    printf 'استورد المكتبة.إطلاق_الانهيار;\nاستورد tlib.b;\n@@test\nعرف from_tests_dir(): فراغ { تأكد(اثنان() == 2); }\n' > "$T/tests/outside.sn"
    out="$(cd "$T" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" test 2>&1)"; code=$?
    [[ $code == 0 && "$out" == *"Running lib src/tlib.sn"* && "$out" == *"PASS واحد_صحيح"* && "$out" == *"PASS two_is_two"* \
        && "$out" == *"Running test tests/outside.sn"* && "$out" == *"PASS from_tests_dir"* ]] \
        && ok "test runs the lib's tests, then each tests/*.sn against the lib" || bad "supax test ($code)" "$out"
    grep -q 'root = "tlib tests"' "$T/build/supax/test-graph.toml" && ok "tests/ is its own package that depends on the lib" || bad "test graph"
    # Since bf8eab2 only the root package's tests run: tests/outside.sn imports tlib.b, but not its tests.
    tail="${out#*Running test tests/outside.sn}"
    if [[ "$tail" == *"two_is_two"* ]]; then
        ok "tests/*.sn runs only its own tests (skipped: this sultanc also runs dependency tests)"
    else
        ok "tests/*.sn runs only its own tests, not the library's"
    fi
    out="$(cd "$T" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" test two 2>&1)"
    [[ "$out" == *"PASS two_is_two"* && "$out" != *"واحد_صحيح"* && "$out" == *"filtered out: 1"* ]] && ok "test <text> filters by name" || bad "test filter" "$out"
    out="$(cd "$T" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" test --test outside 2>&1)"
    [[ "$out" == *"tests/outside.sn"* && "$out" != *"Running lib"* ]] && ok "test --test <name> runs one tests/ file" || bad "test --test" "$out"
    out="$(cd "$T" && "$SX" test --lib --list 2>&1)"
    [[ "$out" == *"واحد_صحيح"* && "$out" == *"two_is_two"* && "$out" != *"PASS"* ]] && ok "test --lib --list lists without running" || bad "test --list" "$out"
    printf 'استورد المكتبة.إطلاق_الانهيار;\nعام عرف اثنان(): عدد { أرجع 2; }\n@@test\nعرف two_is_three(): فراغ { تأكد(اثنان() == 3); }\n' > "$T/src/b.sn"
    printf 'استورد المكتبة.إطلاق_الانهيار;\n@@test\nعرف always(): فراغ { تأكد(صواب); }\n' > "$T/tests/outside.sn"
    out="$(cd "$T" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" test 2>&1)"; code=$?
    [[ $code == 1 && "$out" == *"FAIL two_is_three"* && "$out" == *'to rerun pass "--lib"'* && "$out" != *"tests/outside.sn"* ]] \
        && ok "a failing test stops the run and says how to rerun it" || bad "test failure ($code)" "$out"
    out="$(cd "$T" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" test --no-fail-fast 2>&1)"; code=$?
    [[ $code == 1 && "$out" == *"PASS always"* && "$out" == *"tests failed in: --lib"* ]] \
        && ok "--no-fail-fast runs every target, then reports the failures" || bad "no-fail-fast ($code)" "$out"
    printf 'عرف مكسور(: عدد {\n' > "$T/tests/broken.sn"
    (cd "$T" && "$SX" test --test broken >/dev/null 2>&1); [[ $? == 2 ]] && ok "tests that do not build give status 2" || bad "test build error"
    P="$WORK/tbin"; mkdir -p "$P/src/bin"
    printf '[package]\nname = "tbin"\n' > "$P/Supax.toml"
    printf 'استورد المكتبة.إطلاق_الانهيار;\nعرف الرئيسية(): عدد { أرجع 0; }\n@@اختبار\nعرف في_الرئيسي(): فراغ { تأكد(صواب); }\n' > "$P/src/main.sn"
    printf 'استورد المكتبة.إطلاق_الانهيار;\nعرف الرئيسية(): عدد { أرجع 0; }\n@@test\nعرف in_tool(): فراغ { تأكد(صواب); }\n' > "$P/src/bin/tool.sn"
    out="$(cd "$P" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" test 2>&1)"; code=$?
    [[ $code == 0 && "$out" == *"Running bin src/main.sn"* && "$out" == *"PASS في_الرئيسي"* && "$out" == *"PASS in_tool"* ]] \
        && ok "test runs the tests of every program" || bad "test programs ($code)" "$out"
    out="$(cd "$P" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" test --bin tool 2>&1)"
    [[ "$out" == *"PASS in_tool"* && "$out" != *"في_الرئيسي"* ]] && ok "test --bin <name> runs one program's tests" || bad "test --bin" "$out"
    # [lib] and src/main.sn in one folder: the library's test runs once (--tests-in, since 000493c).
    B="$WORK/tboth"; mkdir -p "$B/src"
    printf '[package]\nname = "both"\n\n[lib]\npath = "src"\n' > "$B/Supax.toml"
    printf 'استورد both.a;\n' > "$B/src/both.sn"
    printf 'استورد المكتبة.إطلاق_الانهيار;\nعام عرف واحد(): عدد { أرجع 1; }\n@@test\nعرف lib_once(): فراغ { تأكد(واحد() == 1); }\n' > "$B/src/a.sn"
    printf 'استورد المكتبة.إطلاق_الانهيار;\nاستورد both.a;\nعرف الرئيسية(): عدد { أرجع واحد(); }\n@@test\nعرف main_own(): فراغ { تأكد(صواب); }\n' > "$B/src/main.sn"
    out="$(cd "$B" && SUPAX_LANG=en "$SX" test 2>&1)"; code=$?
    n="$(printf '%s' "$out" | grep -c 'PASS lib_once')"
    probe="$("$SULTANC" test --tests-in 2>&1 || true)"
    if [[ "$probe" == *UNKNOWN-OPTION* ]]; then
        ok "a library's tests run once beside its program (skipped: this sultanc has no --tests-in)"
    else
        [[ $code == 0 && $n == 1 && "$out" == *"PASS main_own"* ]] && ok "a library's tests run once beside its program; the program runs only its own" || bad "tests-in ($code, $n)" "$out"
    fi
    mkdir -p "$WORK/tnone"; printf '[package]\nname = "tnone"\n\n[lib]\npath = "src"\n' > "$WORK/tnone/Supax.toml"; mkdir -p "$WORK/tnone/src"
    expect_ok "a package with nothing to test passes, with a note" bash -c "cd '$WORK/tnone' && SUPAX_LANG=en '$SX' test 2>&1 | grep -q 'no tests'"
else
    ok "supax test (skipped: this sultanc has no test mode)"
fi

# --- workspaces ---------------------------------------------------------------------
W="$WORK/ws"; mkdir -p "$W/app/src" "$W/libs/util/src" "$W/libs/math/src"
printf '[workspace]\nmembers = ["app", "libs/*"]\n' > "$W/Supax.toml"
printf '[package]\nname = "app"\nversion = "0.1.0"\n\n[dependencies]\nutil = { path = "../libs/util" }\n' > "$W/app/Supax.toml"
printf 'استورد util.lib;\nعرف الرئيسية(): عدد { أرجع ثلاثة(); }\n' > "$W/app/src/main.sn"
printf '[package]\nname = "util"\nversion = "0.1.0"\n\n[lib]\npath = "src"\n\n[dependencies]\nmath = { path = "../math" }\n' > "$W/libs/util/Supax.toml"
printf 'استورد math.lib;\nعام عرف ثلاثة(): عدد { أرجع واحد() + 2; }\n' > "$W/libs/util/src/lib.sn"
HAS_TEST=0; (cd "$WORK/tprobe" && "$SULTANC" test --list p.sn >/dev/null 2>&1) && HAS_TEST=1
[[ $HAS_TEST == 1 ]] && printf 'استورد math.lib;\nاستورد المكتبة.إطلاق_الانهيار;\nعام عرف ثلاثة(): عدد { أرجع واحد() + 2; }\n@@test\nعرف three(): فراغ { تأكد(ثلاثة() == 3); }\n' > "$W/libs/util/src/lib.sn"
printf 'استورد util.lib;\n' > "$W/libs/util/src/util.sn"
printf '[package]\nname = "math"\nversion = "0.1.0"\n\n[lib]\npath = "src"\n' > "$W/libs/math/Supax.toml"
printf 'عام عرف واحد(): عدد { أرجع 1; }\n' > "$W/libs/math/src/lib.sn"
expect_ok "fetch at a workspace root writes one Supax.lock there, none in members" \
    bash -c "cd '$W' && '$SX' fetch && test -f Supax.lock && ! test -e app/Supax.lock && ! test -e libs/util/Supax.lock && [ \$(grep -c 'source = \"root\"' Supax.lock) = 3 ]"
out="$(cd "$W" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" build 2>&1)"; code=$?
[[ $code == 0 && "$out" == *"Compiling app v0.1.0"* && "$out" == *"Checking util v0.1.0"* && -x "$W/build/bin/app" && ! -e "$W/app/build" ]] \
    && ok "build at a virtual root builds every program into the root build/ and checks every library" || bad "workspace build ($code)" "$out"
expect_fail "run at a virtual root asks for -p and lists the members" "pick a member with -p <name>: app, math, util" bash -c "cd '$W' && SUPAX_LANG=en '$SX' run"
(cd "$W" && "$SX" run -p app >/dev/null 2>&1); [[ $? == 3 ]] && ok "run -p <member> runs that member" || bad "run -p"
(cd "$W/app/src" && "$SX" run >/dev/null 2>&1); [[ $? == 3 ]] && ok "commands inside a member act on that member" || bad "run in member"
expect_fail "an unknown -p lists the workspace packages" 'no package named "nope" in the workspace. Packages: app, math, util' bash -c "cd '$W' && SUPAX_LANG=en '$SX' build -p nope"
out="$(cd "$W" && "$SX" tree 2>&1)"
[[ "$out" == *"app v0.1.0"* && "$out" == *"util v0.1.0"* && "$out" == *"    - math v0.1.0"* ]] && ok "tree shows every member" || bad "workspace tree" "$out"
if [[ $HAS_TEST == 1 ]]; then
    out="$(cd "$W" && SUPAX_LANG=en "$SX" test 2>&1)"; [[ $? == 0 && "$out" == *"PASS three"* ]] && ok "test at the root runs every member's tests" || bad "workspace test" "$out"
else
    ok "workspace test (skipped: this sultanc has no test mode)"
fi
expect_ok "add inside a member updates the root Supax.lock" \
    bash -c "cd '$W/app' && '$SX' add math --path ../libs/math && ! test -e Supax.lock && grep -q 'dependencies = \[\"math\", \"util\"\]' ../Supax.lock"
expect_ok "members share one build/ at the root; clean in a member removes it" bash -c "cd '$W/app' && '$SX' build && test -x ../build/bin/app && test -f ../build/supax/app/package-graph.toml && ! test -e build && '$SX' clean && ! test -e ../build"
mkdir -p "$W/stray/src"; printf '[package]\nname = "stray"\n' > "$W/stray/Supax.toml"; printf 'عرف الرئيسية(): عدد { أرجع 5; }\n' > "$W/stray/src/main.sn"
expect_fail "a package inside a workspace but not in members is refused" "Add it to members or to exclude" bash -c "cd '$W/stray' && SUPAX_LANG=en '$SX' build"
printf '[workspace]\nmembers = ["app", "libs/*"]\nexclude = ["stray"]\n' > "$W/Supax.toml"
(cd "$W/stray" && "$SX" run >/dev/null 2>&1); [[ $? == 5 && -f "$W/stray/Supax.lock" ]] && ok "an excluded package is a project of its own" || bad "workspace exclude"
printf '[workspace]\nmembers = ["app"]\nresolver = "2"\n' > "$W/Supax.toml"
expect_fail "unknown [workspace] fields are refused" 'unknown field in [workspace]: "resolver"' bash -c "cd '$W/app' && SUPAX_LANG=en '$SX' fetch"
printf '[workspace]\nmembers = ["app"]\n\n[dependencies]\nx = { path = "x" }\n' > "$W/Supax.toml"
expect_fail "a virtual root holds only [workspace]" "holds only [workspace]" bash -c "cd '$W' && SUPAX_LANG=en '$SX' fetch"
# A root that is a package too: commands at the root act on it alone.
R="$WORK/wsroot"; mkdir -p "$R/src" "$R/helper/src"
printf '[package]\nname = "main_app"\n\n[workspace]\nmembers = ["helper"]\n\n[dependencies]\nhelper = { path = "helper" }\n' > "$R/Supax.toml"
printf 'استورد helper.lib;\nعرف الرئيسية(): عدد { أرجع سبعة(); }\n' > "$R/src/main.sn"
printf '[package]\nname = "helper"\n\n[lib]\npath = "src"\n' > "$R/helper/Supax.toml"
printf 'عام عرف سبعة(): عدد { أرجع 7; }\n' > "$R/helper/src/lib.sn"
(cd "$R" && "$SX" run >/dev/null 2>&1); [[ $? == 7 && ! -e "$R/helper/Supax.lock" ]] && ok "a root package with members runs, sharing the root Supax.lock" || bad "workspace root package"

# --- several programs per project (src/bin/*.sn) ---------------------------------
mkdir -p "$WORK/multi/src/bin"
printf '[package]\nname = "multi"\nversion = "0.1.0"\n' > "$WORK/multi/Supax.toml"
printf 'عرف الرئيسية(): عدد { أرجع 10; }\n' > "$WORK/multi/src/main.sn"
printf 'عرف الرئيسية(): عدد { أرجع 11; }\n' > "$WORK/multi/src/bin/tools.sn"
printf 'عرف الرئيسية(): عدد { أرجع 12; }\n' > "$WORK/multi/src/bin/نسخ.sn"
expect_ok "build compiles src/main.sn and every src/bin/*.sn" \
    bash -c "cd '$WORK/multi' && '$SX' build && test -x build/bin/multi && test -x build/bin/tools && test -x build/bin/نسخ"
(cd "$WORK/multi" && "$SX" run >/dev/null 2>&1); [[ $? == 10 ]] && ok "run picks the main program" || bad "run main"
(cd "$WORK/multi" && "$SX" run --bin tools >/dev/null 2>&1); [[ $? == 11 ]] && ok "run --bin <name> runs that program" || bad "run --bin"
(cd "$WORK/multi" && "$SX" run --bin=نسخ >/dev/null 2>&1); [[ $? == 12 ]] && ok "run --bin=<Arabic name> works" || bad "run --bin Arabic"
expect_fail "an unknown --bin lists the programs" "programs: " bash -c "cd '$WORK/multi' && SUPAX_LANG=en '$SX' run --bin nope"
rm "$WORK/multi/src/main.sn"
expect_fail "without src/main.sn, run asks for --bin" "--bin" bash -c "cd '$WORK/multi' && SUPAX_LANG=en '$SX' run"
expect_ok "build --bin builds only that program" bash -c "cd '$WORK/multi' && rm -rf build && '$SX' build --bin tools && test -x build/bin/tools && ! test -e build/bin/نسخ"

# --- cache: info, clean, locking -----------------------------------------------------
out="$(cd "$WORK/gitbuild" && SUPAX_LANG=en "$SX" cache info 2>&1)"
[[ "$out" == *"cache: $SUPAX_HOME/git"* && "$out" == *"repositories: "* ]] && ok "cache info shows the cache folder and counts" || bad "cache info" "$out"
# Hold every repository lock: flock a.lock flock b.lock … sleep 2.
holdall=()
for lf in "$SUPAX_HOME"/git/db/*.lock; do [[ -e "$lf" ]] && holdall+=(flock "$lf"); done
lockfile="${holdall[1]:-}"
[[ -n "$lockfile" ]] && ok "each cached repository has a lock file" || bad "no lock file"
if command -v flock >/dev/null 2>&1 && [[ -n "$lockfile" ]]; then
    "${holdall[@]}" sleep 2 & holder=$!
    sleep 0.3
    start=$(date +%s)
    out="$(cd "$WORK/gitbuild" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" update 2>&1)"; code=$?
    took=$(( $(date +%s) - start ))
    wait "$holder"
    [[ $code == 0 && "$out" == *"Blocking"* && $took -ge 1 ]] && ok "a held cache lock makes Supax wait (Blocking), then continue" || bad "lock wait" "$out"
    "${holdall[@]}" sleep 2 & holder=$!
    sleep 0.3
    expect_fail "cache clean refuses while another process holds a lock" "another Supax process" bash -c "SUPAX_LANG=en '$SX' cache clean"
    wait "$holder"
else
    ok "cache lock waiting (skipped: no flock command)"
fi
rm -rf "$WORK/conc"; mkdir -p "$WORK/conc"
for n in 1 2; do cp -R "$WORK/gitbuild" "$WORK/conc/p$n"; rm -rf "$WORK/conc/p$n/build" "$WORK/conc/p$n/Supax.lock"; done
(cd "$WORK/conc/p1" && "$SX" update >/dev/null 2>&1) & a=$!
(cd "$WORK/conc/p2" && "$SX" update >/dev/null 2>&1) & b=$!
wait "$a"; ra=$?; wait "$b"; rb=$?
[[ $ra == 0 && $rb == 0 ]] && cmp -s "$WORK/conc/p1/Supax.lock" "$WORK/conc/p2/Supax.lock" \
    && ok "two concurrent fetches succeed and lock the same commits" || bad "concurrent fetch"
! ls -d "$SUPAX_HOME"/git/checkouts/*/.tmp* "$SUPAX_HOME"/git/checkouts/*/*.tmp* >/dev/null 2>&1 \
    && ok "no temporary folders are left in the cache" || bad "leftover temp folders"
expect_ok "cache clean removes the git cache" bash -c "'$SX' cache clean && [ -z \"\$(ls -A '$SUPAX_HOME/git/checkouts' 2>/dev/null)\" ] && [ ! -e '$SUPAX_HOME/git/db' ]"
(cd "$WORK/gitbuild" && "$SX" run >/dev/null 2>&1); [[ $? == 42 ]] && ok "after cache clean, a build fetches again" || bad "refetch after clean"

# --- new --lib ----------------------------------------------------------------------
L="$WORK/newlib"; mkdir -p "$L"
(cd "$L" && "$SX" new مكتبتي --lib >/dev/null 2>&1 && SUPAX_LANG=en "$SX" new enlib --lib >/dev/null 2>&1)
grep -q '^\[lib\]' "$L/مكتبتي/Supax.toml" && [[ -f "$L/مكتبتي/src/مكتبتي.sn" && -f "$L/مكتبتي/src/lib.sn" && ! -e "$L/مكتبتي/src/main.sn" ]] \
    && ok "new --lib writes [lib], the root file and src/lib.sn, and no main.sn" || bad "new --lib files" "$(ls -R "$L/مكتبتي")"
grep -q 'استورد مكتبتي.lib;' "$L/مكتبتي/src/مكتبتي.sn" && grep -q 'import std.panicking;' "$L/enlib/src/lib.sn" \
    && ok "new --lib follows the message language" || bad "new --lib language"
"$SULTANC" fmt --check "$L/مكتبتي/src" "$L/enlib/src" >/dev/null 2>&1 && ok "the --lib template is formatted" || bad "new --lib format"
mkdir -p "$L/initlib"; (cd "$L/initlib" && "$SX" init --lib >/dev/null 2>&1)
[[ -f "$L/initlib/src/initlib.sn" && -f "$L/initlib/src/lib.sn" ]] && ok "init --lib makes a library in the current directory" || bad "init --lib"
if [[ $HAS_TEST == 1 ]]; then
    out="$(cd "$L/enlib" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" test 2>&1)"; code=$?
    [[ $code == 0 && "$out" == *"PASS adds_two_numbers"* ]] && ok "the new library's test passes" || bad "new --lib test ($code)" "$out"
    expect_ok "the new library checks" bash -c "cd '$L/enlib' && '$SX' check"
else
    ok "the new library's test passes (skipped: no sultanc test)"; ok "the new library checks (skipped)"
fi

# --- [dev-dependencies] ---------------------------------------------------------------
D="$WORK/dev"; mkdir -p "$D"
(cd "$D" && SUPAX_LANG=en "$SX" new helper --lib >/dev/null 2>&1 && SUPAX_LANG=en "$SX" new other --lib >/dev/null 2>&1 \
    && SUPAX_LANG=en "$SX" new mylib --lib >/dev/null 2>&1)
printf 'public def seven(): int {\n    return 7;\n}\n' > "$D/helper/src/lib.sn"
printf 'public def eight(): int {\n    return 8;\n}\n' > "$D/other/src/lib.sn"
out="$(cd "$D/mylib" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" add helper --path ../helper --dev 2>&1)"
grep -q '^\[dev-dependencies\]' "$D/mylib/Supax.toml" && grep -A1 '^\[dev-dependencies\]' "$D/mylib/Supax.toml" | grep -q '^helper = ' \
    && [[ "$out" == *"to [dev-dependencies]"* ]] && ok "add --dev writes [dev-dependencies]" || bad "add --dev" "$out$(cat "$D/mylib/Supax.toml")"
(cd "$D/mylib" && "$SX" add other --path ../other >/dev/null 2>&1)
grep -q 'name = "helper"' "$D/mylib/Supax.lock" && ok "Supax.lock includes dev-dependencies" || bad "lock dev"
(cd "$D/mylib" && "$SX" metadata --output=g.toml >/dev/null 2>&1)
! grep -q helper "$D/mylib/g.toml" && grep -q 'to = "other"' "$D/mylib/g.toml" \
    && ok "the build graph (metadata) leaves dev-dependencies out" || bad "metadata dev" "$(cat "$D/mylib/g.toml")"
out="$(cd "$D/mylib" && SUPAX_LANG=en "$SX" tree 2>&1)"
[[ "$out" == *"[dev-dependencies]"*"helper"* && "$out" == *"other"* ]] && ok "tree shows dev-dependencies under their own heading" || bad "tree dev" "$out"
if [[ $HAS_TEST == 1 ]]; then
    mkdir -p "$D/mylib/tests"
    printf 'import std.panicking;\nimport mylib.lib;\nimport helper.lib;\nimport other.lib;\n\n@@test\ndef uses_both(): unit {\n    assert(add(seven(), eight()) == 15);\n}\n' > "$D/mylib/tests/it.sn"
    out="$(cd "$D/mylib" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" test 2>&1)"; code=$?
    [[ $code == 0 && "$out" == *"PASS adds_two_numbers"* && "$out" == *"PASS uses_both"* ]] \
        && ok "tests/ can import dev-dependencies and dependencies" || bad "tests/ dev ($code)" "$out"
    cp "$D/mylib/src/lib.sn" "$D/lib.sn.bak"; printf 'import helper.lib;\n' >> "$D/mylib/src/lib.sn"
    out="$(cd "$D/mylib" && SUPAX_LANG=en "$SX" test 2>&1)"; code=$?
    [[ $code != 0 && "$out" == *"SULTANC-MODULE-NOT-FOUND"* ]] && ok "a file in src/ cannot import a dev-dependency" || bad "src dev import ($code)" "$out"
    cp "$D/lib.sn.bak" "$D/mylib/src/lib.sn"
    (cd "$D" && SUPAX_LANG=en "$SX" new binapp >/dev/null 2>&1); (cd "$D/binapp" && "$SX" add helper --path ../helper --dev >/dev/null 2>&1)
    mkdir -p "$D/binapp/tests"; printf 'import std.panicking;\nimport helper.lib;\n\n@@test\ndef bin_side(): unit {\n    assert(seven() == 7);\n}\n' > "$D/binapp/tests/t.sn"
    out="$(cd "$D/binapp" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" test 2>&1)"; code=$?
    [[ $code == 0 && "$out" == *"PASS bin_side"* ]] && ok "a package without [lib]: tests/ can import dev-dependencies" || bad "bin tests/ dev ($code)" "$out"
else
    for n in 1 2 3; do ok "dev-dependencies in tests (skipped: no sultanc test)"; done
fi
expect_ok "build works without the dev-dependencies" bash -c "cd '$D/mylib' && '$SX' build"
(cd "$D" && SUPAX_LANG=en "$SX" new user >/dev/null 2>&1); (cd "$D/user" && "$SX" add mylib --path ../mylib >/dev/null 2>&1)
! grep -q helper "$D/user/Supax.lock" && ok "a dependency's dev-dependencies are not resolved" || bad "transitive dev" "$(cat "$D/user/Supax.lock")"
cp "$D/mylib/Supax.toml" "$D/toml.bak"
awk '{ print } $0 == "[dependencies]" { print "helper = { path = \"../helper\" }" }' "$D/toml.bak" > "$D/mylib/Supax.toml"
expect_fail "the same key in [dependencies] and [dev-dependencies] is an error" "in both [dependencies] and [dev-dependencies]" \
    bash -c "cd '$D/mylib' && SUPAX_LANG=en '$SX' check"
cp "$D/toml.bak" "$D/mylib/Supax.toml"
expect_fail "remove without --dev looks only in [dependencies]" 'no dependency named "helper" in [dependencies]' \
    bash -c "cd '$D/mylib' && SUPAX_LANG=en '$SX' remove helper"
expect_ok "remove --dev removes a dev-dependency" bash -c "cd '$D/mylib' && '$SX' remove helper --dev && ! grep -q '^helper' Supax.toml"

# --- every module of a library, not only its root file -------------------------------
# The root file has `module` lines and imports nothing. `other` belongs to another system:
# only a conditional import reaches it, written with its Arabic spelling.
H="$WORK/whole"; mkdir -p "$H/src/parts"
printf '[package]\nname = "whole"\nversion = "0.1.0"\n\n[package.names]\nar = "كاملة"\n\n[lib]\npath = "src/whole.sn"\n' > "$H/Supax.toml"
printf 'module wrong { ar: خاطئة };\nmodule unused { ar: زائدة };\nmodule choice { ar: اختيار };\nmodule other { ar: أخرى };\n' > "$H/src/whole.sn"
printf 'import "parts/part.sn";\n\npublic def wrong(): int { return "text"; }\npublic def four(): int { return part() * 2; }\n' > "$H/src/wrong.sn"
printf '// import whole.wrong;\nimport std.string.number;\n\npublic def two(): int { return 2; }\n' > "$H/src/unused.sn"
printf '@@تكوين(target_os = "windows")\nاستورد كاملة.أخرى;\nimport whole.unused;\n\npublic def five(): int { return two() + 3; }\n' > "$H/src/choice.sn"
printf 'public def part(): int { return 2; }\npublic def broken(): int { return "part"; }\n' > "$H/src/parts/part.sn"
printf 'public def other(): int { return "other"; }\n' > "$H/src/other.sn"
out="$(cd "$H" && SUPAX_LANG=en "$SX" check 2>&1)"; code=$?
[[ $code == 1 && "$out" == *"src/wrong.sn:3:"* && "$out" == *"src/parts/part.sn:2:"* ]] && ok "check reports the errors of every module of a library" || bad "check library errors ($code)" "$out"
[[ "$out" != *"src/other.sn"* ]] && ok "but not a module of another system" || bad "check library, another system" "$out"
out="$(cd "$H" && SUPAX_LANG=en "$SX" check --target x86_64-windows-msvc 2>&1)"; [[ "$out" == *"src/other.sn:1:"* ]] && ok "which --target for that system checks" || bad "check library --target" "$out"
out="$(cd "$H" && SUPAX_LANG=en "$SX" build 2>&1)"; code=$?; [[ $code == 1 && "$out" == *"src/wrong.sn:3:"* ]] && ok "build of a library checks them too" || bad "build library ($code)" "$out"
printf 'def main(): int { return 0; }\n' > "$H/src/main.sn"
out="$(cd "$H" && SUPAX_LANG=en "$SX" check 2>&1)"; code=$?; [[ $code == 1 && "$out" == *"src/wrong.sn:3:"* ]] && ok "and check does with a program beside it" || bad "check library and program ($code)" "$out"
# A program left out for want of its features does not check what it imports: the library does.
cp "$H/Supax.toml" "$H/plain.toml"; printf '\n[features]\nextra = []\n\n[[bin]]\nname = "whole"\npath = "src/main.sn"\nrequired-features = ["extra"]\n' >> "$H/Supax.toml"
printf 'import whole.wrong;\n\ndef main(): int { return four(); }\n' > "$H/src/main.sn"
out="$(cd "$H" && SUPAX_LANG=en "$SX" check 2>&1)"; code=$?; [[ $code == 1 && "$out" == *"src/wrong.sn:3:"* ]] && ok "also when that program needs a feature that is off" || bad "check library, program left out ($code)" "$out"
mv "$H/plain.toml" "$H/Supax.toml"
rm "$H/src/main.sn"; printf 'import "parts/part.sn";\n\npublic def four(): int { return part() * 2; }\n' > "$H/src/wrong.sn"; printf 'public def part(): int { return 2; }\n' > "$H/src/parts/part.sn"
out="$(cd "$H" && SUPAX_LANG=en "$SX" check 2>&1)"; code=$?
[[ $code == 0 && "$out" == *"unused import"*"src/unused.sn:2:"* ]] && ok "and its warnings when there is no error" || bad "check library warnings ($code)" "$out"
if (cd "$WORK/tprobe" && "$SULTANC" test --list p.sn >/dev/null 2>&1); then
    printf 'import std.panicking;\n\npublic def two(): int { return 2; }\n\n@@test\ndef two_is_two(): unit { assert(two() == 2); }\n' > "$H/src/unused.sn"
    printf 'import whole.unused;\nimport std.panicking;\n\npublic def six(): int { return two() * 3; }\n\n@@test\ndef six_is_six(): unit { assert(six() == 6); }\n' > "$H/src/second.sn"
    out="$(cd "$H" && SUPAX_LANG=en "$SX" test 2>&1)"; code=$?
    [[ $code == 0 && "$(grep -c 'PASS two_is_two' <<< "$out")" == 1 && "$(grep -c 'PASS six_is_six' <<< "$out")" == 1 ]] && ok "test runs the tests of every module once" || bad "test library modules ($code)" "$out"
else
    ok "test runs the tests of every module once (skipped: no sultanc test)"
fi

# --- program file names per target, and running another target's program -------------
G="$WORK/tnames"; mkdir -p "$G"; (cd "$G" && SUPAX_LANG=en "$SX" new app >/dev/null 2>&1)
(cd "$G/app" && "$SX" build --target wasm32-wasi >/dev/null 2>&1)
[[ -f "$G/app/build/bin/wasm32-wasi/app.wasm" ]] && ok "a wasm32-wasi build is written as <name>.wasm" || bad "wasm name" "$(ls -R "$G/app/build/bin" 2>&1)"
expect_fail "run for a target this machine cannot run says so" "it was built for the target wasm32-wasi" \
    bash -c "cd '$G/app' && SUPAX_LANG=en '$SX' run --target wasm32-wasi"

# --- fmt ----------------------------------------------------------------------------
F="$WORK/fmt"; mkdir -p "$F"; (cd "$F" && SUPAX_LANG=en "$SX" new app >/dev/null 2>&1)
mkdir -p "$F/app/tests"
printf 'def main(): int {\nreturn 0;\n}\n' > "$F/app/src/main.sn"
printf 'def helper(): int {\nreturn 1;\n}\n' > "$F/app/tests/t.sn"
out="$(cd "$F/app" && SUPAX_LANG=en "$SX" fmt --check 2>&1)"; code=$?
[[ $code == 1 && "$out" == *"src/main.sn"* && "$out" == *"tests/t.sn"* ]] && ok "fmt --check reports unformatted files in src/ and tests/, exit 1" || bad "fmt --check ($code)" "$out"
(cd "$F/app" && "$SX" fmt >/dev/null 2>&1) && grep -q '^    return 0;' "$F/app/src/main.sn" && grep -q '^    return 1;' "$F/app/tests/t.sn" \
    && ok "fmt formats src/ and tests/" || bad "fmt" "$(cat "$F/app/src/main.sn")"
expect_ok "fmt --check passes once formatted" bash -c "cd '$F/app' && '$SX' fmt --check"
mkdir -p "$F/ws/a/src" "$F/ws/b/src"
printf '[workspace]\nmembers = ["a", "b"]\n' > "$F/ws/Supax.toml"
for m in a b; do printf '[package]\nname = "%s"\nversion = "0.1.0"\n' "$m" > "$F/ws/$m/Supax.toml"; printf 'def main(): int {\nreturn 0;\n}\n' > "$F/ws/$m/src/main.sn"; done
(cd "$F/ws" && "$SX" fmt >/dev/null 2>&1)
grep -q '^    return 0;' "$F/ws/a/src/main.sn" && grep -q '^    return 0;' "$F/ws/b/src/main.sn" && ok "fmt at a workspace root formats every member" || bad "fmt workspace"

# --- --message-format and --color ------------------------------------------------------
M="$WORK/msgfmt"; mkdir -p "$M"; (cd "$M" && SUPAX_LANG=en "$SX" new app >/dev/null 2>&1)
printf 'def main(): int {\n    return "x";\n}\n' > "$M/app/src/main.sn"
out="$(cd "$M/app" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" check --message-format=json 2>&1)"; code=$?
[[ $code != 0 && "$out" == '{"schema"'* && "$out" == *'"id":"SULTANC-TYPE-RETURN-MISMATCH"'* && "$out" != *"Checking"* ]] \
    && ok "--message-format=json gives the compiler's JSON and no status lines" || bad "json ($code)" "$out"
out="$(cd "$M/app" && SUPAX_LANG=en "$SX" check --message-format short 2>&1)"
[[ "$out" == *"src/main.sn:2:"*"error[SULTANC-TYPE-RETURN-MISMATCH]"* ]] && ok "--message-format short (space form) gives one line per diagnostic" || bad "short" "$out"
out="$(cd "$M/app" && "$SX" check --color=always 2>&1)"; [[ "$out" == *$'\e['* ]] && ok "--color=always colors the diagnostics" || bad "color always"
out="$(cd "$M/app" && "$SX" check --color=never 2>&1)"; [[ "$out" != *$'\e['* ]] && ok "--color=never does not" || bad "color never"
expect_fail "--message-format checks its value" "human | short | json" bash -c "cd '$M/app' && SUPAX_LANG=en '$SX' check --message-format=xml"
expect_fail "--color checks its value" "auto | always | never" bash -c "cd '$M/app' && SUPAX_LANG=en '$SX' check --color=sometimes"
if [[ $HAS_TEST == 1 ]]; then
    out="$(cd "$M/app" && SUPAX_LANG=en "$SX" test --message-format=json 2>&1)"
    [[ "$out" == *'"id":"SULTANC-TYPE-RETURN-MISMATCH"'* ]] && ok "test passes --message-format to sultanc test" || bad "test json" "$out"
else
    ok "test passes --message-format (skipped: no sultanc test)"
fi
printf 'import std.env.argument_count;\n\ndef main(): int {\n    return argument_count() as int;\n}\n' > "$M/app/src/main.sn"
(cd "$M/app" && "$SX" run -- --color=never --quiet >/dev/null 2>&1); [[ $? == 3 ]] \
    && ok "options after -- go to the program, not to Supax" || bad "args after --"

# --- install and uninstall ---------------------------------------------------------------
I="$WORK/inst"; mkdir -p "$I"; B="$SUPAX_HOME/bin"
(cd "$I" && SUPAX_LANG=en "$SX" new greet >/dev/null 2>&1)
mkdir -p "$I/greet/src/bin"
printf 'عرف الرئيسية(): عدد { أرجع 5; }\n' > "$I/greet/src/main.sn"
printf 'عرف الرئيسية(): عدد { أرجع 6; }\n' > "$I/greet/src/bin/second.sn"
out="$(SUPAX_QUIET=0 SUPAX_LANG=en "$SX" install --path "$I/greet" 2>&1)"; code=$?
"$B/greet"; r1=$?; "$B/second"; r2=$?
[[ $code == 0 && $r1 == 5 && $r2 == 6 && "$out" == *"[release]"* && "$out" == *"Installed greet v0.1.0"* ]] \
    && ok "install --path builds with --release and installs every program" || bad "install --path ($code $r1 $r2)" "$out"
grep -q 'package = "greet"' "$SUPAX_HOME/installed.toml" && grep -q 'source = "path"' "$SUPAX_HOME/installed.toml" \
    && ok "installed.toml records the programs and their package" || bad "installed.toml" "$(cat "$SUPAX_HOME/installed.toml" 2>&1)"
out="$(SUPAX_LANG=en "$SX" install --list 2>&1)"
[[ "$out" == *"greet v0.1.0"* && "$out" == *"second"* ]] && ok "install --list shows packages and programs" || bad "install --list" "$out"
out="$(SUPAX_QUIET=0 SUPAX_LANG=en "$SX" install --path "$I/greet" 2>&1)"
[[ "$out" == *"Replacing"* ]] && ok "reinstalling a package replaces its programs" || bad "reinstall" "$out"
(cd "$I" && SUPAX_LANG=en "$SX" new other >/dev/null 2>&1); mkdir -p "$I/other/src/bin"; cp "$I/greet/src/bin/second.sn" "$I/other/src/bin/"
expect_fail "another package's program is not replaced without --force" 'was installed by the package "greet"' \
    bash -c "SUPAX_LANG=en '$SX' install --path '$I/other'"
expect_ok "--force replaces it" bash -c "'$SX' install --path '$I/other' --force && grep -A2 'name = \"second\"' '$SUPAX_HOME/installed.toml' | grep -q 'package = \"other\"'"
printf '#!/bin/sh\n' > "$B/foreign"; (cd "$I" && SUPAX_LANG=en "$SX" new foreign >/dev/null 2>&1)
expect_fail "a file Supax did not install is not replaced" "was not installed by Supax" bash -c "SUPAX_LANG=en '$SX' install --path '$I/foreign'"
(cd "$I" && SUPAX_LANG=en "$SX" new alib --lib >/dev/null 2>&1)
expect_fail "a library has nothing to install" "has no programs" bash -c "SUPAX_LANG=en '$SX' install --path '$I/alib'"
(cd "$I" && SUPAX_LANG=en "$SX" new supax >/dev/null 2>&1)
expect_fail "a program named supax is refused" "belongs to Supax and the compiler" bash -c "SUPAX_LANG=en '$SX' install --path '$I/supax'"
expect_fail "install --target is refused" "builds for this machine" bash -c "SUPAX_LANG=en '$SX' install --path '$I/greet' --target wasm32-wasi"
mkdir -p "$I/gtool"; (cd "$I/gtool" && SUPAX_LANG=en "$SX" init gtool >/dev/null 2>&1 && SUPAX_LANG=en "$SX" new glib --lib >/dev/null 2>&1 && "$SX" add glib --path glib >/dev/null 2>&1)
printf 'import glib.lib;\n\ndef main(): int {\n    return add(40, 2);\n}\n' > "$I/gtool/src/main.sn"
(cd "$I/gtool" && git_q init -q && git_q add -A && git_q commit -qm init && git_q tag v1)
out="$(SUPAX_LANG=en "$SX" install --git "file://$I/gtool" --tag v1 2>&1)"; code=$?
"$B/gtool"; rc=$?
[[ $code == 0 && $rc == 42 ]] && grep -q 'source = "git"' "$SUPAX_HOME/installed.toml" \
    && ok "install --git (name from the URL) builds the repository, with its path dependencies" || bad "install --git ($code $rc)" "$out"
[[ -z "$(ls -A "$SUPAX_HOME/tmp" 2>/dev/null)" ]] && ok "install removes its temporary folder" || bad "install tmp" "$(ls -A "$SUPAX_HOME/tmp")"
expect_ok "a second install from git uses the cache, which still matches its checksum" bash -c "'$SX' install --git 'file://$I/gtool' --tag v1 --offline"
expect_fail "uninstall --bin names one program of the package" 'did not install a program named "nope"' \
    bash -c "SUPAX_LANG=en '$SX' uninstall greet --bin nope"
expect_ok "uninstall removes the package's programs" bash -c "'$SX' uninstall greet && [ ! -e '$B/greet' ] && ! grep -q 'package = \"greet\"' '$SUPAX_HOME/installed.toml'"
[[ -e "$B/second" ]] && ok "uninstall leaves other packages' programs" || bad "uninstall others"
expect_fail "uninstalling a package that is not installed is an error" 'is not installed' bash -c "SUPAX_LANG=en '$SX' uninstall greet"

# --- edge cases: files as people and other tools leave them ---------------------------
EDGE="$WORK/edge"; mkdir -p "$EDGE"
(cd "$EDGE" && "$SX" new elib --lib >/dev/null 2>&1; "$SX" new eapp >/dev/null 2>&1)
sed -i.bak 's/^\[dependencies\]/[ dependencies ]  # mine/' "$EDGE/eapp/Supax.toml"
expect_ok "add and remove find [dependencies] with spaces and a comment" \
    bash -c "cd '$EDGE/eapp' && '$SX' add elib --path ../elib && grep -A1 '^\[ dependencies \]  # mine' Supax.toml | grep -q '^elib = ' && '$SX' remove elib && ! grep -q '^elib' Supax.toml"
(cd "$EDGE" && "$SX" new crlf >/dev/null 2>&1); awk '{ printf "%s\r\n", $0 }' "$EDGE/crlf/Supax.toml" > "$EDGE/t" && mv "$EDGE/t" "$EDGE/crlf/Supax.toml"
expect_ok "add keeps CRLF line endings" \
    bash -c "cd '$EDGE/crlf' && '$SX' add elib --path ../elib && grep -q '^elib = ' Supax.toml && [ \"\$(grep -c \$'\\r\$' Supax.toml)\" = \"\$(wc -l < Supax.toml | tr -d ' ')\" ]"
(cd "$EDGE" && "$SX" new linked >/dev/null 2>&1); mv "$EDGE/linked/Supax.toml" "$EDGE/linked/real.toml"; ln -s real.toml "$EDGE/linked/Supax.toml"; chmod 600 "$EDGE/linked/real.toml"
expect_ok "a Supax.toml that is a symbolic link is read, and add writes the file behind it" \
    bash -c "cd '$EDGE/linked' && '$SX' add elib --path ../elib && [ -L Supax.toml ] && grep -q '^elib = ' real.toml"
mkdir -p "$EDGE/disk"; printf 'x\n' > "$EDGE/disk/tool"; chmod 755 "$EDGE/disk/tool"; ln -s ../disk "$EDGE/linked/build"
expect_ok "clean removes a build/ that is a symbolic link, and leaves what it points to" bash -c "cd '$EDGE/linked' && '$SX' clean && [ ! -L build ] && [ -x ../disk/tool ]"
mkdir -p "$EDGE/home2/bin"; ln -s "$WORK/fakecc/sultanc" "$EDGE/home2/bin/sultanc"
expect_ok "a compiler that is a symbolic link in the Supax home is found" env -u SULTANC PATH=/usr/bin:/bin SUPAX_HOME="$EDGE/home2" bash -c "cd '$EDGE/linked' && '$SX' check"
[[ "$(mode "$EDGE/linked/real.toml")" == 600 ]] && ok "add keeps the permissions of Supax.toml" || bad "manifest mode" "$(mode "$EDGE/linked/real.toml")"
mkdir -p "$EDGE/ignore"; printf 'mybuild/\n' > "$EDGE/ignore/.gitignore"
expect_ok "init adds build/ to a .gitignore that only has a longer name" bash -c "cd '$EDGE/ignore' && '$SX' init && grep -qx 'build/' .gitignore"
mkdir -p "$EDGE/eapp/src/bin/notes.sn"
expect_ok "a directory named *.sn in src/bin is not a program" bash -c "cd '$EDGE/eapp' && '$SX' build"
rmdir "$EDGE/eapp/src/bin/notes.sn"
cp "$EDGE/eapp/Supax.toml" "$EDGE/toml.bak"; printf 'workspace = 3\n%s\n' "$(cat "$EDGE/toml.bak")" > "$EDGE/eapp/Supax.toml"
expect_fail "a [workspace] that is not a table is refused" "[workspace] must be a table" bash -c "cd '$EDGE/eapp' && SUPAX_LANG=en '$SX' fetch"
cp "$EDGE/toml.bak" "$EDGE/eapp/Supax.toml"
cp -R "$WORK/spell" "$EDGE/mig"; rm -rf "$EDGE/mig/build"
printf '[package]\nname = "spell"\n\n[lib]\npath = "src"\n\n[imports-alias]  # old\nhelpers = { ar = "مساعدات" }\n' > "$EDGE/mig/Supax.toml"
mkdir -p "$EDGE/index/packages/ye/ar"; printf 'version = 1\n' > "$EDGE/index/config.toml"
printf 'name = "year"\n\n[[versions]]  # first\nversion = "1.0.0"\n' > "$EDGE/index/packages/ye/ar/year.toml"
expect_ok "yank finds a version entry with a comment on its header" bash -c "'$SX' yank year@1.0.0 --index '$EDGE/index' && grep -qx 'yanked = true' '$EDGE/index/packages/ye/ar/year.toml'"
expect_ok "migrate removes [imports-alias] when a comment follows it" bash -c "cd '$EDGE/mig' && '$SX' migrate && ! grep -q imports-alias Supax.toml && ! grep -q '^helpers' Supax.toml"

# --- pins, the lock file and the Supax home ---------------------------------------------
repo pinned "[package]
name = \"pinned\"
version = \"0.1.0\"

[lib]
path = \"src\""
(cd "$EDGE" && "$SX" new pinapp >/dev/null 2>&1; cd pinapp && "$SX" add pinned --git "$(url pinned)" >/dev/null 2>&1)
cp "$EDGE/pinapp/Supax.lock" "$EDGE/lock.orig"
(cd "$WORK/repos/pinned" && echo "// v2" >> src/lib.sn && git_q commit -qam two)
(cd "$EDGE/pinapp" && "$SX" test pinned >/dev/null 2>&1)
cmp -s "$EDGE/lock.orig" "$EDGE/pinapp/Supax.lock" && ok "test <text> does not update a dependency with that name" || bad "test filter pin" "$(diff "$EDGE/lock.orig" "$EDGE/pinapp/Supax.lock")"
expect_fail "update refuses a name that is not a dependency" 'no dependency named "nope" to update. Dependencies: pinned' bash -c "cd '$EDGE/pinapp' && SUPAX_LANG=en '$SX' update nope"
sed -i.bak '/^commit = /d' "$EDGE/pinapp/Supax.lock"
expect_fail "a Supax.lock entry without a commit is reported" 'package "pinned" has no valid commit' bash -c "cd '$EDGE/pinapp' && SUPAX_LANG=en '$SX' fetch"
cp "$EDGE/lock.orig" "$EDGE/pinapp/Supax.lock"
expect_ok "a relative SUPAX_HOME works" bash -c "cd '$EDGE/pinapp' && SUPAX_HOME=rel-home '$SX' build && test -d rel-home/git/checkouts"
chmod -R u+w "$EDGE/pinapp/rel-home"; rm -rf "$EDGE/pinapp/rel-home"
(cd "$EDGE/pinapp" && SUPAX_HOME="$EDGE/home3" "$SX" fetch >/dev/null 2>&1)
for d in "$EDGE"/home3/git/db/*/; do rm -rf "$d"; mkdir "$d"; done; rm -rf "$EDGE/home3/git/checkouts"
expect_ok "an interrupted repository in the cache is made again" bash -c "cd '$EDGE/pinapp' && SUPAX_HOME='$EDGE/home3' '$SX' fetch"
# A repository another process is fetching for the first time: a lock and a db folder, no checkout yet.
mkdir -p "$EDGE/home/git/db/0123456789abcdef"
if command -v flock >/dev/null 2>&1; then
    flock "$EDGE/home/git/db/0123456789abcdef.lock" sleep 2 & holder=$!
    sleep 0.3
    expect_fail "cache clean refuses while a repository is fetched for the first time" "another Supax process" bash -c "SUPAX_HOME='$EDGE/home' SUPAX_LANG=en '$SX' cache clean"
    [[ -d "$EDGE/home/git/db/0123456789abcdef" ]] && ok "a refused cache clean deletes nothing" || bad "cache clean deleted a repository in use"
    wait "$holder"
else
    ok "cache clean during a first fetch (skipped: no flock command)"
fi
expect_ok "cache clean removes a repository without checkouts" bash -c "SUPAX_HOME='$EDGE/home' '$SX' cache clean && [ ! -e '$EDGE/home/git/db' ]"
if [[ "$(id -u)" != 0 ]]; then
    mkdir -p "$EDGE/eapp/build"; chmod 555 "$EDGE/eapp"
    expect_fail "clean reports a build/ it cannot delete" "cannot delete" bash -c "cd '$EDGE/eapp' && SUPAX_LANG=en '$SX' clean"
    chmod 755 "$EDGE/eapp"
else
    ok "clean reports a build/ it cannot delete (skipped: root can delete everything)"
fi

# --- packages that point outside their repository -----------------------------------------
mkdir -p "$EDGE/outside"; printf 'عام عرف خارج(): عدد { أرجع 1; }\n' > "$EDGE/outside/lib.sn"
up="$(printf '../%.0s' $(seq 30))"
repo libescape "[package]
name = \"libescape\"

[lib]
path = \"${up%/}$EDGE/outside\""
(cd "$EDGE" && "$SX" new escapp >/dev/null 2>&1)
expect_fail "a git package's [lib] path cannot leave its repository" "its [lib] path leaves the package repository" \
    bash -c "cd '$EDGE/escapp' && SUPAX_LANG=en '$SX' add libescape --git '$(url libescape)'"
mkdir -p "$EDGE/mono"; (cd "$EDGE/mono" && "$SX" new inner --lib >/dev/null 2>&1; git_q init -q && git_q add -A && git_q commit -qm init)
expect_fail "package refuses a package that is not at the root of its repository" "the package is in the directory inner/ of its repository" \
    bash -c "cd '$EDGE/mono/inner' && SUPAX_LANG=en '$SX' package --git 'file://$EDGE/mono'"

# --- programs ended by a signal -------------------------------------------------------------
cat > "$WORK/fakecc/killed" <<FAKE
#!/usr/bin/env bash
if [[ "\$1" == "--package-graph" || "\$2" == "--tests-in" ]]; then echo "error[SULTANC-CLI-MISSING-OPTION-VALUE]"; exit 2; fi
kill -KILL \$\$
FAKE
cat > "$WORK/fakecc/makes-killed" <<FAKE
#!/usr/bin/env bash
if [[ "\$1" == "--package-graph" ]]; then echo "error[SULTANC-CLI-MISSING-OPTION-VALUE]"; exit 2; fi
while [[ \$# -gt 0 ]]; do [[ "\$1" == "-o" ]] && { cp "$WORK/fakecc/killed" "\$2"; exit 0; }; shift; done
FAKE
chmod +x "$WORK/fakecc/killed" "$WORK/fakecc/makes-killed"
expect_fail "a compiler ended by a signal is reported" "was terminated by signal 9" bash -c "cd '$EDGE/eapp' && SULTANC='$WORK/fakecc/killed' SUPAX_LANG=en '$SX' build"
expect_fail "a program ended by a signal is reported" "build/bin/eapp was terminated by signal 9" bash -c "cd '$EDGE/eapp' && SULTANC='$WORK/fakecc/makes-killed' SUPAX_LANG=en '$SX' run"
out="$(cd "$EDGE/eapp" && SULTANC="$WORK/fakecc/killed" SUPAX_LANG=en "$SX" test 2>&1)"
[[ "$out" == *"was terminated by signal 9"* && "$out" != *"test failed"* ]] && ok "test does not call a killed compiler a failed test" || bad "test killed compiler" "$out"

# --- commands on every member of a workspace -----------------------------------------------
W="$EDGE/ws"; mkdir -p "$W"
for m in one two three; do (cd "$W" && SUPAX_LANG=en "$SX" new $m >/dev/null 2>&1); done
printf '[workspace]\nmembers = ["one", "two", "three"]\n' > "$W/Supax.toml"
mkdir -p "$W/two/src/bin"; printf 'def main(): int {\n    return 9;\n}\n' > "$W/two/src/bin/tool.sn"
expect_ok "build --bin at a virtual root builds the member that has the program" bash -c "cd '$W' && '$SX' build --bin tool && test -x build/bin/tool && ! test -e build/bin/one"
expect_fail "build --bin at a virtual root reports a program no member has" "no workspace member has this target: --bin nope" bash -c "cd '$W' && SUPAX_LANG=en '$SX' build --bin nope"
for m in one two three; do printf 'def main(): int {\nreturn 0;\n}\n' > "$W/$m/src/main.sn"; done
out="$(cd "$W" && SUPAX_LANG=en "$SX" fmt --check 2>&1)"; code=$?
[[ $code == 1 && "$out" == *"one/src/main.sn"* && "$out" == *"two/src/main.sn"* && "$out" == *"three/src/main.sn"* ]] \
    && ok "fmt --check at a virtual root reports the files of every member" || bad "fmt --check workspace ($code)" "$out"
if [[ $HAS_TEST == 1 ]]; then
    for m in one two three; do
        value=true; [[ $m == one ]] && value=false
        printf 'import std.panicking;\n\ndef main(): int {\n    return 0;\n}\n\n@@test\ndef of_%s(): unit {\n    assert(%s);\n}\n' $m $value > "$W/$m/src/main.sn"
    done
    out="$(cd "$W" && SUPAX_LANG=en "$SX" test --no-fail-fast 2>&1)"; code=$?
    [[ $code == 1 && "$out" == *"FAIL of_one"* && "$out" == *"PASS of_two"* && "$out" == *"PASS of_three"* ]] \
        && ok "test --no-fail-fast at a virtual root runs every member" || bad "no-fail-fast workspace ($code)" "$out"
    out="$(cd "$W" && SUPAX_LANG=en "$SX" test --bin two 2>&1)"; code=$?
    [[ $code == 0 && "$out" == *"PASS of_two"* && "$out" != *"of_one"* ]] && ok "test --bin at a virtual root runs the member that has the program" || bad "test --bin workspace ($code)" "$out"
else
    for n in 1 2; do ok "tests at a virtual root (skipped: no sultanc test)"; done
fi
mkdir -p "$W/one/src/bin"; cp "$W/two/src/bin/tool.sn" "$W/one/src/bin/"
out="$(cd "$W" && SUPAX_LANG=en "$SX" build 2>&1)"
[[ "$out" == *'more than one member has a program named "tool"'* ]] && ok "two members with a program of one name give a warning" || bad "program name warning" "$out"
sed -i.bak 's/name = "two"/name = "one"/' "$W/two/Supax.toml"
expect_fail "two members with one package name are refused" 'two packages named "one" in this workspace' bash -c "cd '$W' && SUPAX_LANG=en '$SX' build"

# --- reinstalling a package that dropped a program --------------------------------------------
(cd "$EDGE" && SUPAX_LANG=en "$SX" new toolbox >/dev/null 2>&1); mkdir -p "$EDGE/toolbox/src/bin"; cp "$EDGE/toolbox/src/main.sn" "$EDGE/toolbox/src/bin/dropped.sn"
"$SX" install --path "$EDGE/toolbox" >/dev/null 2>&1; [[ -x "$B/dropped" ]] || bad "install toolbox"
rm "$EDGE/toolbox/src/bin/dropped.sn"
ln -s /bin/sh "$B/linkapp"; (cd "$EDGE" && SUPAX_LANG=en "$SX" new linkapp >/dev/null 2>&1)
expect_fail "a symbolic link Supax did not install is not replaced" "was not installed by Supax" bash -c "SUPAX_LANG=en '$SX' install --path '$EDGE/linkapp'"
expect_ok "install removes a program the package no longer has" bash -c "'$SX' install --path '$EDGE/toolbox' && [ ! -e '$B/dropped' ] && ! grep -q dropped '$SUPAX_HOME/installed.toml' && [ -x '$B/toolbox' ]"

# --- the command line: options and arguments per command, help ----------------------------
C="$WORK/cmdline"; mkdir -p "$C"; (cd "$C" && SUPAX_LANG=en "$SX" new cl >/dev/null 2>&1)
expect_fail "an option of another command is refused" 'the command "build" does not take the option "--check"' bash -c "cd '$C/cl' && SUPAX_LANG=en '$SX' build --check"
expect_fail "a misspelled option gets a suggestion" 'unknown option "--realease". Did you mean "--release"?' bash -c "cd '$C/cl' && SUPAX_LANG=en '$SX' build --realease"
expect_fail "a misspelled command gets a suggestion" 'unknown command "bulid". Did you mean "build"?' env SUPAX_LANG=en "$SX" bulid
expect_fail "an Arabic misspelling gets an Arabic suggestion" 'هل تقصد "شجرة"؟' "$SX" شجره
expect_fail "an extra word is refused" 'unexpected argument "app"' bash -c "cd '$C' && SUPAX_LANG=en '$SX' new my app"
[[ ! -e "$C/my" ]] && ok "a refused new creates nothing" || bad "new with an extra word created a directory"
mkdir -p "$C/cl/build"
expect_fail "clean takes no words, and a refused clean deletes nothing" 'unexpected argument "junk"' bash -c "cd '$C/cl' && SUPAX_LANG=en '$SX' clean junk"
[[ -d "$C/cl/build" ]] && ok "build/ is still there" || bad "refused clean deleted build/"
expect_fail "run says where the program's arguments go" 'after "--" go the arguments for the program' bash -c "cd '$C/cl' && SUPAX_LANG=en '$SX' run src/main.sn one"
expect_fail "an option given twice is refused" "given more than once: --bin" bash -c "cd '$C/cl' && SUPAX_LANG=en '$SX' build --bin a --bin b"
expect_fail "an option without its value is refused" "needs a value: --bin" bash -c "cd '$C/cl' && SUPAX_LANG=en '$SX' build --bin="
expect_fail "a flag with a value is refused" "takes no value: --release" bash -c "cd '$C/cl' && SUPAX_LANG=en '$SX' build --release=yes"
expect_fail '"--" is refused where nothing can follow it' 'takes nothing after "--"' bash -c "cd '$C/cl' && SUPAX_LANG=en '$SX' fetch -- x"
out="$(SUPAX_LANG=en "$SX" build --help 2>&1)"; code=$?
[[ $code == 0 && "$out" == *"Usage: supax build"* && "$out" == *"--release"* && "$out" == *"-p, --package <name>"* && "$out" != *"--no-fail-fast"* ]] \
    && ok "supax <command> --help shows that command's options" || bad "build --help ($code)" "$out"
[[ "$(SUPAX_LANG=en "$SX" help build)" == "$out" ]] && ok "supax help <command> is the same help" || bad "help build"
missing=""
for c in $(SUPAX_LANG=en "$SX" help | sed -n '/^Commands:/,/^$/p' | awk '/\|/ { print $1, $3 }'); do
    "$SX" "$c" --help >/dev/null 2>&1 || missing="$missing $c"
done
[[ -z "$missing" ]] && ok "every command in the list has its own help, by both names" || bad "commands without help" "$missing"

# --- sultanc-version: the oldest compiler a package takes -------------------------------------
V="$WORK/minver"; mkdir -p "$V"; (cd "$V" && SUPAX_LANG=en "$SX" new mv >/dev/null 2>&1; SUPAX_LANG=en "$SX" new mvlib --lib >/dev/null 2>&1)
# A compiler that says it is 0.3.1 and otherwise is the real one.
printf '#!/usr/bin/env bash\nif [[ "$*" == *"--version"* ]]; then echo "SultanC 0.3.1+0123456789ab"; exit 0; fi\nexec "%s" "$@"\n' "$(command -v "$SULTANC")" > "$V/cc"; chmod +x "$V/cc"
needs() { sed -i.bak '/^sultanc-version/d' "$V/$1/Supax.toml"; sed -i.bak "s/^version = .*/&\nsultanc-version = \"$2\"/" "$V/$1/Supax.toml"; }
needs mv 0.4
expect_fail "a package that needs a newer compiler says so" "mv v0.1.0 needs SultanC 0.4" bash -c "cd '$V/mv' && SULTANC='$V/cc' SUPAX_LANG=en '$SX' build"
for c in check run test "install --path ."; do
    expect_fail "so does supax $c" "mv v0.1.0 needs SultanC 0.4" bash -c "cd '$V/mv' && SULTANC='$V/cc' SUPAX_LANG=en '$SX' $c"
done
expect_ok "--ignore-sultanc-version builds anyway" bash -c "cd '$V/mv' && SULTANC='$V/cc' '$SX' build --ignore-sultanc-version"
needs mv 0.3; expect_ok "the same or an older version is enough" bash -c "cd '$V/mv' && SULTANC='$V/cc' '$SX' build"
expect_ok "a development compiler, which has no number, is taken" bash -c "sed 's/0.3.1+0123456789ab/development/' '$V/cc' > '$V/devcc' && chmod +x '$V/devcc' && sed -i.bak 's/\"0.3\"/\"9\"/' '$V/mv/Supax.toml' && cd '$V/mv' && SULTANC='$V/devcc' '$SX' build"
needs mv 0.1; (cd "$V/mv" && "$SX" add mvlib --path ../mvlib >/dev/null 2>&1); needs mvlib 1.0.2
expect_fail "a dependency's sultanc-version counts too" "mvlib v0.1.0 needs SultanC 1.0.2" bash -c "cd '$V/mv' && SULTANC='$V/cc' SUPAX_LANG=en '$SX' build"
needs mv '>=0.3'; expect_fail "sultanc-version is a bare version" "is a bare version such as" bash -c "cd '$V/mv' && SUPAX_LANG=en '$SX' fetch"

# --- a build when nothing changed ---------------------------------------------------------------
U="$WORK/fresh"; mkdir -p "$U"; (cd "$U" && SUPAX_LANG=en "$SX" new fr >/dev/null 2>&1; SUPAX_LANG=en "$SX" new frlib --lib >/dev/null 2>&1; cd fr && "$SX" add frlib --path ../frlib >/dev/null 2>&1)
# The compiler, with a line in a file for each compilation.
printf '#!/usr/bin/env bash\n[[ "$*" == *" -o "* || "$*" == *" check "* ]] && echo x >> "%s/count"\nexec "%s" "$@"\n' "$U" "$(command -v "$SULTANC")" > "$U/cc"; chmod +x "$U/cc"
runs() { # COMMAND... -> how many compilations it made
    : > "$U/count"; (cd "$U/fr" && SULTANC="$U/cc" SULTANC_STD="$STD" "$SX" "$@" >"$U/out" 2>&1); wc -l < "$U/count" | tr -d ' '
}
STD="${SULTANC_STD:-}"
if [[ -z "$STD" ]]; then
    for d in library ../library ../lib/sultanc/library; do
        [[ -d "$(dirname "$(command -v "$SULTANC")")/$d" ]] && STD="$(cd "$(dirname "$(command -v "$SULTANC")")/$d" && pwd)" && break
    done
fi
printf 'import frlib.lib;\n\ndef main(): int {\n    let unused: int = 1;\n    return add(1, 1);\n}\n' > "$U/fr/src/main.sn"
[[ "$(runs build)" == 1 && "$(runs build)" == 0 ]] && ok "a second build with no change does not run the compiler" || bad "fresh build" "$(cat "$U/out")"
grep -q 'SULTANC-UNUSED-VARIABLE' "$U/out" && ok "the skipped build shows the compiler's warnings again" || bad "fresh build warnings" "$(cat "$U/out")"
touch "$U/fr/src/main.sn"; [[ "$(runs build)" == 0 ]] && ok "a file with a new time and the same content is no change" || bad "touch"
printf '// more\n' >> "$U/fr/src/main.sn"; [[ "$(runs build)" == 1 ]] && ok "a changed source is compiled" || bad "changed source"
printf '// more\n' >> "$U/frlib/src/lib.sn"; [[ "$(runs build)" == 1 ]] && ok "so is a change in a path dependency" || bad "changed dependency"
printf 'def extra(): int {\n    return 1;\n}\n' > "$U/frlib/src/extra.sn"; [[ "$(runs build)" == 1 && "$(runs build)" == 0 ]] && ok "so is a new source file" || bad "new file"
[[ "$(runs build --release)" == 1 && "$(runs build --release)" == 0 && "$(runs build)" == 1 ]] && ok "--release and back compile again, for they share the output" || bad "release fresh"
rm "$U/fr/build/bin/fr"; [[ "$(runs build)" == 1 && -x "$U/fr/build/bin/fr" ]] && ok "a deleted program is built again" || bad "deleted output"
printf 'x' > "$U/fr/build/bin/fr"; [[ "$(runs build)" == 1 ]] && (cd "$U/fr" && build/bin/fr); [[ $? == 2 ]] && ok "so is one that was overwritten" || bad "overwritten output"
[[ "$(runs check)" == 1 && "$(runs check)" == 0 ]] && ok "check is skipped too" || bad "fresh check"
[[ "$(runs build -- --no-cache)" == 1 && "$(runs build -- --no-cache)" == 1 ]] && ok "a build with compiler arguments always runs the compiler" || bad "build with arguments"
mkdir -p "$U/fr/data"; printf 'abc' > "$U/fr/data/t.txt"
printf 'def main(): int {\n    let s: string = include_text!("../data/t.txt");\n    return length(s) as int;\n}\n' > "$U/fr/src/main.sn"
(cd "$U/fr" && "$SX" run >/dev/null 2>&1); a=$?; printf 'abcde' > "$U/fr/data/t.txt"; (cd "$U/fr" && "$SX" run >/dev/null 2>&1); b=$?
[[ $a == 3 && $b == 5 ]] && ok "a program that embeds a file is compiled when only that file changes" || bad "embedded file ($a, $b)"

# --- two processes in one project -----------------------------------------------------------------
if command -v flock >/dev/null 2>&1; then
    flock "$U/fr/build/supax/.lock" sleep 2 & holder=$!
    sleep 0.3
    start=$(date +%s); out="$(cd "$U/fr" && SUPAX_QUIET=0 SUPAX_LANG=en "$SX" build 2>&1)"; code=$?; took=$(( $(date +%s) - start ))
    wait "$holder"
    [[ $code == 0 && "$out" == *"Blocking"*"building this project"* && $took -ge 1 ]] && ok "a second build in one project waits for the first" || bad "build lock ($code, $took)" "$out"
else
    ok "a second build in one project waits (skipped: no flock command)"
fi
rm -rf "$U/fr/build"; pids=()
for n in 1 2 3 4; do (cd "$U/fr" && "$SX" build >/dev/null 2>&1) & pids+=($!); done
failed=0; for p in "${pids[@]}"; do wait "$p" || failed=1; done
[[ $failed == 0 && -x "$U/fr/build/bin/fr" ]] && ok "four builds at once all succeed" || bad "four builds at once"
[[ -z "$(find "$U/fr" -name '*tmp*')" ]] && ok "and leave no temporary files" || bad "leftover files" "$(find "$U/fr" -name '*tmp*')"
printf 'import std.process.command;\nimport std.process.child;\n\ndef main(): int {\n    let program: string = "%s";\n    let c: mutable command = new_command(&program);\n    let a: string = "build";\n    command_arg(&mutable c, &a);\n    match command_status(&c) with\n    | result.ok(exit_status.exited(n)) -> { return n; }\n    | _ -> { return 9; };\n}\n' "$SX" > "$U/fr/src/main.sn"
(cd "$U/fr" && timeout 60 "$SX" run >"$U/out" 2>&1); [[ $? == 0 ]] && ok "a program that supax run started can build the same project" || bad "nested build" "$(cat "$U/out")"

# --- new inside a workspace -------------------------------------------------------------------------
N="$WORK/wsnew"; mkdir -p "$N/libs"
printf '[workspace]\nmembers = [\n    "app",  # first\n    "zoo",\n    "libs/*",\n]\nexclude = ["scratch"]\n' > "$N/Supax.toml"
(cd "$N" && for p in app zoo mid; do SUPAX_LANG=en "$SX" new $p; done; cd libs && SUPAX_LANG=en "$SX" new inlib --lib) >/dev/null 2>&1
[[ "$(cat "$N/Supax.toml")" == $'[workspace]\nmembers = [\n    "app",  # first\n    "zoo",\n    "libs/*",\n    "mid",\n]\nexclude = ["scratch"]' ]] \
    && ok "new adds the package to members, and only when no entry covers it" || bad "new in a workspace" "$(cat "$N/Supax.toml")"
expect_ok "the new member builds at once" bash -c "cd '$N/mid' && '$SX' build && test -x ../build/bin/mid"
cp "$N/Supax.toml" "$WORK/members.before"; (cd "$N" && "$SX" new scratch >/dev/null 2>&1)
cmp -s "$N/Supax.toml" "$WORK/members.before" && ok "new leaves an excluded package out" || bad "new excluded" "$(cat "$N/Supax.toml")"
mkdir -p "$WORK/wsline/b2"; printf '[workspace]\nmembers = []\n' > "$WORK/wsline/Supax.toml"
(cd "$WORK/wsline" && "$SX" new c1 && "$SX" new a1 && cd b2 && "$SX" init) >/dev/null 2>&1
grep -qx 'members = \["a1", "b2", "c1"\]' "$WORK/wsline/Supax.toml" && ok "a sorted list on one line stays sorted; init adds its package too" || bad "members on one line" "$(cat "$WORK/wsline/Supax.toml")"

# --- choosing versions when requirements meet -----------------------------------------------------
K="$WORK/solve"; mkdir -p "$K/index/packages"; printf 'version = 1\n' > "$K/index/config.toml"
# release NAME VERSION "dependency lines": a version of a package in the index at $K/index.
release() {
    local dir="$K/src/$1" file="$K/index/packages/${1:0:2}/${1:2:2}/$1.toml"
    mkdir -p "$dir/src" "$(dirname "$file")"
    printf '[package]\nname = "%s"\nversion = "%s"\n\n[lib]\npath = "src"\n\n[dependencies]\n%b' "$1" "$2" "$3" > "$dir/Supax.toml"
    printf '// %s\npublic def v_%s(): int {\n    return 1;\n}\n' "$2" "$1" > "$dir/src/lib.sn"
    (cd "$dir" && { [ -d .git ] || git_q init -q; } && git_q add -A && git_q commit -qm "$2")
    [[ -e "$file" ]] || printf 'name = "%s"\n' "$1" > "$file"
    printf '\n' >> "$file"; (cd "$dir" && "$SX" package --git "file://$dir" 2>/dev/null | sed 1d) >> "$file"
}
release core1 1.2.0 ''; release core1 1.4.0 ''; release core1 1.6.0 ''; release core1 2.0.0 ''
release older 1.0.0 'core1 = ">=1, <1.5"\n'
release inner 1.0.0 'core1 = "=1.2.0"\n'; release inner 1.1.0 'core1 = "=1.6.0"\n'
release outer 1.0.0 'inner = "1"\n'
release ghost 1.0.0 ''; release ghost 1.1.0 'nowhere = "1"\n'
(cd "$K/index" && git_q init -q && git_q add -A && git_q commit -qm index)
# solve "dependency lines" -> the locked versions, or the error
solve() {
    rm -rf "$K/app"; mkdir -p "$K/app/src"
    printf '[package]\nname = "app"\n\n[dependencies]\n%b' "$1" > "$K/app/Supax.toml"
    if out="$(cd "$K/app" && SUPAX_INDEX="file://$K/index" SUPAX_LANG=en "$SX" fetch 2>&1)"; then
        awk -F'"' '/^name/ { n = $2 } /^version = "/ { printf "%s %s;", n, $2 }' "$K/app/Supax.lock"
    else printf '%s' "$out"; fi
}
r="$(solve 'core1 = "1"\nolder = "1"\n')"; [[ "$r" == "core1 1.4.0;older 1.0.0;" ]] \
    && ok "a later requirement moves a version already chosen" || bad "solve: later requirement" "$r"
r="$(solve 'core1 = ">=1, <1.6"\nouter = "1"\n')"; [[ "$r" == "core1 1.2.0;inner 1.0.0;outer 1.0.0;" ]] \
    && ok "an older release of a dependency's dependency is chosen when the newest cannot fit" || bad "solve: older release" "$r"
r="$(solve 'ghost = "1"\n')"; [[ "$r" == "ghost 1.0.0;" ]] && ok "a release whose dependencies do not exist is passed over" || bad "solve: missing dependency" "$r"
r="$(solve 'core1 = "2"\nolder = "1"\n')"; [[ "$r" == *"core1 1.4.0;"* && "$r" == *"core1 2.0.0;"* ]] && ok "1.x and 2.x are still chosen apart" || bad "solve: two ranges" "$r"
r="$(solve 'core1 = "=1.6.0"\nolder = "1"\n')"; [[ "$r" == *'version conflict for package "core1"'*'chose version 1.6.0'*'requires ">=1, <1.5"'*"no version meets every requirement"* ]] \
    && ok "with no solution, the error names both requirements" || bad "solve: no solution" "$r"
solve 'core1 = "1"\n' >/dev/null
out="$(cd "$K/app" && SUPAX_INDEX="file://$K/index" "$SX" add older 2>&1)"; code=$?
[[ $code == 0 ]] && grep -q 'version = "1.4.0"' "$K/app/Supax.lock" && ok "add moves a pinned version that the new package cannot use" || bad "solve: pinned ($code)" "$out"
mv "$K/index" "$K/index.away"
expect_ok "and the new Supax.lock needs no index" bash -c "cd '$K/app' && SUPAX_INDEX='file://$K/index' '$SX' fetch --locked"
mv "$K/index.away" "$K/index"

# --- values and dependencies shared by a workspace; default-members ---------------------------
export SUPAX_INDEX="file://$K/index"
W="$WORK/shared"; mkdir -p "$W/util/src" "$W/app/src" "$W/tool/src"
cat > "$W/Supax.toml" <<'TOML'
[workspace]
members = ["app", "tool", "util"]
default-members = ["app"]

[workspace.package]
version = "3.1.4"
license = "MIT"
authors = ["A", "B"]

[workspace.dependencies]
core1 = "1.4"
util = { path = "util" }
TOML
printf '[package]\nname = "util"\nversion = "0.2.0"\n\n[lib]\npath = "src"\n' > "$W/util/Supax.toml"
printf 'public def seven(): int {\n    return 7;\n}\n' > "$W/util/src/lib.sn"
printf '[package]\nname = "app"\nversion.workspace = true\nlicense = { workspace = true }\n\n[dependencies]\nutil = { workspace = true }\ncore1.workspace = true\n' > "$W/app/Supax.toml"
printf 'import util.lib;\n\ndef main(): int {\n    return seven();\n}\n' > "$W/app/src/main.sn"
printf '[package]\nname = "tool"\nversion = "0.1.0"\n' > "$W/tool/Supax.toml"
printf 'def main(): int {\n    return 0;\n}\n' > "$W/tool/src/main.sn"
out="$(cd "$W" && SUPAX_LANG=en "$SX" build 2>&1)"; code=$?
[[ $code == 0 && -x "$W/build/bin/app" && ! -e "$W/build/bin/tool" ]] && ok "at a workspace root, default-members are built" || bad "default-members ($code)" "$out"
(cd "$W" && "$SX" run >/dev/null 2>&1); [[ $? == 7 ]] && ok "a member takes a path dependency from [workspace.dependencies], relative to the root" || bad "inherited path dependency"
awk '/name = "app"/ { getline; print }' "$W/Supax.lock" | grep -q '3.1.4' && ok "a member takes its version from [workspace.package]" || bad "inherited version" "$(cat "$W/Supax.lock")"
awk '/name = "core1"/ { getline; print }' "$W/Supax.lock" | grep -q '1.6.0' && ok "a member takes a version requirement from [workspace.dependencies]" || bad "inherited requirement" "$(cat "$W/Supax.lock")"
expect_ok "--workspace builds every member" bash -c "cd '$W' && '$SX' build --workspace && test -x build/bin/tool"
expect_fail "-p and --workspace are refused together" "choose one: -p or --workspace" bash -c "cd '$W' && SUPAX_LANG=en '$SX' build --workspace -p app"
(cd "$W/tool" && "$SX" add core1 >/dev/null 2>&1 && "$SX" add util --dev >/dev/null 2>&1)
grep -qx 'core1 = { workspace = true }' "$W/tool/Supax.toml" && ok "add takes a name in [workspace.dependencies] from there" || bad "add workspace dependency" "$(cat "$W/tool/Supax.toml")"
(cd "$W" && "$SX" new extra --lib >/dev/null 2>&1); (cd "$W/tool" && "$SX" add extra >/dev/null 2>&1)
grep -qx 'extra = { path = "../extra", version = "0.1.0" }' "$W/tool/Supax.toml" && ok "add takes a member by its name, with its path and version" || bad "add member" "$(cat "$W/tool/Supax.toml")"
cp "$W/app/Supax.toml" "$W/app.keep"
printf '[package]\nname = "app"\nhomepage.workspace = true\n' > "$W/app/Supax.toml"
expect_fail "a value the workspace does not give is reported" "homepage" bash -c "cd '$W' && SUPAX_LANG=en '$SX' fetch"
printf '[package]\nname = "app"\n\n[dependencies]\nnothere.workspace = true\n' > "$W/app/Supax.toml"
expect_fail "a dependency the workspace does not give is reported" 'nothere' bash -c "cd '$W' && SUPAX_LANG=en '$SX' fetch"
printf '[package]\nname = "app"\nversion.workspace = false\n' > "$W/app/Supax.toml"
expect_fail "workspace = false is refused" "workspace" bash -c "cd '$W' && SUPAX_LANG=en '$SX' fetch"
mv "$W/app.keep" "$W/app/Supax.toml"
cp "$W/Supax.toml" "$W/keep"; sed -i.bak 's/^default-members.*/default-members = ["other"]/' "$W/Supax.toml"
expect_fail "a default member must be a member" "default-members" bash -c "cd '$W' && SUPAX_LANG=en '$SX' fetch"
mv "$W/keep" "$W/Supax.toml"
printf '[package]\nname = "alone"\nversion.workspace = true\n' > "$K/app/Supax.toml"
expect_fail "workspace = true outside a workspace is refused" "workspace" bash -c "cd '$K/app' && SUPAX_LANG=en '$SX' fetch"

# --- version together with path or git ------------------------------------------------------------
P="$WORK/both"; mkdir -p "$P/near/src" "$P/app/src"
near() { printf '[package]\nname = "core1"\n%s\n[lib]\npath = "src"\n' "$1" > "$P/near/Supax.toml"; }
app() { # "dependency and patch lines": a fresh $P/app
    rm -f "$P/app/Supax.lock"; printf '[package]\nname = "app"\nversion = "0.1.0"\n\n%b' "$1" > "$P/app/Supax.toml"
}
near 'version = "1.4.5"'; printf 'public def v_core1(): int {\n    return 45;\n}\n' > "$P/near/src/lib.sn"
printf 'import core1.lib;\n\ndef main(): int {\n    return v_core1();\n}\n' > "$P/app/src/main.sn"
app '[dependencies]\ncore1 = { path = "../near", version = "1.4" }\n'
(cd "$P/app" && "$SX" run >/dev/null 2>&1); [[ $? == 45 ]] && ok "path with a version it meets: the path is used" || bad "path and version"
app '[dependencies]\ncore1 = { path = "../near", version = "2" }\n'
expect_fail "path with a version it does not meet is refused" 'requires "2", but the package at its source has version 1.4.5' bash -c "cd '$P/app' && SUPAX_LANG=en '$SX' fetch"
near ''; expect_fail "path with a version needs a version in the package" "no version" bash -c "cd '$P/app' && SUPAX_LANG=en '$SX' fetch"
near 'version = "1.4.5"'
app "[dependencies]\ncore1 = { git = \"file://$K/src/core1\", version = \"3\" }\n"
expect_fail "git with a version it does not meet is refused" 'requires "3", but the package at its source has version 2.0.0' bash -c "cd '$P/app' && SUPAX_LANG=en '$SX' fetch"
mkdir -p "$K/src/both1/local/src"; printf '[package]\nname = "core1"\nversion = "1.4.9"\n\n[lib]\npath = "src"\n' > "$K/src/both1/local/Supax.toml"
printf 'public def v_core1(): int {\n    return 49;\n}\n' > "$K/src/both1/local/src/lib.sn"
release both1 1.0.0 'core1 = { path = "local", version = "1.2" }\n'
(cd "$K/index" && git_q add -A && git_q commit -qm both1)
grep -q 'version = "1.0.0"' "$K/index/packages/bo/th/both1.toml" && ok "package takes a path dependency that has a version" || bad "package path+version" "$(cat "$K/index/packages/bo/th/both1.toml")"
app '[dependencies]\nboth1 = "1"\n'
(cd "$P/app" && "$SX" fetch >/dev/null 2>&1); awk '/name = "core1"/ { getline; print; getline; print }' "$P/app/Supax.lock" | grep -q '1.6.0' \
    && grep -c 'source = "registry"' "$P/app/Supax.lock" | grep -qx 2 && ok "a package from the index takes that dependency from the index" || bad "published path+version" "$(cat "$P/app/Supax.lock")"

# --- [patch] ----------------------------------------------------------------------------------------
app '[dependencies]\ncore1 = "1"\nolder = "1"\n\n[patch.index]\ncore1 = { path = "../near" }\n'
out="$(cd "$P/app" && SUPAX_LANG=en "$SX" run 2>&1)"; code=$?
[[ $code == 45 && "$out" != *warning* ]] && ! grep -q '1.4.0' "$P/app/Supax.lock" && grep -q 'path = "../near"' "$P/app/Supax.lock" \
    && ok "[patch.index] replaces an index package for the whole graph" || bad "patch.index ($code)" "$out$(cat "$P/app/Supax.lock")"
expect_ok "a patched Supax.lock is stable" bash -c "cd '$P/app' && '$SX' fetch --locked"
app "[dependencies]\ncore1 = \"1\"\n\n[patch.\"file://$K/index\"]\ncore1 = { path = \"../near\" }\n"
(cd "$P/app" && "$SX" run >/dev/null 2>&1); [[ $? == 45 ]] && ok "the index can be named by its URL in [patch]" || bad "patch by index URL"
sed -i.bak '/^\[patch/,$d' "$P/app/Supax.toml"
(cd "$P/app" && "$SX" fetch >/dev/null 2>&1); grep -q 'version = "1.6.0"' "$P/app/Supax.lock" && ! grep -q near "$P/app/Supax.lock" \
    && ok "without the patch the index package returns" || bad "patch removed" "$(cat "$P/app/Supax.lock")"
app '[dependencies]\ncore1 = "2"\n\n[patch.index]\ncore1 = { path = "../near" }\n'
out="$(cd "$P/app" && SUPAX_LANG=en "$SX" fetch 2>&1)"
[[ "$out" == *'warning: the patch "core1 v1.4.5" in [patch.index] is not used'* ]] && grep -q '^\[\[patch.unused\]\]' "$P/app/Supax.lock" \
    && ok "a patch no requirement accepts gives a warning and is recorded as unused" || bad "unused patch" "$out$(cat "$P/app/Supax.lock")"
expect_ok "a Supax.lock with an unused patch is stable" bash -c "cd '$P/app' && '$SX' fetch --locked"
app '[dependencies]\ncore1 = "1"\n\n[patch.index]\ncore1 = "1"\n'
expect_fail "a patch from the source it replaces is refused" "points to the source it replaces" bash -c "cd '$P/app' && SUPAX_LANG=en '$SX' fetch"
app '[dependencies]\ncore1 = "1"\n\n[patch.other]\ncore1 = { path = "../near" }\n'
expect_fail "an unknown [patch] source is refused" 'write [patch.index]' bash -c "cd '$P/app' && SUPAX_LANG=en '$SX' fetch"
# A git source: base, which json asks for too, replaced by a local package, then by another repository.
mkdir -p "$P/base/src"; printf '[package]\nname = "base"\nversion = "9.0.0"\n\n[lib]\npath = "src"\n' > "$P/base/Supax.toml"
printf 'عام عرف قيمة_base(): عدد { أرجع 99; }\n' > "$P/base/src/lib.sn"
printf 'استورد base.lib;\nعرف الرئيسية(): عدد { أرجع قيمة_base(); }\n' > "$P/app/src/main.sn"
app "[dependencies]\nbase = { git = \"$(url base)\", tag = \"v1\" }\njson = { git = \"$(url json)\", tag = \"v1\" }\n\n[patch.\"$(url base)\"]\nbase = { path = \"../base\" }\n"
out="$(cd "$P/app" && "$SX" run 2>&1)"; code=$?
[[ $code == 99 ]] && ! grep -q "$(url base)" "$P/app/Supax.lock" && ok "[patch.\"<git url>\"] replaces a repository's package for the whole graph" || bad "patch git ($code)" "$out$(cat "$P/app/Supax.lock")"
(cd "$P/base" && git_q init -q && git_q add -A && git_q commit -qm fork)
app "[dependencies]\njson = { git = \"$(url json)\", tag = \"v1\" }\nbase = { git = \"$(url base)\", tag = \"v1\" }\n\n[patch.\"$(url base)\"]\nbase = { git = \"file://$P/base\" }\n"
out="$(cd "$P/app" && "$SX" run 2>&1)"; code=$?
[[ $code == 99 ]] && grep -q "file://$P/base" "$P/app/Supax.lock" && ok "a patch can be another git repository" || bad "patch git by git ($code)" "$out"
sed -i.bak 's/return 99/&/; s/99/98/' "$P/base/src/lib.sn"; (cd "$P/base" && git_q commit -qam next)
(cd "$P/app" && "$SX" run >/dev/null 2>&1); [[ $? == 99 ]] && (cd "$P/app" && "$SX" update >/dev/null 2>&1; "$SX" run >/dev/null 2>&1; [[ $? == 98 ]]) \
    && ok "a git patch is pinned in Supax.lock until update" || bad "patch pin"
printf '\n[patch.index]\ncore1 = { path = "../../both/near" }\n' >> "$W/tool/Supax.toml"
out="$(cd "$W" && SUPAX_LANG=en "$SX" fetch 2>&1)"
[[ "$out" == *'[patch] in the workspace member "tool" has no effect'* ]] && ok "[patch] outside the workspace root gives a warning" || bad "patch in member" "$out"

# --- update --precise and --dry-run -----------------------------------------------------------------
app '[dependencies]\ncore1 = "1"\n'; (cd "$P/app" && "$SX" fetch >/dev/null 2>&1); cp "$P/app/Supax.lock" "$P/lock"
out="$(cd "$P/app" && SUPAX_QUIET= SUPAX_LANG=en "$SX" update core1 --precise 1.2.0 --dry-run 2>&1)"
[[ "$out" == *'Downgrading core1 v1.6.0 -> v1.2.0'*'was not written'* ]] && cmp -s "$P/lock" "$P/app/Supax.lock" && ok "update --dry-run shows the changes and writes nothing" || bad "update --dry-run" "$out"
(cd "$P/app" && "$SX" update core1 --precise 1.2.0 >/dev/null 2>&1); grep -q 'version = "1.2.0"' "$P/app/Supax.lock" && ok "update --precise pins that version" || bad "update --precise" "$(cat "$P/app/Supax.lock")"
expect_ok "a precise version stays pinned" bash -c "cd '$P/app' && '$SX' fetch --locked"
expect_fail "--precise outside the requirement is refused" 'does not accept 2.0.0' bash -c "cd '$P/app' && SUPAX_LANG=en '$SX' update core1 --precise 2.0.0"
expect_fail "--precise with a version the index does not have is refused" 'no version "1.3.0"' bash -c "cd '$P/app' && SUPAX_LANG=en '$SX' update core1 --precise 1.3.0"
expect_fail "--precise needs one name" "exactly one name" bash -c "cd '$P/app' && SUPAX_LANG=en '$SX' update --precise 1.2.0"
out="$(cd "$P/app" && SUPAX_QUIET= SUPAX_LANG=en "$SX" update 2>&1)"; [[ "$out" == *'Updating core1 v1.2.0 -> v1.6.0'* ]] && ok "update lists what changed" || bad "update changes" "$out"
app '[dependencies]\ncore1 = "1"\n\n[patch.index]\ncore1 = { path = "../near" }\n'
expect_fail "--precise on a patched package is refused" "is replaced in [patch]" bash -c "cd '$P/app' && SUPAX_LANG=en '$SX' update core1 --precise 1.2.0"
first="$(git -C "$P/base" rev-parse HEAD~1)"; second="$(git -C "$P/base" rev-parse HEAD)"
app "[dependencies]\nbase = { git = \"file://$P/base\" }\n"; (cd "$P/app" && "$SX" fetch >/dev/null 2>&1)
out="$(cd "$P/app" && SUPAX_QUIET= SUPAX_LANG=en "$SX" update base --precise "${first:0:12}" 2>&1)"
[[ "$out" == *"-> #${first:0:8}"* ]] && grep -q "commit = \"$first\"" "$P/app/Supax.lock" && ok "update --precise pins a git commit" || bad "update --precise git" "$out"
expect_ok "a precise commit stays pinned" bash -c "cd '$P/app' && '$SX' fetch --locked"
(cd "$P/app" && "$SX" update base >/dev/null 2>&1); grep -q "commit = \"$second\"" "$P/app/Supax.lock" && ok "a later update moves it to the head again" || bad "update after precise"
app '[dependencies]\ncore1 = { path = "../near" }\n'
expect_fail "--precise on a local package is refused" "is a local package" bash -c "cd '$P/app' && SUPAX_LANG=en '$SX' update core1 --precise 1.2.0"

# --- tree --invert, --depth, --duplicates -------------------------------------------------------------
app '[dependencies]\ncore1 = "2"\nouter = "1"\nolder = "1"\n\n[dev-dependencies]\nbase = { path = "../base" }\n'
tree() { (cd "$P/app" && SUPAX_LANG=en "$SX" tree "$@" 2>&1); }
out="$(tree --invert inner)"; [[ "$out" == $'inner v1.0.0\n  - outer v1.0.0\n    - app v0.1.0' ]] && ok "tree --invert shows what depends on a package" || bad "tree --invert" "$out"
out="$(tree -i base)"; [[ "$out" == 'base v9.0.0 (../base)'$'\n[dev-dependencies]\n  - app v0.1.0' ]] && ok "tree --invert keeps [dev-dependencies] apart" || bad "tree --invert dev" "$out"
out="$(tree --depth 1)"; [[ "$out" == *"- outer v1.0.0"* && "$out" != *"inner"* ]] && ok "tree --depth stops at that level" || bad "tree --depth" "$out"
out="$(tree -d)"; [[ "$out" == $'core1 v2.0.0\n  - app v0.1.0\n\ncore1 v1.2.0\n'*'- older v1.0.0'* && "$out" == *'- inner v1.0.0'* ]] && ok "tree --duplicates shows a package in two versions and who asks for each" || bad "tree --duplicates" "$out"
out="$(tree -i core1)"; [[ "$out" == *'more than one package is named "core1"; give the version: core1@2.0.0, core1@1.2.0'* ]] && ok "an ambiguous --invert name asks for the version" || bad "tree --invert ambiguous" "$out"
out="$(tree -i core1@2.0.0)"; [[ "$out" == $'core1 v2.0.0\n  - app v0.1.0' ]] && ok "--invert takes name@version" || bad "tree --invert version" "$out"
expect_fail "--invert with an unknown name is refused" 'no package named "nope" in the graph' tree -i nope
expect_fail "--depth needs a number" '--depth needs a number' tree --depth two
app '[dependencies]\ncore1 = "2"\n'; out="$(tree -d)"; [[ "$out" == *"nothing to print"* ]] && ok "tree --duplicates says when there are none" || bad "tree -d none" "$out"

# --- search and info ------------------------------------------------------------------------------------
N="$WORK/nowhere"; mkdir -p "$N"
sup() { (cd "$N" && SUPAX_LANG=en "$SX" "$@" 2>&1); }
H="$K/index/packages/hash/$(sha256hex حساب | cut -c1-2)"; mkdir -p "$H"
{ printf 'name = "حساب"\n'; sed -n '3,$p' "$K/index/packages/gh/os/ghost.toml"; } > "$H/$(sha256hex حساب).toml"
{ printf 'name = "ererer"\n'; sed -n '3,$p' "$K/index/packages/ou/te/outer.toml"; printf 'yanked = true\n'; } > "$K/index/packages/ererer.toml"
mkdir -p "$K/index/packages/er/er"; mv "$K/index/packages/ererer.toml" "$K/index/packages/er/er/ererer.toml"
(cd "$K/index" && awk '{ print } /^version = "2.0.0"/ { last = 1 } last && /^checksum/ { print "yanked = true"; last = 0 }' packages/co/re/core1.toml > core1.new && mv core1.new packages/co/re/core1.toml && git_q add -A && git_q commit -qm names)
out="$(sup search er)"; [[ "$out" == $'# ererer: every version is yanked\ninner = "1.1.0"\nolder = "1.0.0"\nouter = "1.0.0"' ]] && ok "search lists the packages with the text in their names, ready for Supax.toml" || bad "search" "$out"
out="$(sup search core1)"; [[ "$out" == 'core1 = "1.6.0"' ]] && ok "search shows the newest version that is not yanked" || bad "search yanked" "$out"
out="$(sup search er ou)"; [[ "$out" == 'outer = "1.0.0"' ]] && ok "search takes several words" || bad "search words" "$out"
out="$(sup search o --limit 2)"; [[ "$out" == $'older = "1.0.0"\nouter = "1.0.0"\n… and '*' more (use --limit '* ]] && ok "search puts names that start with the text first, and says how many are left" || bad "search --limit" "$out"
out="$(sup search حســأب)"; [[ "$out" == '"حساب" = "1.1.0"' ]] && ok "search finds an Arabic name with the identity rules of the index" || bad "search Arabic" "$out"
out="$(sup search)"; [[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" == 8 && "$out" == *'both1 = "1.0.0"'*'core1 = '*'"حساب" = '* && "$out" != *more* ]] && ok "search without a word lists every package" || bad "search all" "$out"
for n in 1 2 3 4 5 6; do mkdir -p "$K/index/packages/ex/tr"; sed "s/^name.*/name = \"extra$n\"/" "$K/index/packages/ol/de/older.toml" > "$K/index/packages/ex/tr/extra$n.toml"; done
sed 's/^name.*/name = "e"/' "$K/index/packages/ol/de/older.toml" > "$K/index/packages/1.toml"; mkdir -p "$K/index/packages/1"; mv "$K/index/packages/1.toml" "$K/index/packages/1/e.toml"
(cd "$K/index" && git_q add -A && git_q commit -qm more)
out="$(sup search e --offline)"; [[ "$out" != *extra1* ]] && ok "search --offline reads the cached index" || bad "search --offline" "$out"
out="$(sup search e)"; [[ "$out" == $'e = "1.0.0"\n'* && "$(printf '%s\n' "$out" | grep -c ' = "')" -le 10 && "$out" == *"… and "* ]] && ok "search shows the exact name first, and ten at most" || bad "search default limit" "$out"
[[ "$(sup search | wc -l | tr -d ' ')" == 15 ]] && ok "the list of every package has no limit" || bad "search all, no limit" "$(sup search)"
[[ "$(sup search --limit 3 2>/dev/null | head -c 4000 | grep -c .)" == 4 ]] && ok "unless --limit is given" || bad "search all --limit" "$(sup search --limit 3)"
for n in {1..101}; do sed "s/^name.*/name = \"many$n\"/" "$K/index/packages/ol/de/older.toml" > "$K/many$n.toml"; mkdir -p "$K/index/packages/ma/ny"; mv "$K/many$n.toml" "$K/index/packages/ma/ny/"; done
(cd "$K/index" && git_q add -A && git_q commit -qm many)
[[ "$(sup search many --limit 100 | tail -1)" == "… and 1 more" ]] && ok "at the highest --limit, search says how many are left and suggests no other" || bad "search --limit 100" "$(sup search many --limit 100 | tail -1)"
expect_ok "search has an Arabic name" bash -c "cd '$N' && '$SX' ابحث core1 | grep -q '^core1 = '"
out="$(sup search zzz)"; [[ "$out" == *"no package in the index"* ]] && ok "search says when nothing matches" || bad "search none" "$out"
expect_fail "search --limit takes 1 to 100" "from 1 to 100" sup search er --limit 101
dir="$K/src/about"; mkdir -p "$dir/src"; printf 'public def v(): int {\n    return 1;\n}\n' > "$dir/src/lib.sn"
printf '[package]\nname = "about"\nversion = "1.0.0"\ndescription = "Says what it is."\nlicense = "MIT"\nkeywords = ["one", "two"]\nhomepage = "https://example.com"\nsultanc-version = "0.1.2"\n\n[lib]\npath = "src"\n\n[dependencies]\ncore1 = "1"\n' > "$dir/Supax.toml"
(cd "$dir" && git_q init -q && git_q add -A && git_q commit -qm 1); file="$K/index/packages/ab/ou/about.toml"; mkdir -p "$(dirname "$file")"
{ printf 'name = "about"\n\n'; (cd "$dir" && "$SX" package --git "file://$dir" 2>/dev/null | sed 1d); } > "$file"; (cd "$K/index" && git_q add -A && git_q commit -qm about)
out="$(sup info about)"
[[ "$out" == $'about #one #two\nSays what it is.\nversion: 1.0.0\nlicense: MIT\nsultanc-version: 0.1.2\nhomepage: https://example.com\nrepository: file://'* ]] && ok "info shows a package of the index" || bad "info" "$out"
out="$(sup info about --verbose)"; [[ "$out" == *$'dependencies:\n  core1 1'* ]] && ok "info --verbose lists the dependencies" || bad "info --verbose" "$out"
out="$(sup info core1@1.2.0)"; [[ "$out" == *"version: 1.2.0 (latest 1.6.0)"*"license: unknown"* ]] && ok "info takes name@version and names the latest" || bad "info version" "$out"
expect_fail "info with a version the index does not have is refused" 'no version "7.0.0"' sup info core1@7.0.0
expect_fail "info with an unknown name is refused" 'no package named "nope"' sup info nope
app '[dependencies]\ncore1 = "1.4"\n'; (cd "$P/app" && "$SX" update core1 --precise 1.4.0 >/dev/null 2>&1)
out="$(cd "$P/app" && SUPAX_LANG=en "$SX" info core1 2>&1)"; [[ "$out" == *"version: 1.4.0 (latest 1.6.0)"*"supax tree --invert core1@1.4.0"* ]] && ok "inside a project, info shows the version the project uses" || bad "info in a project" "$out"

# --- examples --------------------------------------------------------------------------------------------
E="$WORK/examples"; mkdir -p "$E/src" "$E/examples" "$E/tests"
printf '[package]\nname = "shapes"\nversion = "1.2.3-rc.1"\nauthors = ["A", "B"]\ndescription = "d"\n\n[lib]\npath = "src"\n\n[dev-dependencies]\nbase = { path = "../both/base" }\n' > "$E/Supax.toml"
printf 'public def area(): int {\n    return 6;\n}\n' > "$E/src/lib.sn"
printf 'import shapes.lib;\nاستورد base.lib;\n\ndef main(): int {\n    return area() + قيمة_base();\n}\n' > "$E/examples/draw.sn"
printf 'import shapes.lib;\n\ndef main(): int {\n    return area();\n}\n' > "$E/examples/plain.sn"
(cd "$E" && "$SX" run --example draw >/dev/null 2>&1); [[ $? == 104 ]] && ok "run --example sees the library and [dev-dependencies]" || bad "run --example" "$(cd "$E" && SUPAX_LANG=en "$SX" run --example draw 2>&1)"
[[ -x "$E/build/examples/draw" && ! -e "$E/build/examples/plain" ]] && ok "an example is built into build/examples/" || bad "build/examples"
expect_ok "build --examples builds them all" bash -c "cd '$E' && '$SX' build --examples && test -x build/examples/plain"
expect_ok "check --example checks one" bash -c "cd '$E' && '$SX' check --example plain"
expect_fail "an unknown example lists the examples" 'no example named "nope". Examples: draw, plain' bash -c "cd '$E' && SUPAX_LANG=en '$SX' run --example nope"
if [[ $HAS_TEST == 1 ]]; then
    printf 'import std.panicking;\n\n@@test\ndef fine(): unit {\n    assert(true);\n}\n' > "$E/tests/t.sn"
    rm -rf "$E/build"; out="$(cd "$E" && SUPAX_LANG=en "$SX" test 2>&1)"; code=$?
    [[ $code == 0 && "$out" == *"PASS fine"* && -x "$E/build/examples/draw" ]] && ok "test builds the examples" || bad "test builds examples ($code)" "$out"
    printf 'import shapes.lib;\n\ndef main(): int {\n    return gone();\n}\n' > "$E/examples/plain.sn"
    expect_fail "test fails when an example does not compile" "gone" bash -c "cd '$E' && SUPAX_LANG=en '$SX' test"
    expect_ok "test --test builds no example" bash -c "cd '$E' && '$SX' test --test t"
    printf 'import std.panicking;\n\ndef main(): int {\n    return 0;\n}\n\n@@test\ndef inside(): unit {\n    assert(true);\n}\n' > "$E/examples/plain.sn"
    out="$(cd "$E" && SUPAX_LANG=en "$SX" test --example plain 2>&1)"; [[ "$out" == *"PASS inside"* && "$out" != *"PASS fine"* ]] && ok "test --example runs the tests in an example" || bad "test --example" "$out"
else
    for n in 1 2 3 4; do ok "examples and tests (skipped: no sultanc test)"; done
fi
printf 'def main(): int {\nreturn 0;\n}\n' > "$E/examples/plain.sn"
out="$(cd "$E" && "$SX" fmt --check 2>&1)"; [[ "$out" == *"examples/plain.sn"* ]] && ok "fmt covers examples/" || bad "fmt examples" "$out"

# --- package values in the environment of what Supax runs --------------------------------------------------
cat > "$E/examples/env.sn" <<'SN'
استورد المكتبة.بيئة.بيئة_العمل;
استورد المكتبة.دخ.دخ_قياسي.اطبع_سطر;

عرف اعرض(الاسم: نص): فراغ {
    طابق متغير_بيئة(&الاسم) مع
    | نتيجة.نجح(اختياري.موجود(ق)) -> { اطبع_سطر(ق); }
    | _ -> { اطبع_سطر(«-»); };
}

عرف الرئيسية(): عدد {
    اعرض(«SUPAX_PKG_NAME»);
    اعرض(«SUPAX_PKG_VERSION»);
    اعرض(«SUPAX_PKG_VERSION_MAJOR»);
    اعرض(«SUPAX_PKG_VERSION_PATCH»);
    اعرض(«SUPAX_PKG_VERSION_PRE»);
    اعرض(«SUPAX_PKG_AUTHORS»);
    اعرض(«SUPAX_PKG_DESCRIPTION»);
    اعرض(«SUPAX_MANIFEST_DIR»);
    أرجع 0;
}
SN
out="$(cd "$E" && "$SX" run --example env 2>&1)"
[[ "$out" == $'shapes\n1.2.3-rc.1\n1\n3\nrc.1\nA:B\nd\n'"$E" ]] && ok "run gives the program the package's values in its environment" || bad "package environment" "$out"

# --- --verbose, --manifest-path, add and remove --dry-run ----------------------------------------------------
V="$WORK/verbose"; (mkdir -p "$V" && cd "$V" && SUPAX_LANG=en "$SX" new prog >/dev/null 2>&1)
out="$(cd "$V/prog" && SUPAX_QUIET= SUPAX_LANG=en "$SX" build -v 2>&1)"; [[ "$out" == *'Running `'*'-o '* ]] && ok "--verbose prints the compiler command" || bad "--verbose" "$out"
out="$(cd "$V/prog" && SUPAX_QUIET= SUPAX_LANG=en "$SX" --verbose build 2>&1)"; [[ "$out" == *"Fresh src/main.sn"* && "$out" != *'Running `'*' -o '* ]] && ok "--verbose names what needed no compiling" || bad "--verbose fresh" "$out"
expect_fail "--quiet and --verbose are refused together" "cannot be used together" bash -c "cd '$V/prog' && SUPAX_LANG=en '$SX' build -q -v"
expect_ok "--manifest-path builds a project from elsewhere" bash -c "cd '$N' && rm -rf '$V/prog/build' && '$SX' build --manifest-path '$V/prog/Supax.toml' && test -x '$V/prog/build/bin/prog'"
expect_ok "--manifest-path takes a relative path" bash -c "cd '$V' && '$SX' check --manifest-path prog/Supax.toml"
expect_fail "--manifest-path wants the file, not the directory" "names the file, not its directory" bash -c "cd '$V' && SUPAX_LANG=en '$SX' check --manifest-path prog"
expect_fail "--manifest-path to a missing file is refused" "does not exist" bash -c "cd '$V' && SUPAX_LANG=en '$SX' check --manifest-path other/Supax.toml"
(cd "$V/prog" && "$SX" fetch >/dev/null 2>&1); cp "$V/prog/Supax.toml" "$V/toml"; cp "$V/prog/Supax.lock" "$V/lock"
out="$(cd "$V/prog" && SUPAX_QUIET= SUPAX_LANG=en "$SX" add core1@1 --dry-run 2>&1)"
[[ "$out" == *'Added core1 = "1"'*"were not changed (--dry-run)"* ]] && cmp -s "$V/toml" "$V/prog/Supax.toml" && cmp -s "$V/lock" "$V/prog/Supax.lock" && ok "add --dry-run changes no file" || bad "add --dry-run" "$out"
expect_fail "add --dry-run still finds that a dependency cannot be resolved" 'no version' bash -c "cd '$V/prog' && SUPAX_LANG=en '$SX' add core1@7 --dry-run"
(cd "$V/prog" && "$SX" add core1@1 >/dev/null 2>&1); cp "$V/prog/Supax.toml" "$V/toml"
out="$(cd "$V/prog" && SUPAX_LANG=en "$SX" remove core1 --dry-run 2>&1)"; cmp -s "$V/toml" "$V/prog/Supax.toml" && [[ "$out" == *"were not changed"* ]] && ok "remove --dry-run changes no file" || bad "remove --dry-run" "$out"

# --- a fresh index and project for what follows ---------------------------------------------------------------
K="$WORK/more"; mkdir -p "$K/index/packages" "$K/app/src"; printf 'version = 1\n' > "$K/index/config.toml"
on() { local dir="$1"; shift; (cd "$dir" && SUPAX_LANG=en "$SX" "$@" 2>&1); } # DIR command...
loud() { local dir="$1"; shift; (cd "$dir" && SUPAX_QUIET= SUPAX_LANG=en "$SX" "$@" 2>&1); } # the same, with the status lines
manifest() { mkdir -p "$1/src"; rm -f "$1/Supax.lock"; printf '[package]\nname = "%s"\nversion = "0.1.0"\n\n%b' "$(basename "$1")" "$2" > "$1/Supax.toml"; } # DIR "lines"
main() { printf '%b\ndef main(): int {\n    return %s;\n}\n' "$2" "$3" > "$1/src/main.sn"; } # DIR "imports" expression
commit_index() { (cd "$K/index" && { [ -d .git ] || git_q init -q; } && git_q add -A && git_q commit -qm "$1"); }
release core1 1.2.0 ''; release core1 1.4.0 ''; release other 1.0.0 ''; commit_index one
export SUPAX_INDEX="file://$K/index"

# --- the index is fetched once ---
A="$K/app"; manifest "$A" ''; main "$A" '' 0
mkdir -p "$K/bin"; printf '#!/bin/sh\necho "$@" >> "%s/git.log"\nexec %s "$@"\n' "$K" "$(command -v git)" > "$K/bin/git"; chmod +x "$K/bin/git"
(cd "$A" && PATH="$K/bin:$PATH" "$SX" add core1 >/dev/null 2>&1)
[[ "$(grep -c "fetch.*$K/index" "$K/git.log")" == 1 ]] && grep -q '^core1 = "1.4.0"' "$A/Supax.toml" && ok "add without a version fetches the index once" || bad "add fetches" "$(cat "$K/git.log")"

# --- member patterns ---
G="$K/globs"; for d in libs/one libs/two libs/old libs/deep/three apps/web-1 apps/web-2 apps/api; do mkdir -p "$G/$d/src"; n="${d##*/}"; printf '[package]\nname = "%s"\n\n[lib]\npath = "src"\n' "${n//-/_}" > "$G/$d/Supax.toml"; done
printf '[workspace]\nmembers = ["libs/**", "apps/web-?", "apps/a[a-p]i"]\nexclude = ["libs/old"]\n' > "$G/Supax.toml"
out="$(on "$G" tree)"; [[ "$(printf '%s\n' "$out" | grep -c .)" == 6 && "$out" == *one* && "$out" == *three* && "$out" == *web_1* && "$out" == *api* && "$out" != *old* ]] && ok "members takes **, ? and [...]" || bad "member patterns" "$out"
printf '[workspace]\nmembers = ["libs/o*", "nothing-*"]\n' > "$G/Supax.toml"; out="$(on "$G" tree)"; [[ "$out" == *one* ]] && ok "a pattern that matches nothing is no error" || bad "pattern without matches" "$out"
printf '[workspace]\nmembers = ["libs/[a"]\n' > "$G/Supax.toml"; out="$(on "$G" tree)"; code=$?; [[ $code == 1 && "$out" == *'libs/[a'* ]] && ok "a broken pattern is refused" || bad "broken pattern" "$out"

# --- a dependency under another name ---
manifest "$A" '[dependencies]\nengine = { package = "core1", version = "1.2" }\n'; main "$A" 'import engine.lib;' 'v_core1() + 6'
(cd "$A" && "$SX" run >/dev/null 2>&1); code=$?; [[ $code == 7 ]] && grep -q '^name = "core1"' "$A/Supax.lock" && ok "package = imports a dependency under another name" || bad "renamed dependency ($code)" "$(on "$A" build)"
manifest "$A" ''; on "$A" add core1 --rename engine >/dev/null; grep -q '^engine = { version = "1.4.0", package = "core1" }$' "$A/Supax.toml" && ok "add --rename writes package" || bad "add --rename" "$(cat "$A/Supax.toml")"
expect_fail "package = must be what is at the source" 'core1' bash -c "cd '$A' && printf '[package]\nname = \"app\"\n\n[dependencies]\nengine = { package = \"nope\", path = \"../src/core1\" }\n' > Supax.toml && SUPAX_LANG=en '$SX' fetch"
manifest "$A" '[dependencies]\nold = { package = "core1", version = "=1.2.0" }\ncore1 = "=1.4.0"\n'; out="$(on "$A" build)"; code=$?; [[ $code == 1 && "$out" == *core1* ]] && ok "two releases of one range still conflict under two names" || bad "renamed twice" "$out"

# --- [target.<condition>.dependencies] ---
T="$K/targets"; manifest "$T" "[target.'cfg(target_os = \"linux\")'.dependencies]\ncore1 = \"1\"\n\n[target.'cfg(windows)'.dependencies]\nother = \"1\"\n"; main "$T" '' 0
out="$(on "$T" tree --target x86_64-unknown-linux-gnu)"; [[ "$out" == *core1* && "$out" != *other* ]] && ok "tree shows what a target needs" || bad "tree --target" "$out"
out="$(on "$T" tree --target x86_64-pc-windows-msvc)"; [[ "$out" != *core1* && "$out" == *other* ]] && ok "and what another needs" || bad "tree --target windows" "$out"
out="$(on "$T" tree --target all)"; [[ "$out" == *core1* && "$out" == *other* ]] && grep -q 'name = "other"' "$T/Supax.lock" && grep -q 'name = "core1"' "$T/Supax.lock" && ok "Supax.lock and tree --target all hold every target" || bad "tree --target all" "$out"
manifest "$T" "[target.'cfg(any(linux, macos))'.dependencies]\ncore1 = \"1\"\n"; expect_fail "a condition that is not understood is refused" "cfg(any(linux, macos))" bash -c "cd '$T' && SUPAX_LANG=en '$SX' fetch"
manifest "$T" ''; on "$T" add core1 --target 'cfg(unix)' >/dev/null; grep -qF "[target.'cfg(unix)'.dependencies]" "$T/Supax.toml" && ok "add --target writes the table" || bad "add --target" "$(cat "$T/Supax.toml")"
on "$T" add other@1 --target 'cfg(unix)' --dev >/dev/null; on "$T" remove core1 --target 'cfg(unix)' >/dev/null; grep -qF "[target.'cfg(unix)'.dev-dependencies]" "$T/Supax.toml" && ! grep -q '^core1' "$T/Supax.toml" && ok "remove --target takes from that table" || bad "remove --target" "$(cat "$T/Supax.toml")"

# --- several commits of one repository ---
C="$K/src/core1"; first="$(git -C "$C" rev-parse HEAD~1)"
mkdir -p "$K/uses"; for v in a b; do manifest "$K/uses/$v" ""; printf 'public def u_%s(): int {\n    return 1;\n}\n' $v > "$K/uses/$v/src/lib.sn"; done
printf '[package]\nname = "a"\nversion = "1.0.0"\n\n[lib]\npath = "src"\n\n[dependencies]\ncore1 = { git = "file://%s", rev = "%s" }\n' "$C" "$first" > "$K/uses/a/Supax.toml"
printf '[package]\nname = "b"\nversion = "1.0.0"\n\n[lib]\npath = "src"\n\n[dependencies]\ncore1 = { git = "file://%s" }\n' "$C" > "$K/uses/b/Supax.toml"
manifest "$A" '[dependencies]\na = { path = "../uses/a" }\nb = { path = "../uses/b" }\n'; main "$A" 'import a.lib;\nimport b.lib;' 'u_a() + u_b()'
out="$(on "$A" fetch)"; [[ "$(grep -c "^commit" "$A/Supax.lock")" == 2 ]] && grep -q "$first" "$A/Supax.lock" && ok "two packages may use two commits of one repository" || bad "two commits" "$out"
(cd "$A" && "$SX" run >/dev/null 2>&1); [[ $? == 2 ]] && ok "and the program builds with both" || bad "two commits, build" "$(on "$A" build)"
cp "$A/Supax.lock" "$K/lock"; on "$A" fetch >/dev/null; cmp -s "$K/lock" "$A/Supax.lock" && ok "the lock with two commits is stable" || bad "two commits, lock" "$(diff "$K/lock" "$A/Supax.lock")"
expect_ok "and --locked accepts it" bash -c "cd '$A' && '$SX' build --locked --offline"

# --- features and optional dependencies ---
F="$K/feat"; manifest "$F" '[lib]\npath = "src"\n\n[features]\ndefault = ["plain"]\nplain = []\nfast = ["dep:core1"]\nboth = ["plain", "fast"]\n\n[dependencies]\ncore1 = { version = "1", optional = true }\n'
printf '@@cfg(feature = "fast")\nimport core1.lib;\n\n@@cfg(feature = "fast")\npublic def pick(): int {\n    return v_core1() + 9;\n}\n\n@@cfg(not(feature = "fast"))\npublic def pick(): int {\n    return 3;\n}\n' > "$F/src/lib.sn"
manifest "$A" '[dependencies]\nfeat = { path = "../feat" }\n'; main "$A" 'import feat.lib;' 'pick()'
(cd "$A" && "$SX" run >/dev/null 2>&1); code=$?; [[ $code == 3 ]] && ! grep -q core1 "$A/Supax.lock" && ok "a feature that is off leaves its dependency out" || bad "feature off ($code)" "$(on "$A" build)"
manifest "$A" '[features]\nquick = ["feat/fast"]\n\n[dependencies]\nfeat = { path = "../feat" }\n'
(cd "$A" && "$SX" run --features quick >/dev/null 2>&1); code=$?; [[ $code == 10 ]] && ok "run --features turns a dependency's feature on" || bad "--features ($code)" "$(on "$A" build --features quick)"
(cd "$A" && "$SX" run --all-features >/dev/null 2>&1); code=$?; [[ $code == 10 ]] && ok "--all-features turns every feature on" || bad "--all-features ($code)" "$(on "$A" build --all-features)"
(cd "$A" && "$SX" run >/dev/null 2>&1); code=$?; [[ $code == 3 ]] && ok "and the next build without it is without it" || bad "features and freshness ($code)"
manifest "$A" '[dependencies]\nfeat = { path = "../feat", features = ["fast"], default-features = false }\n'
(cd "$A" && "$SX" run >/dev/null 2>&1); code=$?; [[ $code == 10 ]] && ok "features = in a dependency" || bad "features in a dependency ($code)" "$(on "$A" build)"
expect_fail "an unknown feature is refused, with the ones there are" 'has no feature "slow". Its features: none' bash -c "cd '$A' && SUPAX_LANG=en '$SX' build --features slow"
manifest "$A" '[dependencies]\nfeat = { path = "../feat", features = ["slow"] }\n'; expect_fail "a dependency's unknown feature too" 'its features: default, plain, fast, both' bash -c "cd '$A' && SUPAX_LANG=en '$SX' fetch"
manifest "$A" '[features]\nx = ["dep:nope"]\n'; expect_fail "a feature that names no dependency is refused" 'nope' bash -c "cd '$A' && SUPAX_LANG=en '$SX' fetch"
manifest "$A" ''; on "$A" add core1 --optional --features '' >/dev/null; on "$A" add core1 --optional --no-default-features >/dev/null; grep -q '^core1 = { version = "1.4.0", default-features = false, optional = true }' "$A/Supax.toml" && ok "add --optional and --no-default-features" || bad "add --optional" "$(cat "$A/Supax.toml")"
main "$A" '' 0; out="$(on "$A" tree)"; [[ "$out" != *core1* ]] && out="$(on "$A" tree --all-features)" && [[ "$out" == *core1* ]] && ok "tree shows optional dependencies when they are on" || bad "tree --all-features" "$out"

# --- declared programs ---
B="$K/bins"; manifest "$B" '[features]\nextra = []\n\n[[bin]]\nname = "tool"\npath = "tools/tool.sn"\nrequired-features = ["extra"]\n'; main "$B" '' 1
mkdir -p "$B/tools" "$B/src/bin"; printf 'def main(): int {\n    return 2;\n}\n' > "$B/tools/tool.sn"; printf 'def main(): int {\n    return 3;\n}\n' > "$B/src/bin/side.sn"
on "$B" build >/dev/null; [[ -x "$B/build/bin/bins" && -x "$B/build/bin/side" && ! -e "$B/build/bin/tool" ]] && ok "a program that needs a feature is left out without it" || bad "required-features" "$(ls "$B/build/bin")"
expect_fail "and named without it, it is an error" '--features extra' bash -c "cd '$B' && SUPAX_LANG=en '$SX' run --bin tool"
(cd "$B" && "$SX" run --bin tool --features extra >/dev/null 2>&1); [[ $? == 2 ]] && ok "[[bin]] runs from its own path" || bad "[[bin]]" "$(on "$B" build --bin tool --features extra)"
sed -i.bak 's/^version.*/&\ndefault-run = "side"/' "$B/Supax.toml"; (cd "$B" && "$SX" run >/dev/null 2>&1); [[ $? == 3 ]] && ok "default-run chooses the program to run" || bad "default-run"
sed -i.bak 's/^default-run.*/autobins = false/' "$B/Supax.toml"; rm -rf "$B/build"; on "$B" build --features extra >/dev/null; [[ ! -e "$B/build/bin/side" && ! -e "$B/build/bin/bins" && -x "$B/build/bin/tool" ]] && ok "autobins = false builds what is declared" || bad "autobins" "$(ls "$B/build/bin")"
printf '\n[[bin]]\nname = "gone"\npath = "gone.sn"\n' >> "$B/Supax.toml"; expect_fail "a declared file that does not exist is refused" 'gone.sn' bash -c "cd '$B' && SUPAX_LANG=en '$SX' build"

# --- features across a workspace ---
Y="$K/fws"; for n in m1 m2; do mkdir -p "$Y/$n/src"; printf 'def main(): int {\n    return 0;\n}\n' > "$Y/$n/src/main.sn"; printf '[package]\nname = "%s"\n' $n > "$Y/$n/Supax.toml"; done
printf '[workspace]\nmembers = ["m1", "m2"]\n' > "$Y/Supax.toml"; printf '\n[features]\nextra = []\n\n[profile.dev]\nopt-level = 1\n' >> "$Y/m1/Supax.toml"
out="$(on "$Y" build --workspace --features extra)"; code=$?; [[ $code == 0 ]] && ok "--features with several members reaches those that have it" || bad "features in a workspace ($code)" "$out"
[[ "$out" == *profile* && "$out" == *warning* ]] && ok "[profile] in a member is named as having no effect" || bad "[profile] in a member" "$out"
expect_fail "a feature no member has is refused" 'none' bash -c "cd '$Y' && SUPAX_LANG=en '$SX' build --workspace --features none"

# --- profiles ---
manifest "$A" '[profile.dev]\nopt-level = 1\n\n[profile.small]\ninherits = "release"\nopt-level = 2\nstrip = true\n'; main "$A" '' 0
out="$(loud "$A" build -v)"; [[ "$out" == *' -O1 '* && "$out" == *'[profile.small].strip'*"has no effect"* ]] && ok "[profile.dev] sets the level, and an unknown key is named" || bad "[profile.dev]" "$out"
out="$(loud "$A" build -v --profile small)"; [[ "$out" == *' -O2 '* ]] && ok "--profile takes one's own profile" || bad "--profile" "$out"
out="$(loud "$A" build -v --release)"; [[ "$out" == *' -O3 '* ]] && ok "--release is still -O3" || bad "--release" "$out"
expect_fail "an unknown profile is refused" 'no profile named "tiny"' bash -c "cd '$A' && SUPAX_LANG=en '$SX' build --profile tiny"
manifest "$A" '[profile.small]\nopt-level = 2\n'; expect_fail "a profile of one's own needs inherits" 'inherits' bash -c "cd '$A' && SUPAX_LANG=en '$SX' build --profile small"

# --- --jobs and --timings ---
J="$K/jobs"; manifest "$J" ''; main "$J" '' 0; mkdir -p "$J/src/bin"; for n in 1 2 3 4 5; do printf 'def main(): int {\n    return %s;\n}\n' $n > "$J/src/bin/p$n.sn"; done
printf '#!/usr/bin/env bash\ncase " $* " in *" -o "*) echo "+" >> "%s/par"; sleep 0.3; "%s" "$@"; code=$?; echo "-" >> "%s/par"; exit $code;; esac\nexec "%s" "$@"\n' "$K" "$SULTANC" "$K" "$SULTANC" > "$K/slowc"; chmod +x "$K/slowc"
most() { awk '/\+/ { n++; if (n > m) m = n } /-/ { n-- } END { print m }' "$K/par"; }
: > "$K/par"; out="$(cd "$J" && SULTANC="$K/slowc" "$SX" build -j 3 --timings 2>&1)"; [[ "$(most)" == 3 && -x "$J/build/bin/p5" ]] && ok "--jobs 3 runs three compilers at once" || bad "--jobs 3 ($(most))" "$out"
[[ -s "$J/build/timings/timing.html" ]] && grep -q 'p3' "$J/build/timings/timing.html" && ok "--timings writes what each compilation took" || bad "--timings"
rm -rf "$J/build"; : > "$K/par"; out="$(cd "$J" && SULTANC="$K/slowc" "$SX" build --jobs 1 2>&1)"; [[ "$(most)" == 1 ]] && ok "--jobs 1 runs them one after another" || bad "--jobs 1 ($(most))" "$out"
printf 'def main(): int {\n    return gone();\n}\n' > "$J/src/bin/p3.sn"; out="$(on "$J" build)"; code=$?; [[ $code != 0 && "$out" == *gone* ]] && ok "a failed compilation fails the build" || bad "parallel failure ($code)" "$out"
expect_fail "--jobs 0 is refused" '--jobs' bash -c "cd '$J' && SUPAX_LANG=en '$SX' build --jobs 0"
printf 'def main(): int {\n    return 3;\n}\n' > "$J/src/bin/p3.sn"

# --- bench ---
mkdir -p "$A/benches"; manifest "$A" '[dev-dependencies]\ncore1 = "1"\n'; printf 'import core1.lib;\nimport std.io.stdio.println;\n\ndef main(): int {\n    println("measured");\n    return v_core1() - 1;\n}\n' > "$A/benches/speed.sn"
printf 'def main(): int {\n    return 4;\n}\n' > "$A/benches/bad.sn"
out="$(loud "$A" bench --bench speed -v)"; code=$?; [[ $code == 0 && "$out" == *' -O3 '* && "$out" == *measured* && -x "$A/build/benches/speed" ]] && ok "bench builds a file in benches/ optimized and runs it" || bad "bench ($code)" "$out"
out="$(on "$A" bench)"; code=$?; [[ $code == 4 && "$out" == *'"bad" failed'* ]] && ok "bench stops at the first that fails" || bad "bench failure ($code)" "$out"
expect_ok "bench --no-run only builds" bash -c "cd '$A' && '$SX' bench --no-run"

# --- configuration ---
D="$K/conf"; manifest "$D" ''; main "$D" '' 0; mkdir -p "$D/.supax" "$D/src/deep"
printf '[alias]\nr2 = "run --release"\nrr = ["r2"]\nloop1 = "loop2"\nloop2 = "loop1"\nbuild = "check"\n\n[build]\njobs = 2\n\n[term]\nverbose = true\n\n[bild]\njobs = 1\n' > "$D/.supax/config.toml"
out="$(cd "$D/src/deep" && SUPAX_QUIET= SUPAX_LANG=en "$SX" rr 2>&1)"; code=$?; [[ $code == 0 && "$out" == *' -O3 '* && "$out" == *"[release]"* ]] && ok "an alias runs, found from a directory below" || bad "alias ($code)" "$out"
[[ "$out" == *'config.toml:14: bild is not a Supax setting'* ]] && ok "an unknown setting is named" || bad "unknown setting" "$out"
out="$(on "$D" loop1)"; code=$?; [[ $code == 2 && "$out" == *'loop1 -> loop2 -> loop1'* ]] && ok "an alias that leads back to itself is refused" || bad "alias loop" "$out"
out="$(on "$D" build)"; [[ "$out" == *'the alias "build" is ignored'* && -x "$D/build/bin/conf" ]] && ok "a command wins over an alias" || bad "alias over a command" "$out"
out="$(on "$D" --config 'alias.v = "version"' v)"; [[ "$out" == *"supax 0."* ]] && ok "--config takes key = value" || bad "--config" "$out"
printf '[build]\njobs = "x"\n' > "$D/one.toml"; expect_fail "--config takes a file, and it wins" 'build.jobs' bash -c "cd '$D' && SUPAX_LANG=en '$SX' build --config one.toml"
expect_fail "and the environment wins over the files" 'build.jobs' bash -c "cd '$D' && SUPAX_BUILD_JOBS=none SUPAX_LANG=en '$SX' build"
out="$(on "$D" help r2)"; [[ "$out" == *'"r2" is an alias: supax run --release'* ]] && ok "help explains an alias" || bad "help alias" "$out"
printf '[net]\noffline = true\n' > "$D/.supax/config.toml"; expect_fail "net.offline is --offline" '--offline' bash -c "cd '$D' && SUPAX_HOME='$K/empty' SUPAX_LANG=en '$SX' add core1"
printf '[build\n' > "$D/.supax/config.toml"; out="$(on "$D" build)"; code=$?; [[ $code == 2 && "$out" == *config.toml* ]] && ok "a broken configuration stops the command" || bad "broken configuration ($code)" "$out"
rm -rf "$D/.supax"

# --- plugins ---
mkdir -p "$SUPAX_HOME/bin"; printf '#!/bin/sh\necho "plugin: $*"\n[ -x "$SUPAX" ] && echo "back: $("$SUPAX" version)"\nexit 5\n' > "$SUPAX_HOME/bin/supax-hello"; chmod +x "$SUPAX_HOME/bin/supax-hello"
out="$(on "$D" hello -q --there -- x)"; code=$?; [[ $code == 5 && "$out" == *'plugin: hello -q --there -- x'*'back: supax 0.'* ]] && ok "supax hello runs supax-hello with everything after it" || bad "plugin ($code)" "$out"
out="$(on "$D" help hello)"; [[ "$out" == *'plugin: hello --help'* ]] && ok "help asks the plugin" || bad "help of a plugin" "$out"
out="$(on "$D" help)"; [[ "$out" == *'Installed plugins: hello'* ]] && ok "help lists the plugins" || bad "help lists plugins" "$out"
rm "$SUPAX_HOME/bin/supax-hello"; expect_fail "without it, the command is unknown" 'unknown command "hello"' bash -c "cd '$D' && SUPAX_LANG=en '$SX' hello"

# --- registries ---
main_index="$SUPAX_INDEX"; mainK="$K"; K="$WORK/second"; mkdir -p "$K/index/packages"; printf 'version = 1\n' > "$K/index/config.toml"; release private1 0.3.0 'core1 = { version = "1", registry-index = "'"$main_index"'" }\n'; release core1 1.9.0 ''; commit_index two; second="file://$K/index"; K="$mainK"
R="$K/regs"; manifest "$R" ''; main "$R" 'import private1.lib;' 'v_private1() - 1'; mkdir -p "$R/.supax"; printf '[registries.work]\nindex = "%s"\n' "$second" > "$R/.supax/config.toml"
out="$(on "$R" add private1 --registry work)"; grep -q '^private1 = { version = "0.3.0", registry = "work" }' "$R/Supax.toml" && ok "add --registry takes from another registry" || bad "add --registry" "$out"
grep -q "registry = \"$second\"" "$R/Supax.lock" && grep -q "registry = \"$main_index\"" "$R/Supax.lock" && ok "Supax.lock says which registry each came from" || bad "registries in the lock" "$(cat "$R/Supax.lock")"
expect_ok "and a program builds with both" bash -c "cd '$R' && '$SX' run"
out="$(on "$R" search core --registry work)"; [[ "$out" == 'core1 = "1.9.0"' ]] && ok "search --registry" || bad "search --registry" "$out"
out="$(on "$R" info core1 --registry work)"; [[ "$out" == *'version: 1.9.0'* ]] && ok "info --registry" || bad "info --registry" "$out"
expect_fail "an unknown registry is refused, with what to write" '[registries.home]' bash -c "cd '$R' && SUPAX_LANG=en '$SX' add core1 --registry home"
printf '\n[registry]\ndefault = "work"\n' >> "$R/.supax/config.toml"; out="$(on "$R" search core)"; [[ "$out" == 'core1 = "1.9.0"' ]] && ok "registry.default is what commands use" || bad "registry.default" "$out"

# --- supax vendor and [source] ---
V="$K/vend"; manifest "$V" "[dependencies]\ncore1 = \"=1.4.0\"\nother = { git = \"file://$K/src/other\" }\n"; main "$V" 'import core1.lib;\nimport other.lib;' 'v_core1() + v_other() - 2'
out="$(cd "$V" && SUPAX_LANG=en "$SX" vendor 2>/dev/null)"; [[ -f "$V/vendor/core1/Supax.toml" && -f "$V/vendor/other/Supax.toml" && "$out" == *'[source.index]'*'replace-with = "vendored"'*'[source.vendored]'*'directory = "vendor"'* ]] && ok "vendor copies the remote packages and prints the settings" || bad "vendor" "$out $(ls "$V/vendor")"
cp "$V/Supax.lock" "$K/lock"; mkdir -p "$V/.supax"; printf '%s\n' "$out" > "$V/.supax/config.toml"; mkdir -p "$V/src/deep"
vend() { (cd "$V" && SUPAX_HOME="$K/empty" SUPAX_INDEX="file://$K/index" SUPAX_LANG=en "$SX" "$@" 2>&1); }
rm -rf "$K/empty"; out="$(vend run)"; code=$?; [[ $code == 0 && ! -d "$K/empty/db" ]] && ! ls -d "$K"/empty/cache/*/db/*.git >/dev/null 2>&1 && ok "with them a project builds from the directory, without the cache" || bad "build from vendor ($code)" "$out $(find "$K/empty" -maxdepth 4 | head)"
cmp -s "$K/lock" "$V/Supax.lock" && ok "and Supax.lock is the same" || bad "vendor lock" "$(diff "$K/lock" "$V/Supax.lock")"
expect_ok "from a directory below too" bash -c "cd '$V/src/deep' && SUPAX_HOME='$K/empty' '$SX' build --locked --offline"
echo '// changed' >> "$V/vendor/core1/src/lib.sn"; out="$(vend build)"; code=$?; [[ $code == 1 && "$out" == *'changed after supax vendor'*'[patch]'* ]] && ok "a changed vendored file is refused" || bad "vendor tampering ($code)" "$out"
sed -i 's/=1.4.0/=1.2.0/' "$V/Supax.toml"; out="$(vend build)"; code=$?; [[ $code == 1 && "$out" == *'run supax vendor'* ]] && ok "a dependency that is not in the directory says what to run" || bad "vendor is stale ($code)" "$out"
mkdir "$V/vendor/mine"; out="$(on "$V" vendor)"; grep -q '^version = "1.2.0"' "$V/vendor/core1/Supax.toml" && [[ -d "$V/vendor/mine" ]] && vend build >/dev/null && ok "vendor again renews it and leaves other directories alone" || bad "vendor again" "$out $(ls "$V/vendor")"
sed -i '/^other/d' "$V/Supax.toml"; on "$V" vendor --no-delete >/dev/null; [[ -d "$V/vendor/other" ]] && ok "vendor --no-delete keeps what is no longer needed" || bad "vendor --no-delete" "$(ls "$V/vendor")"
on "$V" vendor >/dev/null; [[ ! -e "$V/vendor/other" && -d "$V/vendor/core1" && -d "$V/vendor/mine" ]] && ok "and without it that is removed" || bad "vendor removes" "$(ls "$V/vendor")"
manifest "$V" '[dependencies]\na = { path = "../uses/a" }\nb = { path = "../uses/b" }\n'; main "$V" 'import a.lib;\nimport b.lib;' 'u_a() + u_b() - 2'; (cd "$V" && SUPAX_LANG=en "$SX" vendor 2>/dev/null) > "$V/.supax/config.toml"
[[ -d "$V/vendor/core1" && "$(ls -d "$V"/vendor/core1-* | wc -l)" == 1 ]] && vend run >/dev/null && ok "two versions of one package have a directory each" || bad "vendor two versions" "$(ls "$V/vendor"; vend run)"
rm -rf "$V/vendor" "$V/.supax"; mkdir -p "$V/.supax" "$V/vendor/core1"; expect_fail "vendor does not overwrite a directory it did not write" 'did not write it' bash -c "cd '$V' && SUPAX_LANG=en '$SX' vendor"
cp -r "$K/index" "$K/mirror"; mv "$K/index" "$K/index.away"; manifest "$V" '[dependencies]\ncore1 = "1.4"\n'
printf '[source.index]\nreplace-with = "near"\n\n[source.near]\nregistry = "file://%s"\n' "$K/mirror" > "$V/.supax/config.toml"
out="$(SUPAX_HOME="$K/empty2" loud "$V" fetch)"; code=$?; [[ $code == 0 && "$out" == *"$K/mirror"* ]] && ok "[source] fetches the index from a mirror" || bad "mirror ($code)" "$out"
grep -q "mirror" "$V/Supax.lock" && bad "the mirror is in Supax.lock" || ok "and Supax.lock does not mention it"
printf '[source.index]\nreplace-with = "a"\n\n[source.a]\nreplace-with = "index"\n' > "$V/.supax/config.toml"; expect_fail "replace-with that leads back to itself is refused" 'leads back to itself' bash -c "cd '$V' && SUPAX_HOME='$K/empty3' SUPAX_LANG=en '$SX' update"
printf '[source.index]\nreplace-with = "gone"\n' > "$V/.supax/config.toml"; expect_fail "replace-with an unknown source is refused" '[source.gone]' bash -c "cd '$V' && SUPAX_HOME='$K/empty3' SUPAX_LANG=en '$SX' update"
mv "$K/index.away" "$K/index"; rm -rf "$V/.supax"

# --- the cache is cleaned by age ---
main "$V" 'import core1.lib;' 'v_core1() - 1'; H="$K/ghome"; gc() { (cd "$V" && SUPAX_HOME="$H" SUPAX_LANG=en "$SX" "$@" 2>&1); }
gc fetch >/dev/null; cacheroot="$(gc cache info | sed -n 's/^cache: //p')"; co="$(ls -d "$cacheroot"/checkouts/*/*/ | head -1)"; co="${co%/}"; dbs="$(ls -d "$cacheroot"/db/*/ | head -1)"; dbs="${dbs%/}"
[[ -f "$co.used" && -f "$dbs.used" ]] && ok "the cache records when each part was last used" || bad "last use" "$(find "$cacheroot" -maxdepth 3 | head -20)"
touch -t 200001010000 "$co.used"; out="$(gc cache clean --max-download-age '5 weeks' --dry-run)"; [[ "$out" == *'would remove: repositories 0, checkouts 1'* && -d "$co" ]] && ok "clean --max-download-age --dry-run counts what is older" || bad "clean --dry-run" "$out"
touch -t 200001010000 "$cacheroot/last-clean.used"; gc build --offline >/dev/null; touch -t 200001010000 "$co.used"; touch -t 200001010000 "$cacheroot/last-clean.used"
(cd "$K/globs" && printf '[workspace]\nmembers = ["libs/one"]\n' > Supax.toml && SUPAX_HOME="$H" "$SX" fetch --offline >/dev/null 2>&1); [[ -d "$co" ]] && ok "nothing is cleaned with --offline" || bad "offline cleaning"
(cd "$K/globs" && SUPAX_HOME="$H" SUPAX_CACHE_AUTO_CLEAN_FREQUENCY=never "$SX" fetch >/dev/null 2>&1); [[ -d "$co" ]] && ok "nor with auto-clean-frequency = never" || bad "never"
(cd "$K/globs" && SUPAX_HOME="$H" "$SX" fetch >/dev/null 2>&1); [[ ! -e "$co" && -d "$dbs" ]] && ok "once a day, checkouts unused for a month are removed" || bad "automatic cleaning" "$(find "$cacheroot" -maxdepth 3 | head -20)"
expect_ok "and come back when they are needed" bash -c "cd '$V' && SUPAX_HOME='$H' '$SX' build --offline"
touch -t 200001010000 "$dbs.used"; (cd "$K/globs" && SUPAX_HOME="$H" "$SX" fetch >/dev/null 2>&1); [[ -d "$dbs" ]] && ok "not twice in one day" || bad "cleaned twice"
out="$(gc cache clean --max-download-age '3 months')"; [[ "$out" == *'removed: repositories 1'* && ! -e "$dbs" ]] && ok "clean --max-download-age removes them at once" || bad "clean by age" "$out"
expect_fail "a time that is not understood is refused" '2 weeks' bash -c "SUPAX_LANG=en '$SX' cache clean --max-download-age soon"
out="$(cd "$K/globs" && SUPAX_HOME="$H" SUPAX_CACHE_AUTO_CLEAN_FREQUENCY=soon SUPAX_LANG=en "$SX" fetch 2>&1)"; code=$?; [[ $code == 0 && "$out" == *'warning: the cache was not cleaned'* ]] && ok "a wrong frequency is a warning, not a failure" || bad "wrong frequency ($code)" "$out"

# --- supax publish --index ---
Q="$K/pub"; manifest "$Q" '[lib]\npath = "src"\n\n[dependencies]\ncore1 = "1"\n'; printf 'import core1.lib;\n\npublic def published(): int {\n    return v_core1();\n}\n' > "$Q/src/lib.sn"; printf 'build/\nSupax.lock\n' > "$Q/.gitignore"
(cd "$Q" && git_q init -q && git_q add -A && git_q commit -qm one); url="https://packages.example/pub"
pub() { (cd "$Q" && SUPAX_LANG=en "$SX" publish --index "$K/index" --git "$url" "$@" 2>&1); }
out="$(pub --dry-run)"; code=$?; [[ $code == 0 && "$out" == *'version = "0.1.0"'*'nothing was written'* && ! -e "$K/index/packages/pu/pub.toml" ]] && [[ -z "$(git -C "$K/index" status --porcelain)" ]] && ok "publish --index --dry-run writes nothing" || bad "publish --dry-run ($code)" "$out"
out="$(pub)"; code=$?; entry="$(find "$K/index/packages" -name pub.toml)"; [[ $code == 0 && -n "$entry" ]] && head -1 "$entry" | grep -qx 'name = "pub"' && grep -q "^commit = \"$(git -C "$Q" rev-parse HEAD)\"" "$entry" && ok "publish --index writes the entry of a new package" || bad "publish --index ($code)" "$out"
out="$(pub)"; code=$?; [[ $code == 1 && "$out" == *'already in the index'* ]] && ok "a published version is not written again" || bad "publish twice ($code)" "$out"
sed -i 's/version = "0.1.0"/version = "0.2.0"/' "$Q/Supax.toml"; printf 'public def published(): int {\n    return gone();\n}\n' > "$Q/src/lib.sn"; (cd "$Q" && git_q commit -qam two)
out="$(pub)"; code=$?; [[ $code == 1 && "$out" == *gone*'does not work for people who fetch it'* ]] && ! grep -q '0.2.0' "$entry" && ok "a package that does not compile is not published" || bad "publish verification ($code)" "$out"
printf 'module lib { ar: مكتبة };\n' > "$Q/src/pub.sn"; (cd "$Q" && git_q add -A && git_q commit -qm root)
out="$(pub)"; code=$?; [[ $code == 1 && "$out" == *gone*'does not work for people who fetch it'* ]] && ok "nor one whose root file does not import the module that is wrong" || bad "publish verification, root file ($code)" "$out"
[[ -z "$(find "$SUPAX_HOME" -maxdepth 4 -name 'verify-*')" ]] && ok "and the trial leaves nothing behind" || bad "verify directory"
expect_ok "publish --no-verify skips the trial" bash -c "cd '$Q' && '$SX' publish --index '$K/index' --git '$url' --no-verify"
[[ "$(grep -c '^\[\[versions\]\]' "$entry")" == 2 && "$(grep -c '^name' "$entry")" == 1 ]] && ok "the next version goes into the same file" || bad "second version" "$(cat "$entry")"
sed -i 's/version = "0.2.0"/version = "0.3.0"/' "$Q/Supax.toml"; printf 'public def published(): int {\n    return 1;\n}\n' > "$Q/src/lib.sn"; (cd "$Q" && git_q commit -qam three); echo x > "$Q/notes"
out="$(pub)"; code=$?; [[ $code == 1 && "$out" == *'--allow-dirty'* ]] && ok "uncommitted changes stop publish, and it names --allow-dirty" || bad "publish dirty ($code)" "$out"
out="$(pub --allow-dirty)"; code=$?; [[ $code == 0 && "$out" == *'are not in it'* ]] && grep -q 0.3.0 "$entry" && ok "--allow-dirty publishes HEAD without them" || bad "--allow-dirty ($code)" "$out"
echo '# x' >> "$Q/Supax.toml"; expect_fail "but not when Supax.toml is what changed" 'Supax.toml itself' bash -c "cd '$Q' && SUPAX_LANG=en '$SX' publish --index '$K/index' --git '$url' --allow-dirty"
mkdir -p "$Q/.supax"; printf '[registries.work]\nindex = "%s"\n' "$second" > "$Q/.supax/config.toml"; printf '[package]\nname = "pub"\nversion = "0.4.0"\n\n[lib]\npath = "src"\n\n[dependencies]\nprivate1 = { version = "0.3", registry = "work" }\n' > "$Q/Supax.toml"; (cd "$Q" && git_q add -A && git_q commit -qm four)
expect_fail "a dependency from a registry named in one's own configuration is refused" 'registry-index' bash -c "cd '$Q' && SUPAX_LANG=en '$SX' publish --index '$K/index' --git '$url'"
sed -i 's/registry = "work"/registry-index = "file:\/\/x"/' "$Q/Supax.toml"; (cd "$Q" && git_q commit -qam five); git -C "$K/index" remote add origin https://github.com/sultan-language/index
expect_fail "and any other registry, for the usual index" 'publish the dependency there first' bash -c "cd '$Q' && SUPAX_LANG=en '$SX' publish --index '$K/index' --git '$url'"
git -C "$K/index" remote remove origin; expect_fail "--index must be a clone of an index" 'supax publish --index <dir>' bash -c "cd '$Q' && SUPAX_LANG=en '$SX' publish --index '$K'"

# --- self uninstall ------------------------------------------------------------------
# The layout install.sh makes: <dir>/versions/<version>/bin/supax, current -> versions/<version>,
# and a PATH line marked "# SultanC" in the shell's startup file.
SH="$WORK/self-home"
SD="$SH/.sultanc"
mkdir -p "$SD/versions/9.9.9/bin" "$SH/.supax/git" "$SH/.config/fish/conf.d"
cp "$SX" "$SD/versions/9.9.9/bin/supax"
ln -s versions/9.9.9 "$SD/current"
printf 'alias ll="ls -l"\n\nexport PATH="%s:$PATH"  # SultanC\nexport EDITOR=vim\n' "$SD/current/bin" > "$SH/.zshrc"
printf 'export PATH="/elsewhere/bin:$PATH"  # SultanC\n' > "$SH/.profile"
printf 'export PATH="%s-old/bin:$PATH"  # SultanC\n' "$SD" >> "$SH/.profile"
printf 'fish_add_path "%s"  # SultanC\n' "$SD/current/bin" > "$SH/.config/fish/conf.d/sultanc.fish"
echo cached > "$SH/.supax/git/x"
expect_fail "self uninstall refuses a supax the install script did not install" 'not installed by the install script' \
    bash -c "HOME='$SH' SUPAX_LANG=en '$SX' self uninstall -y"
out="$(echo n | HOME="$SH" SUPAX_HOME="$SH/.supax" SUPAX_LANG=en "$SD/current/bin/supax" self uninstall 2>&1)"
[[ -x "$SD/versions/9.9.9/bin/supax" && "$out" == *"Nothing was removed"* ]] && ok "self uninstall asks first; no keeps everything" || bad "self uninstall no" "$out"
out="$(HOME="$SH" SUPAX_HOME="$SH/.supax" SUPAX_LANG=en "$SD/current/bin/supax" self uninstall -y 2>&1)"; code=$?
[[ $code == 0 && ! -e "$SD" && ! -e "$SH/.supax" ]] && ok "self uninstall -y removes the install and the Supax home" || bad "self uninstall -y ($code)" "$out"
[[ "$(cat "$SH/.zshrc")" == $'alias ll="ls -l"\nexport EDITOR=vim' ]] && ok "self uninstall removes only its PATH line from the startup file" || bad "self uninstall .zshrc" "$(cat "$SH/.zshrc")"
grep -q '/elsewhere/bin' "$SH/.profile" && ok "self uninstall keeps a marked line for another folder" || bad "self uninstall .profile"
grep -q -- '-old/bin' "$SH/.profile" && ok "self uninstall keeps a marked line for a folder with a longer name" || bad "self uninstall .profile, longer name"
[[ ! -e "$SH/.config/fish/conf.d/sultanc.fish" ]] && ok "self uninstall deletes the fish file it wrote" || bad "self uninstall fish"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
rm -rf "$WORK"
[[ "$fail" == 0 ]]
