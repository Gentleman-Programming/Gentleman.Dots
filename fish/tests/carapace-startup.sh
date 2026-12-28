#!/bin/sh
set -eu

cd "$(dirname "$0")/../.."
FISH_BIN=$(command -v fish)
NIX_INSTANTIATE=$(command -v nix-instantiate)
if [ -z "$FISH_BIN" ] || [ -z "$NIX_INSTANTIATE" ]; then
  printf 'fish and nix-instantiate are required\n' >&2
  exit 1
fi
if ! command -v jq >/dev/null 2>&1; then
  printf 'jq is required\n' >&2
  exit 1
fi

# The fixture forces the Linux branch so macOS Homebrew is never invoked.
if [ -x /home/linuxbrew/.linuxbrew/bin/brew ]; then
  printf 'startup fixture requires the Linuxbrew path to be absent or non-executable\n' >&2
  exit 1
fi

TEMP_ROOT=$(mktemp -d)
trap 'rm -rf "$TEMP_ROOT"' EXIT

HOME_DIR="$TEMP_ROOT/home"
CONFIG_DIR="$HOME_DIR/.config/fish"
INIT_JSON="$TEMP_ROOT/init.json"
DRIVER="$TEMP_ROOT/driver.fish"
STDOUT_FILE="$TEMP_ROOT/stdout"
STDERR_FILE="$TEMP_ROOT/stderr"

mkdir -p "$CONFIG_DIR/themes"
: > "$CONFIG_DIR/themes/gentleman-cute.fish"

assert_eq() {
  if [ "$1" != "$2" ]; then
    printf 'assertion failed: %s\nexpected: %s\nactual: %s\n' "$3" "$1" "$2" >&2
    exit 1
  fi
}

assert_file_contains() {
  if ! grep -Fq -- "$2" "$1"; then
    printf 'assertion failed: %s\nmissing: %s\n' "$3" "$2" >&2
    exit 1
  fi
}

# Evaluate the real Fish startup hook defined by fish.nix with a disposable HOME.
if ! env -i HOME="$HOME_DIR" PATH="/usr/bin:/bin" TMPDIR="$TEMP_ROOT" \
  "$NIX_INSTANTIATE" --eval --strict --json --expr \
  '((import ./fish.nix) { pkgs = {}; }).programs.fish.interactiveShellInit' \
  > "$INIT_JSON" 2> "$STDERR_FILE" < /dev/null; then
  printf 'assertion failed: Nix evaluation of fish.nix interactiveShellInit failed\n' >&2
  cat "$STDERR_FILE" >&2
  exit 1
fi
if [ -s "$STDERR_FILE" ]; then
  printf 'assertion failed: Nix evaluation wrote to stderr\n' >&2
  cat "$STDERR_FILE" >&2
  exit 1
fi

# Minimal setup stubs keep the real hook offline and deterministic while
# exercising Carapace's --list and _carapace entry points.
cat > "$DRIVER" <<'SETUP'
function fisher; end
function uname; echo Linux; end
function tty; end
function starship; echo true; end
function zoxide; echo true; end
function atuin; echo true; end
function fzf; echo true; end
function fish_vi_key_bindings; end
function clear; end
function carapace
    switch $argv
        case --list
            echo 'example: fixture listing'
        case _carapace
            echo 'complete -c carapace-startup-fixture -l fixture-option'
        case '*'
            return 1
    end
end
SETUP
jq -r . "$INIT_JSON" >> "$DRIVER"
cat >> "$DRIVER" <<'PROBE'
complete --do-complete 'carapace-startup-fixture --f'
printenv CARAPACE_BRIDGES
PROBE

set +e
env -i HOME="$HOME_DIR" PATH="/usr/bin:/bin" TERM="xterm-256color" \
  TMPDIR="$TEMP_ROOT" HERDR_ENV="fixture" \
  "$FISH_BIN" --no-config --interactive -c "$(cat "$DRIVER")" \
  > "$STDOUT_FILE" 2> "$STDERR_FILE" < /dev/null
startup_status=$?
set -e

# The hook still loads Carapace and exports its bridges.
assert_eq '0' "$startup_status" 'Interactive startup exits successfully'
assert_eq '' "$(cat "$STDERR_FILE")" 'Interactive startup writes nothing to stderr'
assert_file_contains "$STDOUT_FILE" '--fixture-option' 'Carapace _carapace hook registers completions'
assert_file_contains "$STDOUT_FILE" 'zsh,fish,bash,inshellisense' 'CARAPACE_BRIDGES is exported'
assert_eq "$(cat <<'EXPECTED'
⚠️  Homebrew not found. Install it with:
   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
--fixture-option
zsh,fish,bash,inshellisense
EXPECTED
)" "$(cat "$STDOUT_FILE")" 'Interactive startup output is unchanged'

# Legacy generation branches must not create completion files or a marker.
# Fish itself may create an ordinary empty completions directory.
if [ -d "$CONFIG_DIR/completions" ]; then
  artifacts=$(find "$CONFIG_DIR/completions" -mindepth 1 -print)
  if [ -n "$artifacts" ]; then
    printf 'assertion failed: startup generated Fish completion artifacts\n%s\n' "$artifacts" >&2
    exit 1
  fi
fi

printf 'fish carapace startup tests passed\n'
