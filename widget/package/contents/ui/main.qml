// Panel applet of thinkwatt-mx: its figures in the panel line and in a popup, and boxes for the
// profile, CPU mode, GPU governor and fan level. What each entry does is in docs/usage.md, the
// service's interface in docs/dbus.md.
import QtQuick
import QtQuick.Layouts

import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.components as PlasmaComponents
import org.kde.plasma.extras as PlasmaExtras
import org.kde.plasma.workspace.dbus as DBus
import org.kde.kirigami as Kirigami

PlasmoidItem {
    id: root

    // --- Names and constants ---

    readonly property string service: "io.github.matrixdj96.ThinkwattMX"
    readonly property string objectPath: "/io/github/matrixdj96/ThinkwattMX"
    readonly property string unit: "thinkwatt-mx.service"
    readonly property string updateUnit: "thinkwatt-mx-update.service"
    readonly property string kmods: "thinkwatt-mx-kmods.service"
    readonly property string missing: "—"
    // The two dim levels this applet uses: a secondary line and a section title.
    readonly property real dimmed: 0.6
    readonly property real faint: 0.5

    // --- State ---

    property var figures: ({})
    property bool answered: false
    // performance+ was picked and waits for the profile to reach performance: the service
    // refuses a ceiling under any other profile.
    property bool wantCeiling: false
    property string latest: ""
    // The ceiling and fan level to write back once the restarted service is on the bus.
    property var restore: null

    // --- Derived state ---

    readonly property bool offered: latest !== "" && newer(latest, Plasmoid.metaData.version)
    // A unit not yet run since boot has checked nothing. Both keys are read on every pass: one
    // skipped while the map was still empty never wakes this binding when it arrives.
    readonly property bool driversMissing: {
        var checked = Number(plain(kmodsUnit.properties.ConditionTimestamp)) > 0;
        return plain(kmodsUnit.properties.ConditionResult) === false && checked;
    }
    readonly property bool updating: plain(updateState.properties.ActiveState) === "activating"
    readonly property bool updateFailed: plain(updateState.properties.ActiveState) === "failed"
    // A service older than 1.1.0 has no Version and reads as the missing mark.
    readonly property bool stale: answered && knob("Version") !== Plasmoid.metaData.version
    readonly property bool clamped: answered && plain(knobs.properties.LapMode) === true
    // From the service while it runs, from the profile daemon otherwise, in the kernel's names.
    readonly property string profile: answered ? knob("Profile") : daemonProfile
    readonly property string daemonProfile: {
        var name = plain(powerProfiles.properties.ActiveProfile);
        if (name === undefined || name === null) {
            return missing;
        }
        return String(name) === "power-saver" ? "low-power" : String(name);
    }
    readonly property bool ceilingOn: answered && Number(plain(knobs.properties.Ceiling)) > 0

    // --- D-Bus objects ---

    // The service owns its name only while it runs and nothing activates it on demand, so the
    // Service switch reads and writes the same thing.
    DBus.DBusServiceWatcher {
        id: watcher

        busType: DBus.BusType.System
        watchedService: root.service

        onRegisteredChanged: {
            // The updater starts the service once it has built the missing drivers.
            kmodsUnit.updateAll();

            if (registered) {
                knobs.updateAll();

                if (root.restore) {
                    if (root.restore.ceiling > 0) {
                        knobs.properties.Ceiling = root.restore.ceiling;
                    }

                    if (root.restore.fan !== "curve") {
                        knobs.properties.FanLevel = root.restore.fan;
                    }

                    root.restore = null;
                }
            } else {
                root.answered = false;
                root.figures = {};
            }
        }
    }

    // Written by assigning a key, which the module encodes from the introspected type. Not
    // `state`: in the representations, Item's state would shadow it.
    DBus.Properties {
        id: knobs

        busType: DBus.BusType.System
        service: root.service
        path: root.objectPath
        iface: root.service
    }

    // Written only by setProfile: the daemon's introspection lists no property, and a key
    // assignment the module cannot type crashes plasmashell.
    DBus.Properties {
        id: powerProfiles

        busType: DBus.BusType.System
        service: "net.hadess.PowerProfiles"
        path: "/net/hadess/PowerProfiles"
        iface: "net.hadess.PowerProfiles"
    }

    // systemd loads a unit when its object is read, so these answer before the first update.
    DBus.Properties {
        id: kmodsUnit

        busType: DBus.BusType.System
        service: "org.freedesktop.systemd1"
        path: "/org/freedesktop/systemd1/unit/thinkwatt_2dmx_2dkmods_2eservice"
        iface: "org.freedesktop.systemd1.Unit"
    }

    DBus.Properties {
        id: updateState

        busType: DBus.BusType.System
        service: "org.freedesktop.systemd1"
        path: "/org/freedesktop/systemd1/unit/thinkwatt_2dmx_2dupdate_2eservice"
        iface: "org.freedesktop.systemd1.Unit"
    }

    // The daemon's map is read whole once and then moves on PropertiesChanged.
    Component.onCompleted: powerProfiles.updateAll()

    // --- Timers ---

    // The release check: at start and once a day, well inside GitHub's anonymous limit.
    Timer {
        interval: 24 * 60 * 60 * 1000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.checkRelease()
    }

    // systemd sends property signals only to a client that called Subscribe(), so the units
    // are polled while the popup is open.
    Timer {
        interval: 2000
        running: root.expanded
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            kmodsUnit.updateAll();
            updateState.updateAll();
        }
    }

    // The figures; the service's properties too while the popup is open, as a safety net.
    Timer {
        interval: Plasmoid.configuration.interval
        running: watcher.registered
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            root.readFigures();

            if (root.expanded) {
                knobs.updateAll();
            }
        }
    }

    // --- performance+ ---

    onProfileChanged: pursueCeiling()
    onAnsweredChanged: pursueCeiling()

    // A new target in the settings reaches an open ceiling at once, not at the next pick.
    Connections {
        target: Plasmoid.configuration

        function onSkinTargetChanged() {
            if (root.ceilingOn) {
                knobs.properties.Ceiling = Plasmoid.configuration.skinTarget;
            }
        }
    }

    // The daemon answers within a second: an intent unmet after 3 s is a write that did not
    // land, and it must not open the ceiling the next time the profile reaches performance.
    Timer {
        id: ceilingIntent

        interval: 3000
        onTriggered: root.wantCeiling = false
    }

    function pursueCeiling() {
        if (wantCeiling && answered && profile === "performance") {
            knobs.properties.Ceiling = Plasmoid.configuration.skinTarget;
            wantCeiling = false;
        }
    }

    // --- Reading values ---

    // The module hands every D-Bus value over as a typed wrapper with a `value` inside.
    function plain(wrapped) {
        if (wrapped !== null && typeof wrapped === "object" && wrapped.value !== undefined) {
            return wrapped.value;
        }
        return wrapped;
    }

    function reading(key) {
        if (!answered || figures[key] === undefined) {
            return missing;
        }
        return String(plain(figures[key]));
    }

    // `scale` turns the kernel's MHz into GHz; the decimal separator is the locale's.
    function number(key, decimals, scale) {
        if (!answered || figures[key] === undefined) {
            return missing;
        }
        return Number(plain(figures[key]) / scale).toLocaleString(Qt.locale(), "f", decimals);
    }

    function knob(key) {
        if (!answered || knobs.properties[key] === undefined) {
            return missing;
        }
        return String(plain(knobs.properties[key]));
    }

    // thinkpad_acpi reports the unregulated full speed as "disengaged".
    function fanLevel() {
        var level = reading("fan_level");
        if (level === "disengaged") {
            return i18n("(max)");
        }
        return i18n("(%1)", level);
    }

    // --- Calls ---

    function call(message, resolve) {
        DBus.SystemBus.asyncCall(message, resolve, function (reply) {
            console.warn(message.member + ": " + reply.error.message);
        });
    }

    function readFigures() {
        call({
            "service": service,
            "path": objectPath,
            "iface": service,
            "member": "ReadFigures"
        }, function (reply) {
            root.figures = reply.value;
            root.answered = true;
        });
    }

    function unitCommand(member, name, done) {
        call({
            "service": "org.freedesktop.systemd1",
            "path": "/org/freedesktop/systemd1",
            "iface": "org.freedesktop.systemd1.Manager",
            "member": member,
            "signature": "(ss)",
            "arguments": [name, "replace"]
        }, done || function () {});
    }

    function startUpdate() {
        unitCommand("StartUnit", updateUnit, function () {
            updateState.updateAll();
        });
    }

    function setProfile(name) {
        call({
            "service": powerProfiles.service,
            "path": powerProfiles.path,
            "iface": "org.freedesktop.DBus.Properties",
            "member": "Set",
            "signature": "(ssv)",
            "arguments": [powerProfiles.iface, "ActiveProfile", new DBus.variant(name)]
        }, function () {});
    }

    // The daemon calls low-power power-saver, and performance+ is its performance.
    function apiName(choice) {
        if (choice === "low-power") {
            return "power-saver";
        }
        return choice === "performance+" ? "performance" : choice;
    }

    // The drivers' unit takes the service with it, and the restart zeroes the ceiling and puts
    // the fan back on the curve: restore holds both for the watcher to write back.
    function restart() {
        restore = {"ceiling": Number(plain(knobs.properties.Ceiling)), "fan": knob("FanLevel")};
        unitCommand("RestartUnit", kmods);
    }

    // --- Release check ---

    // Whether tag vX.Y.Z is newer than version X.Y.Z.
    function newer(tag, version) {
        var a = tag.replace(/^v/, "").split(".");
        var b = String(version).split(".");

        for (var i = 0; i < Math.max(a.length, b.length); i++) {
            var step = (Number(a[i]) || 0) - (Number(b[i]) || 0);
            if (step !== 0) {
                return step > 0;
            }
        }

        return false;
    }

    function checkRelease() {
        var request = new XMLHttpRequest();

        request.onreadystatechange = function () {
            if (request.readyState === XMLHttpRequest.DONE && request.status === 200) {
                root.latest = JSON.parse(request.responseText).tag_name;
            }
        };

        request.open("GET", "https://api.github.com/repos/MatrixDJ96/thinkwatt-mx/releases/latest");
        request.send();
    }

    // --- Popup readings ---

    // A row holds a name and the sensor behind it; its value is a binding on its key, so a new
    // reading moves the labels instead of building every delegate again.
    FontMetrics {
        id: rowFont

        font: Kirigami.Theme.defaultFont
    }

    // As wide as the widest name, so the sensors line up down the popup.
    readonly property real nameColumn: {
        var width = 0;

        for (var i = 0; i < sections.length; i++) {
            for (var j = 0; j < sections[i].rows.length; j++) {
                width = Math.max(width, rowFont.advanceWidth(sections[i].rows[j].name));
            }
        }

        return width;
    }

    // What CPU and GPU share is the SoC's: one power and one skin budget covers both.
    readonly property var sections: {
        var out = [];

        if (Plasmoid.configuration.showSoc) {
            out.push({
                "title": i18n("SoC"),
                "rows": [{"name": i18n("Power"), "source": "amdgpu", "key": "soc_power"},
                         {"name": i18n("Fan"), "source": "EC", "key": "fan"},
                         {"name": i18n("Profile"), "source": "ACPI", "key": "profile"},
                         {"name": i18n("Lap mode"), "source": "DYTC", "key": "lapmode"}]
            });
        }

        if (Plasmoid.configuration.showCpu) {
            out.push({
                "title": i18n("CPU"),
                "rows": [{"name": i18n("Clock"), "source": "cpufreq", "key": "freq"},
                         {"name": i18n("Temp."), "source": "Tctl", "key": "tctl"},
                         {"name": i18n("Mode"), "source": "cpufreq", "key": "cpumode"},
                         {"name": i18n("Load"), "source": "procfs", "key": "cpu_busy"}]
            });
        }

        if (Plasmoid.configuration.showGpu) {
            out.push({
                "title": i18n("GPU"),
                "rows": [{"name": i18n("Clock"), "source": "sclk", "key": "gpu_freq"},
                         {"name": i18n("Temp."), "source": "edge", "key": "gpu_temp"},
                         {"name": i18n("Governor"), "source": "DPM", "key": "gpumode"},
                         {"name": i18n("Load"), "source": "DPM", "key": "gpu_busy"}]
            });
        }

        return out;
    }

    // The three figures on top, read by the same rule as a row's value.
    function tileValue(key) {
        if (key === "freq") {
            return number("freq", 2, 1000);
        }

        return number(key, 1, 1);
    }

    // Called from a row's text binding, so every property read here is a dependency of it.
    function rowValue(key) {
        switch (key) {
        case "soc_power":
            return answered ? i18n("%1 W", number("soc_power", 1, 1)) : missing;
        case "fan":
            if (!answered) {
                return missing;
            }
            // The service drops fan_rpm while a level change is in flight.
            if (figures["fan_rpm"] === undefined) {
                return fanLevel();
            }
            return i18n("%1 rpm %2", reading("fan_rpm"), fanLevel());
        case "profile":
            return ceilingOn ? "performance+" : profile;
        case "lapmode":
            if (!answered) {
                return missing;
            }
            return clamped ? i18n("active, firmware limits") : i18n("inactive");
        case "freq":
            return answered ? i18n("%1 GHz", number("freq", 2, 1000)) : missing;
        case "tctl":
            return answered ? i18n("%1 °C", number("tctl", 1, 1)) : missing;
        case "cpumode":
            return knob("CpuMode");
        case "cpu_busy":
            return answered && figures["cpu_busy"] !== undefined ? i18n("%1 %", reading("cpu_busy"))
                : missing;
        case "gpu_freq":
            return answered ? i18n("%1 MHz", reading("gpu_freq")) : missing;
        case "gpu_temp":
            return answered ? i18n("%1 °C", number("gpu_temp", 1, 1)) : missing;
        case "gpumode":
            return knob("GpuMode");
        case "gpu_busy":
            return answered ? i18n("%1 %", reading("gpu_busy")) : missing;
        }
        return missing;
    }

    // --- Panel line ---

    // One reading of the panel line, or with `sample` its widest possible text, which sizes the
    // applet so a changing digit never shoves the neighbours.
    function panelPart(key, sample) {
        function decimal(value, decimals) {
            return Number(value).toLocaleString(Qt.locale(), "f", decimals);
        }

        switch (key) {
        case "freq":
            return i18n("%1 GHz", sample ? decimal(8.88, 2) : number("freq", 2, 1000));
        case "tctl":
            return i18n("%1 °C", sample ? "888" : number("tctl", 0, 1));
        case "cpu_busy":
            return i18n("CPU %1 %", sample ? "100" : reading("cpu_busy"));
        case "soc_power":
            return i18n("%1 W", sample ? decimal(88.8, 1) : number("soc_power", 1, 1));
        case "gpu_freq":
            return i18n("GPU %1 MHz", sample ? "8888" : reading("gpu_freq"));
        case "gpu_temp":
            return i18n("GPU %1 °C", sample ? "888" : number("gpu_temp", 0, 1));
        case "gpu_busy":
            return i18n("GPU %1 %", sample ? "100" : reading("gpu_busy"));
        case "fan_rpm":
            return i18n("%1 rpm", sample ? "8888" : reading("fan_rpm"));
        case "fan_level":
            return sample ? i18n("(%1)", "auto") : fanLevel();
        case "profile":
            return sample ? "performance+" : rowValue("profile");
        }
        return "";
    }

    // An unset or unknown separator is the default dot, never readings run together.
    function panelSeparator(rich) {
        var symbol = Plasmoid.configuration.panelSeparator;
        var middle = symbol === "space" ? " " : ["·", "|", "/"].indexOf(symbol) >= 0 ? symbol : "·";
        var text = " " + middle + " ";

        // StyledText collapses a run of spaces, no-break ones included; &nbsp; keeps each.
        return rich ? text.replace(/ /g, "&nbsp;") : text;
    }

    function panelColor(key) {
        var colors = Plasmoid.configuration.panelColors;

        for (var i = 0; i < colors.length; i++) {
            if (colors[i].startsWith(key + "=")) {
                return colors[i].slice(key.length + 1);
            }
        }

        return "";
    }

    // `rich` colours each reading that has a colour of its own, except under lap mode, where
    // the whole line takes the warning colour.
    function panelText(sample, rich) {
        var keys = Plasmoid.configuration.panelItems;
        var parts = [];

        for (var i = 0; i < keys.length; i++) {
            var text = panelPart(keys[i], sample);
            if (text === "") {
                continue;
            }

            var colour = rich && !clamped ? panelColor(keys[i]) : "";
            parts.push(colour === "" ? text : "<font color=\"" + colour + "\">" + text + "</font>");
        }

        return parts.length > 0 ? parts.join(panelSeparator(rich)) : missing;
    }

    // --- Status and tooltip ---

    Plasmoid.status: clamped ? PlasmaCore.Types.ActiveStatus : PlasmaCore.Types.PassiveStatus
    toolTipMainText: i18n("ThinkWatt MX")
    toolTipSubText: clamped ? i18n("Lap mode active: the firmware limits apply")
        : offered ? i18n("New version available") : stale ? i18n("Service out of date")
        : driversMissing ? i18n("Update needed") : ""

    // --- Selector box ---

    // A pick assigns currentIndex, which breaks the binding that keeps the box on the reading:
    // it is bound again once the pick has been handed on.
    component Selector: PlasmaComponents.ComboBox {
        id: selector

        property string wanted: ""

        signal chosen(string choice)

        Layout.fillWidth: true
        displayText: wanted
        currentIndex: Math.max(0, model.indexOf(wanted))
        onActivated: {
            selector.chosen(selector.currentText);

            selector.currentIndex = Qt.binding(function () {
                return Math.max(0, selector.model.indexOf(selector.wanted));
            });
        }

        // Plasma's box steps on every wheel event, a touchpad scroll's zero-delta tail included:
        // a scroll across the popup would write the neighbouring value.
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.NoButton
            onWheel: wheel => wheel.accepted = true
        }
    }

    // --- Panel representation ---

    // The applet lives in the panel, not in the system tray, because the tray hands it a square
    // icon cell and ignores this width, which clips the readings into one another.
    compactRepresentation: MouseArea {
        // The widest reading, or the missing mark while no service answers; the icon's slot
        // counts only while it shows, since a centred row spreads an empty one.
        Layout.minimumWidth: widest.width + Kirigami.Units.smallSpacing * 2 + (badge.visible
            ? badge.implicitWidth + Kirigami.Units.smallSpacing : 0)
        Layout.preferredWidth: Layout.minimumWidth

        TextMetrics {
            id: widest

            font: panelLabel.font
            text: root.answered ? root.panelText(true, false) : root.missing
        }

        onClicked: root.expanded = !root.expanded

        RowLayout {
            anchors.centerIn: parent
            spacing: Kirigami.Units.smallSpacing

            // Breeze has update-low only from 22 px, whose margin matches the 16 px warning.
            Kirigami.Icon {
                id: badge

                readonly property bool warning: root.clamped || root.driversMissing

                visible: warning || root.stale || root.offered
                source: warning ? "dialog-warning" : "update-low"
                implicitWidth: warning ? Kirigami.Units.iconSizes.small
                    : Kirigami.Units.iconSizes.smallMedium
                implicitHeight: implicitWidth
            }

            PlasmaComponents.Label {
                id: panelLabel

                textFormat: Text.StyledText
                text: root.answered ? root.panelText(false, true) : root.missing
                color: root.clamped ? Kirigami.Theme.negativeTextColor : Kirigami.Theme.textColor
            }
        }
    }

    // --- Popup ---

    fullRepresentation: PlasmaExtras.Representation {
        Layout.minimumWidth: Kirigami.Units.gridUnit * 22
        Layout.minimumHeight: body.implicitHeight + Kirigami.Units.gridUnit * 3
        Layout.preferredHeight: Layout.minimumHeight

        collapseMarginsHint: true

        header: PlasmaExtras.PlasmoidHeading {
            contentItem: RowLayout {
                spacing: Kirigami.Units.largeSpacing

                Kirigami.Icon {
                    source: root.clamped ? "dialog-warning" : "cpu"
                    implicitWidth: Kirigami.Units.iconSizes.medium
                    implicitHeight: Kirigami.Units.iconSizes.medium
                }

                ColumnLayout {
                    spacing: 0

                    RowLayout {
                        spacing: Kirigami.Units.smallSpacing

                        PlasmaExtras.Heading {
                            level: 4
                            text: i18n("ThinkWatt MX")
                        }

                        PlasmaComponents.Label {
                            Layout.alignment: Qt.AlignBaseline
                            text: "v" + Plasmoid.metaData.version
                            opacity: root.dimmed
                        }
                    }

                    PlasmaComponents.Label {
                        text: root.answered
                            ? i18n("%1 · %2 threads", root.reading("model"), root.reading("cores"))
                            : root.missing
                        opacity: root.dimmed
                        font: Kirigami.Theme.smallFont
                    }
                }

                Item {
                    Layout.fillWidth: true
                }
            }
        }

        contentItem: Item {
            id: body

            implicitHeight: column.implicitHeight + Kirigami.Units.gridUnit * 2

            ColumnLayout {
                id: column

                anchors.fill: parent
                anchors.margins: Kirigami.Units.gridUnit
                spacing: Kirigami.Units.largeSpacing

                // A new release comes first: its install restarts a stale service and builds
                // missing drivers. Not InlineMessage, which drops its button under wrapped text.
                Rectangle {
                    id: notice

                    readonly property bool restarts: root.stale && !root.updateFailed
                        && !root.offered
                    readonly property bool warning: root.driversMissing && !root.offered
                        && !root.updating
                    readonly property color tone: root.updateFailed
                        ? Kirigami.Theme.negativeTextColor
                        : warning ? Kirigami.Theme.neutralTextColor : Kirigami.Theme.activeTextColor

                    Layout.fillWidth: true
                    implicitHeight: noticeRow.implicitHeight + Kirigami.Units.largeSpacing * 2
                    visible: root.updating || root.updateFailed || root.offered || root.stale
                        || root.driversMissing
                    radius: Kirigami.Units.cornerRadius
                    color: Qt.rgba(tone.r, tone.g, tone.b, 0.2)
                    border.color: tone

                    RowLayout {
                        id: noticeRow

                        anchors.fill: parent
                        anchors.margins: Kirigami.Units.largeSpacing
                        spacing: Kirigami.Units.largeSpacing

                        Kirigami.Icon {
                            source: root.updateFailed ? "dialog-error"
                                : notice.warning ? "dialog-warning" : "update-low"
                            implicitWidth: Kirigami.Units.iconSizes.smallMedium
                            implicitHeight: implicitWidth
                        }

                        PlasmaComponents.Label {
                            Layout.fillWidth: true
                            wrapMode: Text.WordWrap
                            text: root.updating ? i18n("Updating…")
                                : root.updateFailed ? i18n("Update failed")
                                : root.offered ? i18n("New version available")
                                : root.stale ? i18n("Service out of date")
                                : i18n("Update needed")
                        }

                        PlasmaComponents.Button {
                            visible: !root.updating
                            icon.name: root.updateFailed || notice.restarts ? "view-refresh"
                                : "system-software-update"
                            text: root.updateFailed ? i18n("Retry")
                                : notice.restarts ? i18n("Restart")
                                : i18n("Update")
                            onClicked: notice.restarts ? root.restart() : root.startUpdate()

                            PlasmaComponents.ToolTip.text: root.updateFailed
                                ? "journalctl -u thinkwatt-mx-update"
                                : root.offered ? root.latest : ""
                            PlasmaComponents.ToolTip.visible: hovered
                                && PlasmaComponents.ToolTip.text !== ""
                            PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.bottomMargin: Kirigami.Units.smallSpacing
                    spacing: Kirigami.Units.largeSpacing

                    Repeater {
                        model: [{"key": "freq", "unit": i18n("GHz"), "caption": i18n("CPU clock")},
                            {"key": "tctl", "unit": i18n("°C"), "caption": i18n("CPU temp.")},
                            {"key": "soc_power", "unit": i18n("W"), "caption": i18n("SoC power")}]

                        delegate: ColumnLayout {
                            id: tile

                            required property var modelData

                            Layout.fillWidth: true
                            spacing: 0

                            RowLayout {
                                spacing: Kirigami.Units.smallSpacing

                                PlasmaExtras.Heading {
                                    level: 2
                                    text: root.tileValue(tile.modelData.key)
                                    color: root.clamped ? Kirigami.Theme.negativeTextColor
                                        : Kirigami.Theme.textColor
                                }

                                PlasmaComponents.Label {
                                    Layout.alignment: Qt.AlignBottom
                                    Layout.bottomMargin: Kirigami.Units.smallSpacing / 2
                                    text: tile.modelData.unit
                                    opacity: root.dimmed
                                }
                            }

                            PlasmaComponents.Label {
                                text: tile.modelData.caption
                                opacity: root.dimmed
                                font: Kirigami.Theme.smallFont
                            }
                        }
                    }

                    Item {
                        Layout.fillWidth: true
                    }

                    // Follows the name on the bus: what systemd did, not what was asked. Without
                    // drivers systemd skips the start in silence, so the update comes first.
                    PlasmaComponents.ToolButton {
                        Layout.alignment: Qt.AlignVCenter
                        enabled: !root.driversMissing
                        checkable: true
                        checked: watcher.registered
                        icon.name: "system-run"
                        text: i18n("Service")
                        display: PlasmaComponents.AbstractButton.TextBesideIcon

                        PlasmaComponents.ToolTip.text: watcher.registered
                            ? i18n("Stop the service: the ceiling closes and the fan goes back to the EC")
                            : i18n("Start the service")
                        PlasmaComponents.ToolTip.visible: hovered
                        PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay

                        onToggled: {
                            root.unitCommand(checked ? "StartUnit" : "StopUnit", root.unit);
                            checked = Qt.binding(function () {
                                return watcher.registered;
                            });
                        }
                    }
                }

                Repeater {
                    model: root.sections

                    delegate: ColumnLayout {
                        id: section

                        required property var modelData

                        Layout.fillWidth: true
                        spacing: Kirigami.Units.smallSpacing

                        Kirigami.Separator {
                            Layout.fillWidth: true
                        }

                        PlasmaComponents.Label {
                            text: section.modelData.title
                            font: Kirigami.Theme.smallFont
                            opacity: root.faint
                        }

                        Repeater {
                            model: section.modelData.rows

                            delegate: RowLayout {
                                id: entry

                                required property var modelData

                                Layout.fillWidth: true
                                spacing: Kirigami.Units.largeSpacing

                                PlasmaComponents.Label {
                                    Layout.preferredWidth: root.nameColumn
                                    text: entry.modelData.name
                                    opacity: root.dimmed
                                }

                                PlasmaComponents.Label {
                                    Layout.leftMargin: Kirigami.Units.mediumSpacing
                                    text: entry.modelData.source
                                    font: Kirigami.Theme.smallFont
                                    opacity: root.faint
                                }

                                Item {
                                    Layout.fillWidth: true
                                }

                                PlasmaComponents.Label {
                                    horizontalAlignment: Text.AlignRight
                                    text: root.rowValue(entry.modelData.key)
                                    color: entry.modelData.key === "lapmode" && root.clamped
                                        ? Kirigami.Theme.negativeTextColor
                                        : Kirigami.Theme.textColor
                                }
                            }
                        }
                    }
                }

                Kirigami.Separator {
                    visible: Plasmoid.configuration.showSelectors
                    Layout.fillWidth: true
                }

                GridLayout {
                    visible: Plasmoid.configuration.showSelectors

                    Layout.fillWidth: true
                    columns: 2
                    rowSpacing: Kirigami.Units.smallSpacing
                    columnSpacing: Kirigami.Units.gridUnit

                    PlasmaComponents.Label {
                        text: i18n("Profile")
                        opacity: root.dimmed
                    }

                    // The kernel's names; apiName turns them into the daemon's on the way out.
                    Selector {
                        wanted: root.ceilingOn ? "performance+" : root.profile
                        enabled: root.profile !== root.missing
                        model: ["low-power", "balanced", "performance", "performance+"]
                        delegate: Unavailable {
                            available: root.answered || modelData !== "performance+"
                            hint: modelData === "performance+"
                                ? i18n("performance with the ceiling at %1 °C",
                                    Plasmoid.configuration.skinTarget)
                                : ""
                        }
                        onChosen: choice => {
                            if (choice === "performance+" && !root.answered) {
                                return;
                            }

                            root.wantCeiling = choice === "performance+";
                            ceilingIntent.restart();

                            if (choice !== "performance+" && root.ceilingOn) {
                                knobs.properties.Ceiling = 0;
                            }

                            root.setProfile(root.apiName(choice));
                            root.pursueCeiling();
                        }
                    }

                    PlasmaComponents.Label {
                        text: i18n("CPU mode")
                        opacity: root.dimmed
                    }

                    Selector {
                        wanted: root.knob("CpuMode")
                        enabled: root.answered
                        model: ["performance", "balanced", "powersave"]
                        onChosen: choice => {
                            knobs.properties.CpuMode = choice;
                        }
                    }

                    PlasmaComponents.Label {
                        text: i18n("GPU governor")
                        opacity: root.dimmed
                    }

                    Selector {
                        wanted: root.knob("GpuMode")
                        enabled: root.answered
                        model: ["auto", "low", "high"]
                        onChosen: choice => {
                            knobs.properties.GpuMode = choice;
                        }
                    }

                    PlasmaComponents.Label {
                        text: i18n("Fan")
                        opacity: root.dimmed
                    }

                    // auto is the EC's own control, so it is also the reading without the service.
                    Selector {
                        wanted: root.answered ? root.knob("FanLevel") : "auto"
                        model: ["auto", "0", "1", "2", "3", "4", "5", "6", "7", "max", "curve"]
                        delegate: Unavailable {
                            available: root.answered || modelData === "auto"
                            hint: modelData === "curve" ? i18n("the service's curve")
                                : modelData === "auto" ? i18n("the fan to the EC") : ""
                        }
                        onChosen: choice => {
                            if (root.answered) {
                                knobs.properties.FanLevel = choice;
                            }
                        }
                    }
                }
            }
        }
    }
}
