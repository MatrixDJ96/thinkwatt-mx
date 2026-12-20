#!/usr/bin/env bash
# Run every gate of the tree: line width, shell lint and format, Python lint, the applet's
# translations and the fan curve test. Setup is in CONTRIBUTING.md.
#
# Usage: scripts/check.sh [--self-test]
#   (no argument)  run the gates over the tree
#   --self-test    feed the linters, this script's width guard and the locale gate known-bad
#                  input and require each to refuse it
#
# Exit status: 0 every gate green, 1 one of them is not.

set -euo pipefail

# --- Setup ---

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
readonly HERE
cd "$HERE"

failures=0

# --- Helpers ---

# Runs <command> as the gate <name>, printing its output only when it fails.
gate() {
    local name=$1 output

    shift

    if output=$("$@" 2>&1); then
        printf 'OK:   %s\n' "$name"
        return 0
    fi

    printf 'FAIL: %s\n' "$name" >&2
    printf '%s\n' "$output" | sed 's/^/      /' >&2

    failures=$((failures + 1))
}

# Lists the lines of <files> over 100 columns, and fails if there is one.
too_wide() {
    awk 'length > 100 { print FILENAME ":" FNR ": " length " columns, the limit is 100" }' "$@" \
        | grep . && return 1

    return 0
}

# --- Self-test ---

self_test() {
    bad=$(mktemp --suffix=.sh)
    copy=$(mktemp -d)

    trap 'rm -rf "$bad" "$copy"' EXIT
    printf '#!/usr/bin/env bash\nif [ $undefined == x ]\nthen\n  echo $1\nfi\n' > "$bad"

    if shellcheck --severity=warning "$bad" > /dev/null 2>&1; then
        printf 'FAIL: self-test, shellcheck accepted bad input\n' >&2
        exit 1
    fi

    if shfmt -d -i 4 -ci -bn -sr "$bad" > /dev/null 2>&1; then
        printf 'FAIL: self-test, shfmt accepted malformed input\n' >&2
        exit 1
    fi

    printf 'import os\nprint(undefined)\n' > "$bad"
    if ruff check --no-cache "$bad" > /dev/null 2>&1; then
        printf 'FAIL: self-test, ruff accepted an unused import and an undefined name\n' >&2
        exit 1
    fi

    printf '%s\n' "$(printf 'x%.0s' {1..101})" > "$bad"
    if too_wide "$bad" > /dev/null 2>&1; then
        printf 'FAIL: self-test, too_wide accepted a 101-column line\n' >&2
        exit 1
    fi

    # The locale gate reads widget/, so it runs on a fresh copy: first as it is, then broken.
    cp -R widget "$copy/"

    if ! "$copy/widget/build-locale.sh" --check > /dev/null 2>&1; then
        printf 'FAIL: self-test, the locale gate refused the tree catalogues\n' >&2
        exit 1
    fi

    while IFS='|' read -r what file script; do
        rm -rf "$copy/widget"
        cp -R widget "$copy/"
        sed -i "$script" "$copy/widget/$file"

        if "$copy/widget/build-locale.sh" --check > /dev/null 2>&1; then
            printf 'FAIL: self-test, the locale gate accepted %s\n' "$what" >&2
            exit 1
        fi
    done << 'EOF'
a broken catalogue|po/it.po|$a msgid "a"\nmsgstr "b
a fuzzy entry|po/it.po|s/^msgid "inactive"$/#, fuzzy\n&/
an obsolete entry|po/it.po|$a #~ msgid "a"\n#~ msgstr "b"
a string missing from the catalogue|package/contents/ui/main.qml|$a i18n("Not in any catalogue")
a string the QML dropped|package/contents/ui/main.qml|s/i18n("Update failed")/"Update failed"/
EOF

    printf 'OK:   self-test, linters, the width guard and the locale gate refuse bad input\n'
    exit 0
}

# --- Main flow ---

if [ ! -x .venv/bin/ruff ]; then
    printf 'FAIL: .venv/bin/ruff is missing; set up the venv as CONTRIBUTING.md describes\n' >&2
    exit 1
fi

PATH=$HERE/.venv/bin:$PATH

if [ "${1:-}" = --self-test ]; then
    self_test
fi

SKIP=(--exclude-dir=research --exclude-dir=.git --exclude-dir=.venv)
mapfile -t SHELL_FILES < <(grep -rls "${SKIP[@]}" '^#!/usr/bin/env bash' . | sort)
mapfile -t PYTHON_FILES < <(grep -rls "${SKIP[@]}" '^#!/usr/bin/env python3' . | sort)

printf 'shell files: %s, python files: %s\n' "${#SHELL_FILES[@]}" "${#PYTHON_FILES[@]}"

gate "line width" too_wide "${SHELL_FILES[@]}" "${PYTHON_FILES[@]}"
gate "shellcheck" shellcheck -x -P SCRIPTDIR --severity=warning "${SHELL_FILES[@]}"
gate "shfmt" shfmt -d -i 4 -ci -bn -sr "${SHELL_FILES[@]}"
gate "python lint" ruff check --no-cache "${PYTHON_FILES[@]}"
gate "widget locale" widget/build-locale.sh --check
gate "fan curve test" ./tests/fan_curve.py
gate "fan curve self-test" ./tests/fan_curve.py --self-test

if [ "$failures" -gt 0 ]; then
    printf 'FAIL: %s gates red\n' "$failures" >&2
    exit 1
fi

printf 'OK: all gates green\n'
