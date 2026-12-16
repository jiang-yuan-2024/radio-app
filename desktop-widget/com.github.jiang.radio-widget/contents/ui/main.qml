import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Qt5Compat.GraphicalEffects
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import org.kde.plasma.plasma5support as Plasma5Support
import org.kde.kirigami as Kirigami

PlasmoidItem {
    id: root

    // ---------- 本地收音机服务 ----------
    readonly property string base: "http://127.0.0.1:8765"
    readonly property string launcher: "/home/jiang/WorkBuddy/2026-12-11-02-00-54/radio-app/run.sh"
    readonly property int pollIntervalMs: 1200

    property bool online: false
    property var now: ({})
    property var station: null
    property var recent: []
    property string lastRaw: ""
    property bool launching: false

    readonly property bool playing: online && !!now.playing
    readonly property bool paused: online && !!now.paused

    // ---------- 配色（与系统监控小部件一致） ----------
    readonly property color cOk: "#4cc38a"
    readonly property color cWarn: "#f5b83d"
    readonly property color cHot: "#f2635f"
    readonly property color cDim: Kirigami.Theme.disabledTextColor
    readonly property color cText: Kirigami.Theme.textColor
    readonly property color accent: Kirigami.Theme.highlightColor
    readonly property color cOff: Qt.alpha(Kirigami.Theme.textColor, 0.42)

    readonly property color stateColor: !online ? cOff : playing ? cOk : paused ? cWarn : cOff
    readonly property string stateText: !online ? "未启动" : playing ? "直播中" : paused ? "已暂停" : "未播放"

    readonly property string displayName: !online ? "收音机未运行" : (station ? station.name : "还没有播放记录")
    readonly property string metaText: {
        if (!online) return "点击启动收音机";
        if (!station) return "点播放按钮会从第一个台开始";
        var cats = (station.cats || []).join(" · ");
        var tail = playing ? "直播中" : paused ? "已暂停" : "上次收听";
        return cats ? cats + " · " + tail : tail;
    }
    readonly property var curPal: paletteFor(station ? station.name : "")

    preferredRepresentation: fullRepresentation

    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground

    // =====================================================================
    fullRepresentation: Item {
        id: full
        implicitWidth: 320
        implicitHeight: 336
        Layout.minimumWidth: 320
        Layout.minimumHeight: 336
        Layout.preferredWidth: 320
        Layout.preferredHeight: 336

        // 自绘卡片：向内缩进 8px，与桌面其他部件对齐
        Rectangle {
            anchors.fill: parent
            anchors.margins: 8
            radius: 10
            color: Kirigami.Theme.backgroundColor
            border.color: Qt.alpha(Kirigami.Theme.textColor, 0.14)
            border.width: 1
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 21
            spacing: 6

            // ---------- 标题栏 ----------
            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                Label {
                    text: "收音机"
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    color: root.cText
                }
                Item { Layout.fillWidth: true }
                Rectangle {
                    width: 6
                    height: 6
                    radius: 3
                    color: root.stateColor
                }
                Label {
                    text: root.stateText
                    font.pixelSize: 9
                    color: root.cDim
                }
            }

            // ---------- 台标 ----------
            Item {
                id: coverBox
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: 112
                Layout.preferredHeight: 112

                // 播放中时的一圈柔光
                Rectangle {
                    anchors.centerIn: parent
                    width: parent.width + 8
                    height: parent.height + 8
                    radius: 20
                    color: "transparent"
                    border.width: 2
                    border.color: Qt.alpha(root.accent, 0.6)
                    visible: root.playing
                    opacity: visible ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: 220 } }
                }

                Rectangle {
                    id: coverMask
                    width: 112
                    height: 112
                    radius: 16
                    visible: false
                    layer.enabled: true
                }

                Item {
                    id: coverClip
                    anchors.centerIn: parent
                    width: 112
                    height: 112
                    layer.enabled: true
                    layer.effect: OpacityMask {
                        maskSource: coverMask
                    }

                    Item {
                        anchors.fill: parent

                        Rectangle {
                            anchors.fill: parent
                            visible: !root.online || !root.station || !coverImg.visible
                            gradient: Gradient {
                                GradientStop {
                                    position: 0.0
                                    color: (root.online && root.station) ? root.curPal[0] : Qt.alpha(Kirigami.Theme.textColor, 0.07)
                                }
                                GradientStop {
                                    position: 1.0
                                    color: (root.online && root.station) ? root.curPal[1] : Qt.alpha(Kirigami.Theme.textColor, 0.03)
                                }
                            }
                        }
                        Label {
                            anchors.centerIn: parent
                            visible: root.online && !!root.station && !coverImg.visible
                            text: root.station ? initialOf(root.station.name) : ""
                            font.pixelSize: 44
                            font.weight: Font.Bold
                            color: Qt.rgba(1, 1, 1, 0.92)
                        }
                        Kirigami.Icon {
                            anchors.centerIn: parent
                            width: 46
                            height: width
                            visible: !root.online || !root.station
                            source: "radio"
                            isMask: true
                            color: Qt.alpha(Kirigami.Theme.textColor, 0.5)
                        }
                        Image {
                            id: coverImg
                            anchors.fill: parent
                            source: (root.online && root.station && root.station.cover) ? root.station.cover : ""
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            sourceSize.width: 224
                            sourceSize.height: 224
                            visible: status === Image.Ready
                        }
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (!root.online) root.launchApp();
                        else root.sendCmd("toggle");
                    }
                }
            }

            // ---------- 台名与状态 ----------
            Label {
                Layout.fillWidth: true
                text: root.displayName
                font.pixelSize: 15
                font.weight: Font.DemiBold
                color: root.cText
                elide: Text.ElideRight
                horizontalAlignment: Text.AlignHCenter
            }
            Label {
                Layout.fillWidth: true
                Layout.topMargin: -4
                text: root.metaText
                font.pixelSize: 10
                color: root.cDim
                elide: Text.ElideRight
                horizontalAlignment: Text.AlignHCenter
            }

            // ---------- 控制按钮 ----------
            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                Layout.topMargin: 2
                spacing: 16

                RoundBtn {
                    iconName: "media-skip-backward"
                    usable: root.online
                    onClicked: root.sendCmd("prev")
                }
                RoundBtn {
                    primary: true
                    usable: root.online || !root.launching
                    iconName: root.playing ? "media-playback-pause" : "media-playback-start"
                    onClicked: root.online ? root.sendCmd("toggle") : root.launchApp()
                }
                RoundBtn {
                    iconName: "media-skip-forward"
                    usable: root.online
                    onClicked: root.sendCmd("next")
                }
                RoundBtn {
                    iconName: "emblem-favorite-symbolic"
                    active: !!root.station && root.station.fav
                    activeColor: root.cHot
                    usable: root.online && !!root.station
                    onClicked: root.sendCmd("fav")
                }
            }

            // ---------- 最近播放 ----------
            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: 2
                spacing: 6

                Label {
                    text: "最近"
                    font.pixelSize: 9
                    color: root.cDim
                }
                Repeater {
                    model: root.online ? root.recent.slice(0, 6) : []
                    delegate: Rectangle {
                        id: thumb
                        required property var modelData
                        readonly property var st: modelData
                        readonly property var pal: root.paletteFor(st.name)
                        width: 28
                        height: 28
                        radius: 8
                        color: pal[0]
                        clip: true

                        Image {
                            id: thumbImg
                            anchors.fill: parent
                            source: thumb.st.cover || ""
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            sourceSize.width: 56
                            sourceSize.height: 56
                            visible: status === Image.Ready
                        }
                        Label {
                            anchors.centerIn: parent
                            visible: !thumbImg.visible
                            text: root.initialOf(thumb.st.name)
                            font.pixelSize: 12
                            font.weight: Font.Bold
                            color: Qt.rgba(1, 1, 1, 0.92)
                        }
                        Rectangle {
                            anchors.fill: parent
                            radius: 8
                            color: "transparent"
                            border.width: 1.5
                            border.color: root.accent
                            visible: !!root.station && root.station.id === thumb.st.id
                        }
                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.sendCmd("play", thumb.st.id)
                        }
                    }
                }
                Label {
                    visible: root.recent.length === 0
                    text: root.online ? "还没有播放记录" : "启动后这里会列出最近听过的台"
                    font.pixelSize: 9
                    color: root.cDim
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Item { Layout.fillWidth: true; visible: root.recent.length > 0 }
            }
        }

        // 标题也能点：把播放器窗口提到前面
        MouseArea {
            x: 21
            y: 12
            width: 46
            height: 20
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                if (!root.online) root.launchApp();
                else root.sendCmd("show");
            }
        }
    }

    // =====================================================================
    component RoundBtn: Rectangle {
        id: btn
        property string iconName: ""
        property bool primary: false
        property bool active: false
        property bool usable: true
        property color activeColor: "#e0556a"
        signal clicked()

        width: primary ? 42 : 34
        height: width
        radius: width / 2
        color: primary
            ? (ma.pressed ? Qt.darker(root.accent, 1.2) : root.accent)
            : (ma.containsMouse ? Qt.alpha(root.cText, 0.16) : Qt.alpha(root.cText, 0.07))
        opacity: usable ? 1 : 0.32

        Kirigami.Icon {
            anchors.centerIn: parent
            width: btn.primary ? 20 : 17
            height: width
            source: btn.iconName
            isMask: true
            color: btn.primary
                ? Kirigami.Theme.highlightedTextColor
                : (btn.active ? btn.activeColor : root.cText)
        }

        MouseArea {
            id: ma
            anchors.fill: parent
            hoverEnabled: true
            enabled: btn.usable
            cursorShape: Qt.PointingHandCursor
            onClicked: btn.clicked()
        }
    }

    // =====================================================================
    Plasma5Support.DataSource {
        id: execSource
        engine: "executable"
        connectedSources: []
        onNewData: function (sourceName, data) {
            execSource.disconnectSource(sourceName);
        }
    }

    function launchApp() {
        if (root.launching) return;
        root.launching = true;
        execSource.connectSource(root.launcher);
        launchCooldown.restart();
    }

    Timer {
        id: launchCooldown
        interval: 2500
        onTriggered: {
            root.launching = false;
            root.fetchNow();
        }
    }

    function sendCmd(cmd, sid) {
        var xhr = new XMLHttpRequest();
        xhr.open("POST", root.base + "/api/cmd", true);
        xhr.setRequestHeader("Content-Type", "application/json");
        xhr.send(JSON.stringify({ cmd: cmd, id: sid || "" }));
        pokeTimer.restart();
    }

    Timer {
        id: pokeTimer
        interval: 280
        onTriggered: root.fetchNow()
    }

    function fetchNow() {
        var xhr = new XMLHttpRequest();
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE) return;
            if (xhr.status === 200) {
                root.online = true;
                if (xhr.responseText === root.lastRaw) return;
                root.lastRaw = xhr.responseText;
                try {
                    var d = JSON.parse(xhr.responseText);
                    root.now = d.now || {};
                    root.station = d.station || null;
                    root.recent = d.recent || [];
                } catch (e) {
                    // 忽略一次解析失败
                }
            } else {
                if (root.online) {
                    root.online = false;
                    root.lastRaw = "";
                }
            }
        };
        xhr.open("GET", root.base + "/api/now?t=" + Date.now(), true);
        xhr.send();
    }

    Timer {
        interval: root.pollIntervalMs
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.fetchNow()
    }

    // ---------- 占位色（与主界面 placeholder 算法一致） ----------
    readonly property var palette: [
        ["#ffb454", "#ff7d3b"], ["#7aa2ff", "#4b6cf5"], ["#5fd0a8", "#2f9e78"],
        ["#ff8fab", "#e0517a"], ["#b58bff", "#7c4dff"], ["#ffd166", "#f0932b"],
        ["#66d9e8", "#22a6b3"], ["#f78fb3", "#c44569"]
    ]

    function paletteFor(name) {
        var s = String(name || "");
        var h = 0;
        for (var i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) >>> 0;
        return palette[h % palette.length];
    }

    function initialOf(name) {
        var s = String(name || "").trim();
        return s.length ? s.charAt(0) : "FM";
    }
}
