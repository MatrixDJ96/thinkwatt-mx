#!/usr/bin/env bash
# Install thinkwatt-mx on this machine, or remove it: the service and the patched drivers, their
# systemd units, the bus and polkit policy, and the Plasma applet. It starts none of the units.
#
# Usage: scripts/install.sh [--applet | --uninstall]
#   (no argument)  install everything; kmods/build.sh must have run first
#   --applet       only the applet and its place in the panel, run as the desktop user
#   --uninstall    stop and remove everything installed; the tree stays
#
# Exit status: 0 the system is in the requested state, 1 a step refused.

set -euo pipefail

# --- Paths and names ---

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
readonly HERE
readonly PREFIX=/usr/local/libexec/thinkwatt-mx
readonly MODULE_PATTERN="${PREFIX}/kmods(/.*)?"
readonly UNIT_DIR=/etc/systemd/system
readonly UNITS=(thinkwatt-mx-kmods.service thinkwatt-mx.service)
readonly UPDATE_UNIT=thinkwatt-mx-update.service
readonly RECORD=$PREFIX/installed
readonly BUS_POLICY=/etc/dbus-1/system.d/io.github.matrixdj96.ThinkwattMX.conf
readonly ACTION=io.github.matrixdj96.ThinkwattMX.set
readonly ACTIONS=/etc/polkit-1/actions/io.github.matrixdj96.ThinkwattMX.policy
readonly RULES=/etc/polkit-1/rules.d/50-thinkwatt-mx.rules
readonly APPLET_ID=io.github.matrixdj96.thinkwattmx
readonly APPLETSRC=$HOME/.config/plasma-org.kde.plasma.desktop-appletsrc

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

# --- Service and drivers ---

# Piped into `grep -q`, semanage dies of SIGPIPE and pipefail hides the match: read it first.
has_module_label() {
    local listing
    listing=$(sudo semanage fcontext -l -C)
    grep -qF "$MODULE_PATTERN " <<< "$listing"
}

