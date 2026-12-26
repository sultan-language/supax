#!/usr/bin/env bash
# يثبت sultanc والمكتبة القياسية وسوباكس في بيت سوباكس (~/.supax):
#   ~/.supax/bin/sultanc
#   ~/.supax/bin/supax
#   ~/.supax/lib/sultanc/library
#
# Installs sultanc, its standard library and Supax into the Supax home (~/.supax).
#
#   tools/install.sh [path/to/sultanc-checkout] [--no-modify-path]   (default: ../sultanc)
#
# The SultanC checkout must already be built (./build.sh), so that
# <checkout>/build/sultanc exists. Set SUPAX_HOME to install elsewhere.
#
# An earlier Supax builds this one: $SUPAX, else the released one the checkout's
# build downloaded (<checkout>/build/packages/supax), else the one on PATH.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECKOUT_ARG="$ROOT/../sultanc"
for arg in "$@"; do [[ "$arg" != --* ]] && CHECKOUT_ARG="$arg"; done
CHECKOUT="$(cd "$CHECKOUT_ARG" && pwd)"
HOME_DIR="${SUPAX_HOME:-$HOME/.supax}"
BIN="$HOME_DIR/bin"
LIB="$HOME_DIR/lib/sultanc"

if [[ ! -x "$CHECKOUT/build/sultanc" ]]; then
    echo "لم يُعثر على $CHECKOUT/build/sultanc؛ ابنِ المترجم أولا: (cd $CHECKOUT && ./build.sh)" >&2
    echo "not found: $CHECKOUT/build/sultanc; build the compiler first: (cd $CHECKOUT && ./build.sh)" >&2
    exit 1
fi
if [[ ! -d "$CHECKOUT/library/std" ]]; then
    echo "not found: $CHECKOUT/library/std" >&2
    exit 1
fi

EARLIER="${SUPAX:-$CHECKOUT/build/packages/supax}"
[[ -n "${SUPAX:-}" || -x "$EARLIER" ]] || EARLIER="$(command -v supax || true)"
if [[ -z "$EARLIER" ]]; then
    echo "لا يوجد سوباكس سابق يبني هذا؛ عيّن SUPAX" >&2
    echo "no earlier Supax to build this one with: set SUPAX" >&2
    exit 1
fi

mkdir -p "$BIN" "$LIB"

# Replace each file through a temporary name so a running copy is never overwritten in place.
install_file() {
    cp "$1" "$2.tmp.$$"
    chmod 755 "$2.tmp.$$"
    mv -f "$2.tmp.$$" "$2"
}

install_file "$CHECKOUT/build/sultanc" "$BIN/sultanc"
rm -rf "$LIB/library.tmp.$$"
cp -R "$CHECKOUT/library" "$LIB/library.tmp.$$"
# The packages the library takes from the index go with it, in library/vendor/,
# and its package graph names them there, as in the release's archive.
GRAPH="$LIB/library.tmp.$$/package-graph.toml"
if [[ -f "$GRAPH" ]]; then
    package=""
    while IFS= read -r line; do
        case "$line" in
            'id = "'*) package="${line#id = \"}"; package="${package%\"}" ;;
            'source_root = "../'*)
                sources="${line#source_root = \"}"; sources="${sources%\"}"
                vendored="$LIB/library.tmp.$$/vendor/$package"
                mkdir -p "$vendored"
                cp -R "$CHECKOUT/library/$(dirname "$sources")/." "$vendored"
                rm -rf "$vendored/.git" "$vendored/.github" "$vendored/tests" "$vendored/build"
                line="source_root = \"vendor/$package/$(basename "$sources")\"" ;;
        esac
        printf '%s\n' "$line"
    done < "$GRAPH" > "$GRAPH.new"
    mv "$GRAPH.new" "$GRAPH"
fi
rm -rf "$LIB/library"
mv "$LIB/library.tmp.$$" "$LIB/library"

# Build Supax with the installed compiler: this also proves that the installed
# sultanc finds its standard library on its own.
(cd "$ROOT" && env -u SULTANC_STD SULTANC="$BIN/sultanc" SUPAX_HOME="$HOME_DIR" "$EARLIER" build --release --locked)
install_file "$ROOT/build/bin/supax" "$BIN/supax"

# The release's install script keeps each release in ~/.supax/versions/<version>
# and puts ~/.supax/current/bin on PATH, where `current` names one of them. Where
# it was used, this build becomes a version of its own there, `local`, and the
# current one; otherwise the release would still be the one that runs.
if [[ -L "$HOME_DIR/current" ]]; then
    PREVIOUS="$(readlink "$HOME_DIR/current")"
    mkdir -p "$HOME_DIR/versions/local"
    ln -sfn ../../bin "$HOME_DIR/versions/local/bin"
    ln -sfn ../../lib/sultanc/library "$HOME_DIR/versions/local/library"
    if [[ "$PREVIOUS" != "versions/local" ]]; then
        ln -sfn versions/local "$HOME_DIR/current"
        echo "current: versions/local; to go back: ln -sfn \"$PREVIOUS\" \"$HOME_DIR/current\""
    fi
fi

echo "sultanc: $("$BIN/sultanc" --version | head -1)"
echo "supax:   $("$BIN/supax" --version)"
echo "installed in $HOME_DIR"

# Put ~/.supax/bin on PATH for every new terminal, as rustup does: write an env
# file, and source it from the shell profiles. Each step is skipped when it is
# already done, so running the installer again changes nothing.
# Pass --no-modify-path (or set SUPAX_NO_MODIFY_PATH=1) to skip this.
ENV_FILE="$HOME_DIR/env"
cat > "$ENV_FILE" <<ENVEOF
# Added by the Supax installer.
case ":\${PATH}:" in
    *":$BIN:"*) ;;
    *) export PATH="$BIN:\$PATH" ;;
esac
ENVEOF

modify_path=1
for arg in "$@"; do [[ "$arg" == "--no-modify-path" ]] && modify_path=0; done
[[ "${SUPAX_NO_MODIFY_PATH:-0}" == 1 ]] && modify_path=0

if [[ "$modify_path" == 1 ]]; then
    line=". \"$ENV_FILE\""
    profiles=("$HOME/.zshenv" "$HOME/.profile")
    [[ -f "$HOME/.bashrc" ]] && profiles+=("$HOME/.bashrc")
    [[ -f "$HOME/.bash_profile" ]] && profiles+=("$HOME/.bash_profile")
    for profile in "${profiles[@]}"; do
        if [[ -f "$profile" ]] && grep -qF "$ENV_FILE" "$profile"; then
            continue
        fi
        printf '\n%s\n' "$line" >> "$profile"
        echo "PATH: added to $profile"
    done
fi

case ":$PATH:" in
    *":$BIN:"*) ;;
    *)
        echo
        echo "افتح نافذة طرفية جديدة، أو شغّل هذا السطر في النافذة الحالية:"
        echo "Open a new terminal, or run this in the current one:"
        echo
        echo "    . \"$ENV_FILE\""
        ;;
esac
