import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import Qt5Compat.GraphicalEffects
import "stations-data.js" as StationData
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import org.kde.plasma.plasma5support as Plasma5Support
import org.kde.kirigami as Kirigami

PlasmoidItem {
    id: root

    // ---------- 与主程序的联动地址 ----------
    readonly property string base: "http://127.0.0.1:8765"
    readonly property string launcher: "/home/jiang/WorkBuddy/2026-12-11-02-00-54/radio-app/run.sh"
    readonly property int pollIntervalMs: 1200
    readonly property int offlinePollMs: 2500
    readonly property int sourceTimeoutMs: 10000

    // 小部件离线时直接调用桥接脚本读写主程序的 data/state.json
    readonly property string helperPath: {
        var u = Qt.resolvedUrl("../scripts/radio-bridge.py").toString();
        try { u = decodeURIComponent(u); } catch (e) {}
        return u.replace(/^file:\/\//, "");
    }

    // ---------- 主程序在线时的远程状态 ----------
    property bool online: false
    property var remoteNow: ({})
    property var remoteStation: null
    property var remoteRecent: []
    property string lastRaw: ""
    property bool launching: false
    property string handoffId: ""

    // ---------- 主程序不在时的本地自播状态 ----------
    property var baseStations: []
    property var localById: ({})
    property var localState: null
    property string localPlayingId: ""
    property bool localPaused: false
    property bool localConnecting: false
    property bool localFailed: false
    property bool localCounted: false
    property bool localSwitching: false
    property bool localStopping: false
    property var localSources: []
    property int localSrcIdx: 0
    property double localFailAt: 0

    // 桥接脚本串行调用队列
    property var helperQueue: []
    property bool helperBusy: false
    property var helperCb: null

    // ---------- 对外展示的统一状态（在线看主程序，离线看本地播放器） ----------
    readonly property bool canControl: online || localState !== null
    readonly property bool localPlaying: localPlayingId !== "" && !localPaused && !localConnecting
        && player.playbackState === MediaPlayer.PlayingState
        && player.mediaStatus >= MediaPlayer.LoadedMedia
    readonly property bool playing: online ? !!remoteNow.playing : localPlaying
    readonly property bool paused: online ? !!remoteNow.paused : (localPaused && localPlayingId !== "")

    readonly property var localStation: {
        if (!localState) return null;
        var id = localPlayingId || localState.lastId || "";
        if (!id) return null;
        var s = localById[id];
        if (!s) return null;
        var favs = localState.favorites || [];
        return {
            id: s.id,
            name: s.name,
            cats: s.cats || [],
            cover: s.cover || "",
            fav: favs.indexOf(s.id) >= 0,
            custom: s.src === "user"
        };
    }
    readonly property var localRecent: {
        if (!localState) return [];
        var ids = localState.history || [];
        var favs = localState.favorites || [];
        var out = [];
        for (var i = 0; i < ids.length && out.length < 6; i++) {
            var s = localById[ids[i]];
            if (!s) continue;
            out.push({
                id: s.id,
                name: s.name,
                cats: s.cats || [],
                cover: s.cover || "",
                fav: favs.indexOf(s.id) >= 0,
                custom: s.src === "user"
            });
        }
        return out;
    }
    readonly property var station: online ? remoteStation : localStation
    readonly property var recent: online ? remoteRecent : localRecent

    // ---------- 选台面板（覆盖在卡片上的下拉列表） ----------
    property bool pickerOpen: false
    property string pickerQuery: ""
    property string pickerMode: "all"   // all / fav / recent / cat
    property string pickerCat: ""

    readonly property var pickerStations: {
        var ids = root.allIds();
        var map = root.localById;
        var out = [];
        for (var i = 0; i < ids.length; i++) {
            var s = map[ids[i]];
            if (s) out.push(s);
        }
        if (out.length > 0) return out;

        // 状态文件还没读出来时用内置电台表兜底
        var base = root.baseStations;
        for (var j = 0; j < base.length; j++) out.push(base[j]);
        return out;
    }

    readonly property var pickerCats: {
        var list = [
            { mode: "all", cat: "", label: "全部" },
            { mode: "fav", cat: "", label: "收藏" },
            { mode: "recent", cat: "", label: "最近" }
        ];
        var counts = {};
        var order = [];
        var sts = root.pickerStations;
        for (var i = 0; i < sts.length; i++) {
            var cats = sts[i].cats || [];
            for (var j = 0; j < cats.length; j++) {
                var c = cats[j];
                if (!c) continue;
                if (counts[c] === undefined) { counts[c] = 0; order.push(c); }
                counts[c] += 1;
            }
        }
        order.sort(function (a, b) { return counts[b] - counts[a]; });
        for (var k = 0; k < order.length; k++) {
            list.push({ mode: "cat", cat: order[k], label: order[k] });
        }
        return list;
    }

    readonly property var pickerFiltered: {
        if (!root.pickerOpen) return [];
        var sts = root.pickerStations;
        var q = root.pickerQuery.trim().toLowerCase();
        var mode = root.pickerMode;
        var cat = root.pickerCat;
        var st = root.localState || {};
        var favs = st.favorites || [];
        var out = [];

        function hit(s) {
            if (!q) return true;
            if (String(s.name || "").toLowerCase().indexOf(q) >= 0) return true;
            var cs = s.cats || [];
            for (var i = 0; i < cs.length; i++) {
                if (String(cs[i]).toLowerCase().indexOf(q) >= 0) return true;
            }
            return false;
        }

        if (mode === "recent") {
            var allowed = {};
            for (var a = 0; a < sts.length; a++) allowed[sts[a].id] = sts[a];
            var hist = st.history || [];
            var seen = {};
            for (var h = 0; h < hist.length; h++) {
                var id = hist[h];
                if (seen[id]) continue;
                seen[id] = true;
                var rs = allowed[id];
                if (rs && hit(rs)) out.push(rs);
            }
            return out;
        }
        for (var i = 0; i < sts.length; i++) {
            var s = sts[i];
            if (mode === "fav" && favs.indexOf(s.id) < 0) continue;
            if (mode === "cat" && (s.cats || []).indexOf(cat) < 0) continue;
            if (!hit(s)) continue;
            out.push(s);
        }
        return out;
    }

    // ---------- 配色（与系统监控小部件一致） ----------
    readonly property color cOk: "#4cc38a"
    readonly property color cWarn: "#f5b83d"
    readonly property color cHot: "#f2635f"
    readonly property color cDim: Kirigami.Theme.disabledTextColor
    readonly property color cText: Kirigami.Theme.textColor
    readonly property color accent: Kirigami.Theme.highlightColor
    readonly property color cOff: Qt.alpha(Kirigami.Theme.textColor, 0.42)

    readonly property color stateColor: playing ? cOk : paused ? cWarn : (!online && localConnecting) ? cWarn : cOff
    readonly property string stateText: {
        if (playing) return "直播中";
        if (paused) return "已暂停";
        if (!online && localConnecting) return "连接中";
        return "未播放";
    }

    readonly property string displayName: station ? station.name : "还没有播放记录"
    readonly property string metaText: {
        if (!station) {
            if (!online && localState === null) return "正在读取电台数据…";
            return "点播放按钮从第一个台开始";
        }
        var cats = (station.cats || []).join(" · ");
        var tail = playing ? "直播中" : paused ? "已暂停"
            : (!online && localConnecting) ? "连接中…"
            : (!online && localFailed) ? "暂时无法播放"
            : "上次收听";
        return cats ? cats + " · " + tail : tail;
    }
    readonly property var curPal: paletteFor(station ? station.name : "")

    preferredRepresentation: fullRepresentation

    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground

    Plasmoid.contextualActions: [
        PlasmaCore.Action {
            text: "选择电台…"
            icon.name: "media-playlist-play"
            onTriggered: root.openPicker()
        },
        PlasmaCore.Action {
            text: "打开收音机完整界面"
            icon.name: "radio"
            onTriggered: root.launchApp()
        }
    ]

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
            color: Qt.alpha(Kirigami.Theme.backgroundColor, 0.6)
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
                    border.color: Qt.alpha(root.accent, root.localConnecting && !root.online ? 0.35 : 0.6)
                    visible: root.playing || (!root.online && root.localConnecting)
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
                            visible: !root.station || !coverImg.visible
                            gradient: Gradient {
                                GradientStop {
                                    position: 0.0
                                    color: root.station ? root.curPal[0] : Qt.alpha(Kirigami.Theme.textColor, 0.07)
                                }
                                GradientStop {
                                    position: 1.0
                                    color: root.station ? root.curPal[1] : Qt.alpha(Kirigami.Theme.textColor, 0.03)
                                }
                            }
                        }
                        Label {
                            anchors.centerIn: parent
                            visible: root.station && !coverImg.visible
                            text: root.station ? initialOf(root.station.name) : ""
                            font.pixelSize: 44
                            font.weight: Font.Bold
                            color: Qt.rgba(1, 1, 1, 0.92)
                        }
                        Kirigami.Icon {
                            anchors.centerIn: parent
                            width: 46
                            height: width
                            visible: !root.station
                            source: "radio"
                            isMask: true
                            color: Qt.alpha(Kirigami.Theme.textColor, 0.5)
                        }
                        Image {
                            id: coverImg
                            anchors.fill: parent
                            source: (root.station && root.station.cover) ? root.station.cover : ""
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
                    onClicked: root.onToggle()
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
                    usable: root.canControl
                    onClicked: root.onPrev()
                }
                RoundBtn {
                    primary: true
                    usable: root.canControl
                    iconName: root.playing ? "media-playback-pause" : "media-playback-start"
                    onClicked: root.onToggle()
                }
                RoundBtn {
                    iconName: "media-skip-forward"
                    usable: root.canControl
                    onClicked: root.onNext()
                }
                RoundBtn {
                    iconName: "emblem-favorite-symbolic"
                    active: !!root.station && root.station.fav
                    activeColor: root.cHot
                    usable: root.canControl && !!root.station
                    onClicked: root.onFav()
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
                    model: root.recent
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
                            onClicked: root.playStation(thumb.st.id)
                        }
                    }
                }
                Label {
                    visible: root.recent.length === 0
                    text: (!root.online && root.localState === null) ? "正在读取电台数据…" : "还没有播放记录"
                    font.pixelSize: 9
                    color: root.cDim
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Item { Layout.fillWidth: true; visible: root.recent.length > 0 }

                // 右下角：打开选台面板
                Rectangle {
                    id: pickerBtn
                    width: 26
                    height: 26
                    radius: 8
                    color: pickerMa.containsMouse ? Qt.alpha(root.accent, 0.30) : Qt.alpha(root.cText, 0.08)

                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: 13
                        height: 13
                        source: "search"
                        isMask: true
                        color: pickerMa.containsMouse ? root.accent : root.cText
                    }
                    MouseArea {
                        id: pickerMa
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.openPicker()
                    }
                    ToolTip.text: "选择电台"
                    ToolTip.visible: pickerMa.containsMouse
                    ToolTip.delay: 400
                }
            }
        }

        // 标题也能点：主程序在时把窗口提到前面
        MouseArea {
            x: 21
            y: 12
            width: 46
            height: 20
            hoverEnabled: true
            cursorShape: root.online ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: {
                if (root.online) root.sendCmd("show");
            }
        }

        // ---------- 选台面板：覆盖在卡片上的下拉列表 ----------
        Rectangle {
            id: pickerPanel
            anchors.fill: parent
            anchors.margins: 8
            radius: 10
            color: Kirigami.Theme.backgroundColor
            border.width: 1
            border.color: Qt.alpha(root.cText, 0.18)
            visible: root.pickerOpen
            z: 20

            // 盖住底下的封面/按钮，空白处点击不穿透
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.AllButtons
            }

            onVisibleChanged: {
                if (!visible) return;
                searchInput.text = "";
                Qt.callLater(function () {
                    searchInput.forceActiveFocus();
                    stationList.positionViewAtBeginning();
                });
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 12
                spacing: 8

                // 标题行
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6

                    Label {
                        text: "选择电台"
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: root.cText
                    }
                    Label {
                        text: root.pickerFiltered.length + " 个"
                        font.pixelSize: 9
                        color: root.cDim
                        opacity: 0.85
                    }
                    Item { Layout.fillWidth: true }
                    Rectangle {
                        width: 22
                        height: 22
                        radius: 11
                        color: closeMa.containsMouse ? Qt.alpha(root.cText, 0.16) : Qt.alpha(root.cText, 0.06)

                        Label {
                            anchors.centerIn: parent
                            text: "×"
                            font.pixelSize: 15
                            color: root.cText
                            opacity: 0.8
                        }
                        MouseArea {
                            id: closeMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.closePicker()
                        }
                    }
                }

                // 搜索框
                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 30
                    radius: 8
                    color: Qt.alpha(root.cText, searchInput.activeFocus ? 0.10 : 0.06)
                    border.width: 1
                    border.color: searchInput.activeFocus ? root.accent : "transparent"

                    Kirigami.Icon {
                        id: searchIcon
                        anchors.left: parent.left
                        anchors.leftMargin: 9
                        anchors.verticalCenter: parent.verticalCenter
                        width: 13
                        height: 13
                        source: "search"
                        isMask: true
                        color: root.cDim
                    }
                    Label {
                        anchors.left: searchIcon.right
                        anchors.leftMargin: 6
                        anchors.right: parent.right
                        anchors.rightMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        visible: searchInput.text.length === 0
                        text: "搜索电台名称或分类"
                        font.pixelSize: 12
                        color: root.cDim
                        opacity: 0.75
                        elide: Text.ElideRight
                    }
                    TextInput {
                        id: searchInput
                        anchors.left: searchIcon.right
                        anchors.leftMargin: 6
                        anchors.right: searchClear.visible ? searchClear.left : parent.right
                        anchors.rightMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        height: font.pixelSize * 1.5
                        verticalAlignment: TextInput.AlignVCenter
                        color: root.cText
                        selectionColor: root.accent
                        selectedTextColor: Kirigami.Theme.highlightedTextColor
                        font.pixelSize: 12
                        clip: true
                        selectByMouse: true
                        onTextChanged: {
                            root.pickerQuery = text;
                        }
                        Keys.onEscapePressed: function (event) {
                            root.closePicker();
                            event.accepted = true;
                        }
                        onAccepted: {
                            var list = root.pickerFiltered;
                            if (list.length > 0) root.chooseFromPicker(list[0].id);
                        }
                    }
                    Rectangle {
                        id: searchClear
                        visible: searchInput.text.length > 0
                        anchors.right: parent.right
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        width: 18
                        height: 18
                        radius: 9
                        color: clearMa.containsMouse ? Qt.alpha(root.cText, 0.18) : Qt.alpha(root.cText, 0.08)

                        Label {
                            anchors.centerIn: parent
                            text: "×"
                            font.pixelSize: 12
                            color: root.cText
                            opacity: 0.75
                        }
                        MouseArea {
                            id: clearMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                searchInput.text = "";
                                searchInput.forceActiveFocus();
                            }
                        }
                    }
                }

                // 分类筛选条
                Flickable {
                    id: chipFlick
                    Layout.fillWidth: true
                    Layout.preferredHeight: 24
                    contentWidth: chipRow.width
                    contentHeight: height
                    clip: true
                    interactive: contentWidth > width
                    boundsBehavior: Flickable.StopAtBounds
                    flickableDirection: Flickable.HorizontalFlick

                    Row {
                        id: chipRow
                        height: parent.height
                        spacing: 6

                        Repeater {
                            model: root.pickerCats
                            delegate: Rectangle {
                                id: chip
                                required property var modelData
                                readonly property bool active: root.pickerMode === modelData.mode
                                    && (modelData.mode !== "cat" || root.pickerCat === modelData.cat)
                                width: chipLabel.implicitWidth + 20
                                height: 24
                                radius: 12
                                color: active ? root.accent
                                     : chipMa.containsMouse ? Qt.alpha(root.cText, 0.16)
                                     : Qt.alpha(root.cText, 0.08)

                                Label {
                                    id: chipLabel
                                    anchors.centerIn: parent
                                    text: chip.modelData.label
                                    font.pixelSize: 10
                                    font.weight: chip.active ? Font.DemiBold : Font.Normal
                                    color: chip.active ? Kirigami.Theme.highlightedTextColor : root.cText
                                }
                                MouseArea {
                                    id: chipMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.setPickerMode(chip.modelData.mode, chip.modelData.cat)
                                }
                            }
                        }
                    }

                    WheelHandler {
                        onWheel: function (event) {
                            var maxX = Math.max(0, chipFlick.contentWidth - chipFlick.width);
                            chipFlick.contentX = Math.max(0, Math.min(maxX, chipFlick.contentX - event.angleDelta.y * 0.5));
                        }
                    }
                }

                // 电台列表
                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumHeight: 0
                    clip: true

                    ListView {
                        id: stationList
                        anchors.fill: parent
                        clip: true
                        spacing: 2
                        model: root.pickerFiltered
                        boundsBehavior: Flickable.StopAtBounds
                        onModelChanged: positionViewAtBeginning()

                        delegate: Rectangle {
                            id: rowItem
                            required property var modelData
                            readonly property bool current: !!root.station && root.station.id === modelData.id
                            readonly property var pal: root.paletteFor(modelData.name)

                            width: ListView.view.width
                            height: 40
                            radius: 8
                            color: current ? Qt.alpha(root.accent, 0.16)
                                 : rowMa.containsMouse ? Qt.alpha(root.cText, 0.08)
                                 : "transparent"

                            Rectangle {
                                id: rowThumb
                                anchors.left: parent.left
                                anchors.leftMargin: 4
                                anchors.verticalCenter: parent.verticalCenter
                                width: 28
                                height: 28
                                radius: 8
                                color: rowItem.pal[0]
                                clip: true

                                Image {
                                    id: rowImg
                                    anchors.fill: parent
                                    source: rowItem.modelData.cover || ""
                                    fillMode: Image.PreserveAspectCrop
                                    asynchronous: true
                                    sourceSize.width: 56
                                    sourceSize.height: 56
                                    visible: status === Image.Ready
                                }
                                Label {
                                    anchors.centerIn: parent
                                    visible: !rowImg.visible
                                    text: root.initialOf(rowItem.modelData.name)
                                    font.pixelSize: 12
                                    font.weight: Font.Bold
                                    color: Qt.rgba(1, 1, 1, 0.92)
                                }
                            }
                            Column {
                                anchors.left: rowThumb.right
                                anchors.leftMargin: 8
                                anchors.right: parent.right
                                anchors.rightMargin: 8
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 1

                                Label {
                                    width: parent.width
                                    text: rowItem.modelData.name
                                    font.pixelSize: 12
                                    font.weight: rowItem.current ? Font.DemiBold : Font.Normal
                                    color: rowItem.current ? root.accent : root.cText
                                    elide: Text.ElideRight
                                }
                                Label {
                                    width: parent.width
                                    visible: text.length > 0
                                    text: (rowItem.modelData.cats || []).join(" · ")
                                    font.pixelSize: 9
                                    color: root.cDim
                                    elide: Text.ElideRight
                                }
                            }
                            MouseArea {
                                id: rowMa
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.chooseFromPicker(rowItem.modelData.id)
                            }
                        }
                    }

                    Label {
                        anchors.centerIn: parent
                        visible: stationList.count === 0
                        text: root.pickerQuery.trim() !== "" ? "没有找到匹配的电台" : "这里还没有电台"
                        font.pixelSize: 11
                        color: root.cDim
                    }
                }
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
    // 打开主程序窗口（右键菜单用）
    Plasma5Support.DataSource {
        id: execSource
        engine: "executable"
        connectedSources: []
        onNewData: function (sourceName, data) {
            execSource.disconnectSource(sourceName);
        }
    }

    // 读写共享状态的小脚本
    Plasma5Support.DataSource {
        id: helperSource
        engine: "executable"
        connectedSources: []
        onNewData: function (sourceName, data) {
            helperSource.disconnectSource(sourceName);
            var cb = root.helperCb;
            root.helperCb = null;
            root.helperBusy = false;
            var out = "";
            try { out = data["stdout"] || ""; } catch (e) {}
            try {
                if (cb) cb(out);
            } catch (e2) {
                console.log("radio-widget: helper callback error", e2);
            }
            root.pumpHelper();
        }
    }

    // 小部件自己的播放器：用 Plasmashell 自带的 QtMultimedia，不依赖主程序
    MediaPlayer {
        id: player
        audioOutput: AudioOutput {
            id: audioOut
            volume: 0.8
        }
        onPlaybackStateChanged: root.onPlayerSignal()
        onMediaStatusChanged: root.onPlayerSignal()
        onErrorOccurred: function (error, errorString) {
            if (root.localSwitching || root.localStopping || root.localPlayingId === "") return;
            console.log("radio-widget: stream error", error, errorString);
            root.handleSourceFailure();
        }
    }

    Timer {
        id: sourceWatchdog
        interval: root.sourceTimeoutMs
        repeat: false
        onTriggered: {
            if (root.localPlayingId === "" || root.localPaused || !root.localConnecting) return;
            root.handleSourceFailure();
        }
    }

    Timer {
        id: launchCooldown
        interval: 2500
        onTriggered: {
            root.launching = false;
            root.fetchNow();
        }
    }

    Timer {
        id: handoffTimer
        interval: 2000
        repeat: false
        onTriggered: {
            if (!root.online || !root.handoffId) return;
            var ok = root.remoteNow && root.remoteNow.playing && root.remoteNow.id === root.handoffId;
            if (!ok) root.sendCmd("play", root.handoffId);
            root.handoffId = "";
        }
    }

    Timer {
        id: pokeTimer
        interval: 280
        onTriggered: root.fetchNow()
    }

    Timer {
        interval: root.online ? root.pollIntervalMs : root.offlinePollMs
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.fetchNow()
    }

    Component.onCompleted: {
        root.loadBaseStations();
        root.loadLocalState();
    }

    function launchApp() {
        if (root.launching) return;
        root.launching = true;
        execSource.connectSource(root.launcher);
        launchCooldown.restart();
    }

    // ---------------- 与主程序联动（远程模式） ----------------
    function sendCmd(cmd, sid) {
        var xhr = new XMLHttpRequest();
        xhr.open("POST", root.base + "/api/cmd", true);
        xhr.setRequestHeader("Content-Type", "application/json");
        xhr.send(JSON.stringify({ cmd: cmd, id: sid || "" }));
        pokeTimer.restart();
    }

    function fetchNow() {
        var xhr = new XMLHttpRequest();
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE) return;
            if (xhr.status === 200) {
                var wasOnline = root.online;
                if (!wasOnline) root.handleServerOnline();
                if (xhr.responseText === root.lastRaw) return;
                root.lastRaw = xhr.responseText;
                try {
                    var d = JSON.parse(xhr.responseText);
                    root.remoteNow = d.now || {};
                    root.remoteStation = d.station || null;
                    root.remoteRecent = d.recent || [];
                } catch (e) {
                    // 忽略一次解析失败
                }
            } else if (root.online) {
                root.handleServerOffline();
            }
        };
        xhr.open("GET", root.base + "/api/now?t=" + Date.now(), true);
        xhr.send();
    }

    function handleServerOnline() {
        // 小部件正在本地播时主程序被打开：停下本地声音，让主程序接着播同一台
        var handId = root.localPlayingId;
        var handPlay = root.localPlaying && !root.localPaused;
        if (handId !== "") root.stopLocalPlayer();
        root.online = true;
        if (handPlay && handId) {
            root.handoffId = handId;
            root.sendCmd("play", handId);
            handoffTimer.restart();
        }
    }

    function handleServerOffline() {
        root.online = false;
        root.lastRaw = "";
        root.remoteNow = {};
        root.remoteStation = null;
        root.remoteRecent = [];
        root.handoffId = "";
        root.stopLocalPlayer();
        root.loadLocalState();
    }

    // 按钮/封面点击的统一入口
    function onToggle() {
        if (root.online) root.sendCmd("toggle");
        else root.toggleLocal();
    }
    function onPrev() {
        if (root.online) root.sendCmd("prev");
        else root.stepLocal(-1);
    }
    function onNext() {
        if (root.online) root.sendCmd("next");
        else root.stepLocal(1);
    }
    function onFav() {
        if (root.online) root.sendCmd("fav");
        else root.toggleFavLocal();
    }
    function playStation(id) {
        if (root.online) root.sendCmd("play", id);
        else root.playLocal(id);
    }

    // ---------------- 选台面板 ----------------
    function openPicker() {
        root.loadBaseStations();
        root.loadLocalState();
        root.pickerQuery = "";
        root.pickerMode = "all";
        root.pickerCat = "";
        root.pickerOpen = true;
    }

    function closePicker() {
        root.pickerOpen = false;
    }

    function setPickerMode(mode, cat) {
        root.pickerMode = mode;
        root.pickerCat = cat || "";
    }

    function chooseFromPicker(id) {
        root.pickerOpen = false;
        if (!id) return;
        if (root.online) {
            if (root.station && root.station.id === id && root.playing) return;
            root.sendCmd("play", id);
            return;
        }
        if (root.localPlayingId === id) {
            // 正在播/连接中：不动；暂停、失败或取消过：重新走播放
            if (root.localPlaying || root.localConnecting) return;
            root.playLocal(id);
            return;
        }
        root.playLocal(id);
    }

    // ---------------- 桥接脚本（读写 state.json） ----------------
    function helperCall(args, cb) {
        root.helperQueue.push({ args: String(args), cb: cb || null });
        root.pumpHelper();
    }

    function pumpHelper() {
        if (root.helperBusy || root.helperQueue.length === 0) return;
        var job = root.helperQueue.shift();
        root.helperBusy = true;
        root.helperCb = job.cb;
        helperSource.connectSource(root.helperPath + " " + job.args);
    }

    function parseState(out) {
        var text = String(out || "").trim();
        if (!text) return null;
        var nl = text.lastIndexOf("\n");
        if (nl >= 0) text = text.slice(nl + 1).trim();
        try {
            var st = JSON.parse(text);
            if (st && typeof st === "object" && !st.error) return st;
        } catch (e) {}
        return null;
    }

    function applyLocalState(raw) {
        var st = raw && typeof raw === "object" ? raw : {};
        var favs = Array.isArray(st.favorites) ? st.favorites : [];
        var hist = Array.isArray(st.history) ? st.history : [];
        var custom = Array.isArray(st.custom) ? st.custom : [];
        var hidden = Array.isArray(st.hidden) ? st.hidden : [];
        var vol = typeof st.volume === "number" ? st.volume : 0.8;
        if (!(vol >= 0)) vol = 0.8;
        if (vol > 1) vol = 1;
        root.localState = {
            favorites: favs,
            history: hist,
            volume: vol,
            lastId: (typeof st.lastId === "string" && st.lastId) ? st.lastId : null,
            custom: custom,
            hidden: hidden
        };
        root.rebuildLocalIndex();
        audioOut.volume = vol;
    }

    function cloneState(s) {
        return {
            favorites: (s.favorites || []).slice(),
            history: (s.history || []).slice(),
            volume: s.volume,
            lastId: s.lastId,
            custom: (s.custom || []).slice(),
            hidden: (s.hidden || []).slice()
        };
    }

    function loadLocalState() {
        root.loadBaseStations();
        root.helperCall("read", function (out) {
            var s = root.parseState(out);
            if (s) root.applyLocalState(s);
            else if (!root.localState) root.applyLocalState({});
        });
    }

    // ---------------- 内置电台数据 ----------------
    function loadBaseStations() {
        if (root.baseStations.length > 0) return;
        var rows = StationData.STATIONS || [];
        var out = [];
        var seen = {};
        for (var i = 0; i < rows.length; i++) {
            var r = rows[i];
            if (!r || !r[0] || seen[r[0]]) continue;
            seen[r[0]] = true;
            var offs = [];
            var rawOff = r[6] || [];
            for (var j = 0; j < rawOff.length; j++) {
                if (rawOff[j] && rawOff[j][1]) {
                    offs.push({ kind: rawOff[j][0] || "audio", u: rawOff[j][1] });
                }
            }
            out.push({
                id: r[0],
                name: r[1] || "",
                cats: r[2] || [],
                cover: r[3] || "",
                hls: r[4] || "",
                ups: r[5] || [],
                off: offs,
                src: "qtfm"
            });
        }
        root.baseStations = out;
    }

    function normalizeCustom(c) {
        var s = c || {};
        var offs = [];
        var raw = Array.isArray(s.off) ? s.off : [];
        for (var i = 0; i < raw.length; i++) {
            var o = raw[i];
            if (!o) continue;
            if (typeof o === "string") offs.push({ kind: "audio", u: o });
            else if (o.u) offs.push({ kind: o.kind || "audio", u: o.u });
        }
        return {
            id: s.id,
            name: s.name || "自定义电台",
            cats: s.cats || ["自定义"],
            cover: s.cover || "",
            hls: s.hls || "",
            ups: Array.isArray(s.ups) ? s.ups : [],
            off: offs,
            src: "user"
        };
    }

    function rebuildLocalIndex() {
        var map = {};
        for (var i = 0; i < root.baseStations.length; i++) {
            var b = root.baseStations[i];
            if (!map[b.id]) map[b.id] = b;
        }
        var custom = (root.localState && root.localState.custom) ? root.localState.custom : [];
        for (var j = 0; j < custom.length; j++) {
            var c = custom[j];
            if (c && c.id) map[c.id] = root.normalizeCustom(c);
        }
        root.localById = map;
    }

    // 直连源顺序与主程序一致：蜻蜓 HLS → 蜻蜓 mp3 → 官方直连源
    function buildSources(id) {
        var s = root.localById[id];
        if (!s) return [];
        var list = [];
        var seen = {};
        function add(u) {
            if (!u || typeof u !== "string" || seen[u]) return;
            if (!/^https?:\/\//i.test(u)) return;
            seen[u] = true;
            list.push(u);
        }
        if (s.hls) add(s.hls);
        var ups = s.ups || [];
        for (var i = 0; i < ups.length; i++) add(ups[i]);
        var offs = s.off || [];
        for (var k = 0; k < offs.length; k++) {
            if (offs[k] && offs[k].u) add(offs[k].u);
        }
        return list;
    }

    function recentIds() {
        if (!root.localState) return [];
        var ids = [];
        var seen = {};
        var hist = root.localState.history || [];
        for (var i = 0; i < hist.length; i++) {
            if (root.localById[hist[i]] && !seen[hist[i]]) {
                seen[hist[i]] = true;
                ids.push(hist[i]);
            }
        }
        return ids;
    }

    function allIds() {
        var out = [];
        var seen = {};
        if (!root.localState) return out;
        var custom = root.localState.custom || [];
        for (var i = 0; i < custom.length; i++) {
            var c = custom[i];
            if (c && c.id && root.localById[c.id] && !seen[c.id]) {
                seen[c.id] = true;
                out.push(c.id);
            }
        }
        var hidden = root.localState.hidden || [];
        for (var j = 0; j < root.baseStations.length; j++) {
            var b = root.baseStations[j];
            if (!seen[b.id] && hidden.indexOf(b.id) < 0) {
                seen[b.id] = true;
                out.push(b.id);
            }
        }
        return out;
    }

    // ---------------- 本地播放器 ----------------
    function onPlayerSignal() {
        if (root.localSwitching || root.localStopping || root.localPlayingId === "") return;
        var st = player.mediaStatus;
        var ps = player.playbackState;
        if (st === MediaPlayer.InvalidMedia) {
            root.handleSourceFailure();
            return;
        }
        if (st === MediaPlayer.EndOfMedia) {
            if (!root.localConnecting) root.handleSourceFailure();
            return;
        }
        if (ps === MediaPlayer.PlayingState && st >= MediaPlayer.LoadedMedia) {
            sourceWatchdog.stop();
            if (root.localConnecting) root.localConnecting = false;
            root.localFailed = false;
            if (!root.localCounted) {
                root.localCounted = true;
                root.persistLocalPlayed(root.localPlayingId);
            }
        }
    }

    function startLocalSource() {
        if (root.localSources.length === 0 || root.localSrcIdx >= root.localSources.length) {
            root.failLocal();
            return;
        }
        var url = root.localSources[root.localSrcIdx];
        root.localConnecting = true;
        root.localPaused = false;
        root.localFailed = false;
        root.localSwitching = true;
        try {
            player.stop();
            // 同一地址也要重新建立连接（直播流暂停久了旧连接会失效）
            if (player.source.toString() === url) player.source = "";
            player.source = url;
            player.play();
        } catch (e) {
            root.localSwitching = false;
            root.handleSourceFailure();
            return;
        }
        root.localSwitching = false;
        sourceWatchdog.restart();
    }

    function handleSourceFailure() {
        if (root.localSwitching || root.localStopping || root.localPlayingId === "") return;
        var now = Date.now();
        if (now - root.localFailAt < 250) return;
        root.localFailAt = now;
        if (root.localSrcIdx + 1 < root.localSources.length) {
            root.localSrcIdx += 1;
            root.startLocalSource();
        } else {
            root.failLocal();
        }
    }

    function failLocal() {
        sourceWatchdog.stop();
        root.localSwitching = true;
        try { player.stop(); } catch (e) {}
        root.localSwitching = false;
        root.localConnecting = false;
        root.localPaused = false;
        root.localFailed = true;
        root.localCounted = false;
    }

    function cancelLocal() {
        sourceWatchdog.stop();
        root.localSwitching = true;
        try { player.stop(); } catch (e) {}
        root.localSwitching = false;
        root.localConnecting = false;
        root.localPaused = false;
        root.localFailed = false;
        root.localCounted = false;
    }

    function stopLocalPlayer() {
        sourceWatchdog.stop();
        root.localStopping = true;
        root.localSwitching = true;
        root.localPlayingId = "";
        root.localPaused = false;
        root.localConnecting = false;
        root.localFailed = false;
        root.localCounted = false;
        root.localSources = [];
        root.localSrcIdx = 0;
        try {
            player.stop();
            player.source = "";
        } catch (e) {}
        root.localSwitching = false;
        root.localStopping = false;
    }

    function playLocal(id) {
        if (!root.localById[id]) return;
        if (root.localPlayingId === id) {
            if (root.localPaused) {
                root.resumeLocal();
                return;
            }
            if (root.localPlaying) {
                root.pauseLocal();
                return;
            }
            if (root.localConnecting) {
                root.cancelLocal();
                return;
            }
            // 上次失败：从第一个源重新试
            root.localCounted = false;
            root.localSources = root.buildSources(id);
            root.localSrcIdx = 0;
            root.startLocalSource();
            return;
        }
        root.localPlayingId = id;
        root.localPaused = false;
        root.localConnecting = true;
        root.localFailed = false;
        root.localCounted = false;
        root.localSources = root.buildSources(id);
        root.localSrcIdx = 0;
        root.startLocalSource();
    }

    function pauseLocal() {
        if (root.localPlayingId === "") return;
        sourceWatchdog.stop();
        root.localConnecting = false;
        root.localPaused = true;
        if (player.playbackState !== MediaPlayer.StoppedState) {
            player.pause();
        }
    }

    function resumeLocal() {
        if (root.localPlayingId === "") return;
        root.localPaused = false;
        root.localFailed = false;
        // 暂停久了直播流旧连接/缓冲会失效：继续播放不做原地续播，直接重连当前音源
        if (root.localSources.length === 0 || root.localSrcIdx >= root.localSources.length) {
            root.localSources = root.buildSources(root.localPlayingId);
            root.localSrcIdx = 0;
        }
        root.startLocalSource();
    }

    function toggleLocal() {
        if (!root.localState) return;
        if (root.localPlayingId === "") {
            var id = null;
            if (root.localState.lastId && root.localById[root.localState.lastId]) {
                id = root.localState.lastId;
            } else {
                var rec = root.recentIds();
                if (rec.length) id = rec[0];
            }
            if (!id) {
                var all = root.allIds();
                if (all.length) id = all[0];
            }
            if (id) root.playLocal(id);
            return;
        }
        if (root.localPaused) {
            root.resumeLocal();
        } else if (root.localPlaying) {
            root.pauseLocal();
        } else if (root.localConnecting) {
            root.cancelLocal();
        } else {
            root.playLocal(root.localPlayingId);
        }
    }

    function stepLocal(dir) {
        if (!root.localState) return;
        var list = root.recentIds();
        if (list.length === 0) {
            var favs = root.localState.favorites || [];
            list = favs.filter(function (x) { return !!root.localById[x]; });
        }
        if (list.length === 0) list = root.allIds();
        if (list.length === 0) return;
        var cur = root.localPlayingId || root.localState.lastId || "";
        var i = list.indexOf(cur);
        var next;
        if (i < 0) next = dir > 0 ? list[0] : list[list.length - 1];
        else next = list[(i + dir + list.length) % list.length];
        if (!next) return;
        if (next === root.localPlayingId) {
            if (root.localPaused) root.resumeLocal();
            return;
        }
        root.playLocal(next);
    }

    function persistLocalPlayed(id) {
        if (!root.localState) return;
        var st = root.cloneState(root.localState);
        var hist = [];
        for (var i = 0; i < st.history.length; i++) {
            if (st.history[i] !== id) hist.push(st.history[i]);
        }
        hist.unshift(id);
        st.history = hist.slice(0, 40);
        st.lastId = id;
        root.localState = st;
        root.helperCall("play " + id, function (out) {
            var s = root.parseState(out);
            if (s) root.applyLocalState(s);
        });
    }

    function toggleFavLocal() {
        if (!root.localState) return;
        var id = root.localPlayingId || root.localState.lastId || "";
        if (!id || !root.localById[id]) return;
        var st = root.cloneState(root.localState);
        var idx = st.favorites.indexOf(id);
        if (idx >= 0) st.favorites.splice(idx, 1);
        else st.favorites.push(id);
        root.localState = st;
        root.helperCall("fav " + id, function (out) {
            var s = root.parseState(out);
            if (s) root.applyLocalState(s);
        });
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