# Root runs these files, so they are copied where only root writes, in the tree's layout
# (bin/, kmods/<release>/) so swap.sh finds the drivers the same way in both.
# The previous copies go first: a release no longer built must not stay loadable.
install_copies() {
    local release

    sudo rm -rf "$PREFIX"
    sudo install -d -m 0755 "$PREFIX/bin" "$PREFIX/kmods"
    sudo install -m 0755 "$HERE/bin/thinkwatt-mx-update" "$HERE/kmods/swap.sh" "$PREFIX/bin/"

    sed "s|@VERSION@|$version|" "$HERE/bin/thinkwatt-mxd" \
        | sudo install -m 0755 /dev/stdin "$PREFIX/bin/thinkwatt-mxd"

    for release in "$HERE"/kmods/[0-9]*/; do
        release=$(basename "$release")
        sudo install -d -m 0755 "$PREFIX/kmods/$release"
        sudo install -m 0644 "$HERE/kmods/$release"/*.ko "$PREFIX/kmods/$release/"
    done

    if ! has_module_label; then
        sudo semanage fcontext -a -t modules_object_t "$MODULE_PATTERN"
    fi

    sudo restorecon -R "$PREFIX"

    printf 'OK:   service and drivers copied to %s\n' "$PREFIX"
}

remove_copies() {
    sudo rm -rf "$PREFIX"

    if has_module_label; then
        sudo semanage fcontext -d "$MODULE_PATTERN"
    fi

    printf 'OK:   copies and their label removed\n'
}

# --- Units ---

# The update unit is installed, never enabled. A failed run of it stays on record until reset,
# and this install supersedes it.
install_units() {
    local unit

    for unit in "${UNITS[@]}" "$UPDATE_UNIT"; do
        sed "s|@PREFIX@|$PREFIX|g" "$HERE/systemd/$unit" | sudo tee "$UNIT_DIR/$unit" > /dev/null
    done

    sudo systemctl daemon-reload
    sudo systemctl enable "${UNITS[@]}"

    if systemctl is-failed --quiet "$UPDATE_UNIT"; then
        sudo systemctl reset-failed "$UPDATE_UNIT"
    fi

    printf 'OK:   units installed and enabled, not started\n'
}

remove_units() {
    local unit

    sudo systemctl disable --now "${UNITS[@]}" 2> /dev/null || true

    for unit in "${UNITS[@]}" "$UPDATE_UNIT"; do
        sudo rm -f "$UNIT_DIR/$unit"
    done

    sudo systemctl daemon-reload

    printf 'OK:   units removed\n'
}

# --- Bus and polkit policy ---

# sudo tee, because the rules directory is root:polkitd 750; restorecon, because tee keeps the
# process's label. polkitd registers the action at once; the bus policy is proven by the service.
install_policy() {
    sudo tee "$BUS_POLICY" < "$HERE/policy/io.github.matrixdj96.ThinkwattMX.conf" > /dev/null
    sudo tee "$ACTIONS" < "$HERE/policy/io.github.matrixdj96.ThinkwattMX.policy" > /dev/null
    sudo tee "$RULES" < "$HERE/policy/50-thinkwatt-mx.rules" > /dev/null
    sudo restorecon "$BUS_POLICY" "$ACTIONS" "$RULES"

    if ! pkaction --action-id "$ACTION" > /dev/null 2>&1; then
        fail "polkit did not register $ACTION from $ACTIONS"
    fi

    printf 'OK:   bus policy, polkit action and rule installed\n'
}

remove_policy() {
    sudo rm -f "$BUS_POLICY" "$ACTIONS" "$RULES"
    printf 'OK:   bus policy, polkit action and rule removed\n'
}

# --- Panel configuration ---

# Prints "containment tray_applet" for the first panel holding a system tray.
panel_with_tray() {
    awk -F'[][]' '
        /^\[Containments\]\[[0-9]+\]\[Applets\]\[[0-9]+\]$/ { containment = $4; applet = $8 }
        /^plugin=org\.kde\.plasma\.systemtray$/ { print containment, applet; exit }
    ' "$APPLETSRC"
}

# Sets containment and tray from panel_with_tray, or fails.
find_tray_panel() {
    read -r containment tray <<< "$(panel_with_tray)"

    if [ -z "$tray" ]; then
        fail "no panel with a system tray in $APPLETSRC"
    fi
}

# Prints this applet's number directly in that containment, or nothing. The number is cleared on
# every group header, so an instance nested in the system tray is never taken for the panel's.
applet_number() {
    local containment=$1

    awk -F'[][]' -v want="$containment" '
        /^\[/ { applet = "" }
        $0 ~ "^\\[Containments\\]\\[" want "\\]\\[Applets\\]\\[[0-9]+\\]$" { applet = $8 }
        /^plugin=io\.github\.matrixdj96\.thinkwattmx$/ { if (applet != "") { print applet; exit } }
    ' "$APPLETSRC"
}

# Removes an applet's configuration groups. kwriteconfig cannot delete a group tree, and a group
# left behind is a hidden second instance that nothing removes.
drop_applet_groups() {
    local containment=$1 number=$2 staged

    staged=$(mktemp "$APPLETSRC.XXXXXX")

    awk -v head="[Containments][$containment][Applets][$number]" '
        /^\[/ { inside = ($0 == head || index($0, head "[") == 1) }
        !inside { print }
    ' "$APPLETSRC" > "$staged"

    mv "$staged" "$APPLETSRC"
}

applet_order() {
    kreadconfig6 --file "$APPLETSRC" --group Containments --group "$1" --group General \
        --key AppletOrder
}

# Prints the containment's AppletOrder without that applet number, one number per line.
applet_order_without() {
    applet_order "$1" | tr ';' '\n' | grep -vxF "$2"
}

write_applet_order() {
    kwriteconfig6 --file "$APPLETSRC" --group Containments --group "$1" --group General \
        --key AppletOrder "$2"
}

# --- Applet ---

# Through the session's unit: a shell started any other way leaves it, and the unit's
# Restart=on-failure no longer covers it. The stop waits for the shell, or ends a hung one.
stop_plasmashell() {
    systemctl --user stop plasma-plasmashell.service
}

start_plasmashell() {
    systemctl --user start plasma-plasmashell.service
}

applet_installed() {
    grep -qxF "$APPLET_ID" <<< "$(kpackagetool6 --type Plasma/Applet --list 2> /dev/null)"
}

remove_applet() {
    local containment=$1 number order

    number=$(applet_number "$containment")
    stop_plasmashell

    if [ -n "$number" ]; then
        order=$(applet_order_without "$containment" "$number" | paste -sd';' - || true)
        write_applet_order "$containment" "$order"
        drop_applet_groups "$containment" "$number"
    fi

    if applet_installed; then
        kpackagetool6 --type Plasma/Applet --remove "$APPLET_ID"
    fi

    start_plasmashell
    printf 'OK:   applet removed from the panel\n'
}

# The applet goes in the panel, since the tray gives every applet a square cell. The scripting
# API only appends, so a first placement adds the widget, then moves it after the tray in
# AppletOrder with the shell down. A later run leaves an applet moved by hand where it is.
install_applet() {
    local containment=$1 tray=$2 placed=yes number order

    if applet_installed; then
        kpackagetool6 --type Plasma/Applet --upgrade "$HERE/widget/package"
    else
        kpackagetool6 --type Plasma/Applet --install "$HERE/widget/package"
    fi

    if [ -z "$(applet_number "$containment")" ]; then
        placed=no
        qdbus-qt6 org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript \
            "panelById($containment).addWidget(\"$APPLET_ID\")" > /dev/null
        sleep 2
    fi

    number=$(applet_number "$containment")
    if [ -z "$number" ]; then
        fail "the panel did not accept $APPLET_ID"
    fi

    stop_plasmashell

    if [ "$placed" = no ]; then
        order=$(applet_order_without "$containment" "$number" \
            | sed "s/^$tray\$/$tray;$number/" | paste -sd';' - || true)
        write_applet_order "$containment" "$order"
    fi

    start_plasmashell
    printf 'OK:   applet %s in panel %s, order %s\n' "$number" "$containment" \
        "$(applet_order "$containment")"
}

# --- Main: the applet alone, or the removal ---

case "${1:-}" in
    --applet)
        find_tray_panel
        install_applet "$containment" "$tray"
        exit 0
        ;;
    --uninstall)
        read -r containment _ <<< "$(panel_with_tray)"
        remove_applet "$containment"
        remove_units
        remove_copies
        remove_policy
        printf 'OK: units, copies, policy and applet removed; the tree stays\n'
        exit 0
        ;;
esac

# --- Main: the install ---

if [ ! -f "$HERE/kmods/$(uname -r)/amd-pmf.ko" ]; then
    fail "no patched drivers for $(uname -r): run kmods/build.sh first"
fi

# Run by root, this is the updater: the applet goes to the user the first install recorded.
if [ "$(id -u)" = 0 ]; then
    user=$(sed -n 's/^user=//p' "$RECORD" 2> /dev/null || true)
    if [ -z "$user" ]; then
        fail "no user in $RECORD: the first install is run by the desktop user"
    fi
else
    user=$(id -un)
    find_tray_panel
fi

version=$(sed -n 's/.*"Version": "\([^"]*\)".*/\1/p' "$HERE/widget/package/metadata.json")

# The release tag this tree is, -dirty with changes to tracked files, or nothing: the updater
# rebuilds only a clean release.
release=$(git -C "$HERE" describe --tags --exact-match --dirty 2> /dev/null || true)

"$HERE/widget/build-locale.sh" --compile
install_copies
install_units
install_policy

if [ "$(id -u)" = 0 ]; then
    uid=$(id -u "$user")
    runuser -u "$user" -- env HOME="$(getent passwd "$user" | cut -d: -f6)" \
        XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
        "$HERE/scripts/install.sh" --applet
else
    install_applet "$containment" "$tray"
fi
# Written last, so a record means a complete install.
printf 'user=%s\nversion=%s\nrelease=%s\n' "$user" "$version" "$release" \
    | sudo tee "$RECORD" > /dev/null

printf 'OK: v%s installed from %s for %s; nothing started\n' "$version" "$HERE" "$user"
