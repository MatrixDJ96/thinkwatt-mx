#!/usr/bin/env bash
# Load the patched amd_pmf and thinkpad_acpi in place of the in-tree drivers, for the running
# kernel. thinkwatt-mx-kmods.service runs it at boot; how it works is in docs/kernel.md.
#
# Usage: sudo kmods/swap.sh
#   from the tree it loads kmods/<release>/; installed as bin/swap.sh, the kmods/<release>/
#   beside that bin/
#
# Exit status: 0 both patched modules are the ones loaded, 1 a copy is missing for this kernel
# or a module refused to unload or load; a copy that refused leaves the in-tree module loaded.

set -euo pipefail

# --- Configuration ---

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
readonly HERE
RELEASE=$(uname -r)
readonly RELEASE
DIR=$(dirname "$HERE")/kmods/$RELEASE
readonly DIR
readonly PPD=net.hadess.PowerProfiles
readonly PPD_PATH=/net/hadess/PowerProfiles

# --- Helpers ---

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

# Whether the loaded <module> is built from the sources of <file>. The in-tree amd_pmf, and a
# module not loaded, have no srcversion.
is_current() {
    local module=$1 file=$2 loaded

    loaded=$(cat "/sys/module/$module/srcversion" 2> /dev/null) || return 1
    [ "$loaded" = "$(modinfo -F srcversion "$file")" ]
}

# Loads <file> as <module> with <args>, unloading whatever else is loaded under that name.
# A copy that refuses to load gives its place back to the in-tree module, and the call fails.
swap() {
    local module=$1 file=$2 args=${3:-}

    if is_current "$module" "$file"; then
        printf 'OK:   %s already current\n' "$module"
        return 0
    fi

    if [ -d "/sys/module/$module" ]; then
        if ! rmmod "$module"; then
            printf 'FAIL: %s refused to unload\n' "$module" >&2
            return 1
        fi
    fi

    # shellcheck disable=SC2086  # args is a list of name=value words
    if ! insmod "$file" $args; then
        if modprobe "$module"; then
            printf 'FAIL: %s refused to load: the in-tree %s is back\n' "$file" "$module" >&2
        else
            printf 'FAIL: %s refused to load, and so did the in-tree %s\n' "$file" "$module" >&2
        fi
        return 1
    fi

    printf 'OK:   %s loaded from %s\n' "$module" "$file"
}

# The options modprobe would pass to <module>, from modprobe.d and the kernel command line:
# insmod takes only the arguments it is given.
module_args() {
    modprobe -c | awk -v module="$1" '$1 == "options" && $2 == module {
        for (i = 3; i <= NF; i++) printf "%s ", $i
    }'
}

# Sets the profile daemon's profile and returns once TuneD has applied it, 30 s at most. The
# listener gets half a second to subscribe, or the signal could come before it.
# A profile left wrong is reported and does not stop the drivers.
switch_profile() {
    timeout 30 busctl wait --quiet com.redhat.tuned /Tuned com.redhat.tuned.control \
        profile_changed &
    local waiter=$!

    sleep 0.5
    busctl set-property "$PPD" "$PPD_PATH" "$PPD" ActiveProfile s "$1" \
        || printf 'FAIL: the profile daemon refused %s\n' "$1" >&2

    if ! wait "$waiter"; then
        printf 'FAIL: TuneD did not apply %s within 30 s\n' "$1" >&2
    fi
}

# --- Main flow ---

for file in "$DIR/amd-pmf.ko" "$DIR/thinkpad_acpi.ko"; do
    if [ ! -f "$file" ]; then
        fail "$file is missing: run kmods/build.sh, then scripts/install.sh"
    fi
done

# Both drivers start on balanced, so the reload runs on balanced and the profile in force comes
# back afterwards, on success or refusal. At boot the daemon is not up yet, and asking the bus
# for it would wait out the activation timeout.
wanted=

if systemctl is-active --quiet tuned-ppd && ! { is_current amd_pmf "$DIR/amd-pmf.ko" \
    && is_current thinkpad_acpi "$DIR/thinkpad_acpi.ko"; }; then
    wanted=$(busctl get-property "$PPD" "$PPD_PATH" "$PPD" ActiveProfile \
        | tr -d '"' | awk '{ print $2 }') || wanted=
fi

if [ -n "$wanted" ] && [ "$wanted" != balanced ]; then
    switch_profile balanced
    trap 'switch_profile "$wanted"' EXIT
fi

# amdxdna holds amd_pmf: it goes out for the swap and comes back whatever the outcome.
removed_xdna=

if [ -d /sys/module/amdxdna ] && ! is_current amd_pmf "$DIR/amd-pmf.ko"; then
    if ! rmmod amdxdna; then
        fail "amdxdna refused to unload"
    fi
    removed_xdna=yes
fi

swapped=yes
swap amd_pmf "$DIR/amd-pmf.ko" "$(module_args amd_pmf)" || swapped=

if [ -n "$removed_xdna" ]; then
    if ! modprobe amdxdna; then
        fail "amdxdna refused to load again"
    fi
fi

if [ -z "$swapped" ]; then
    exit 1
fi

swap thinkpad_acpi "$DIR/thinkpad_acpi.ko" "$(module_args thinkpad_acpi)" || exit 1
