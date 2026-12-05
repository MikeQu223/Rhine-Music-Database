import QtQuick

// 宽屏触摸沿用滚轮路由；竖屏正文、资料库列表与发现卡片栏使用独立的拖动手势。
Item {
    id: root
    required property var stage
    required property var backend
    width: stage.width
    height: stage.height

    function discoverGroupAt(stageX, stageY) {
        const zones = root.backend.state.discoverSwipeZones || [];
        for (let index = zones.length - 1; index >= 0; --index) {
            const zone = zones[index];
            const area = root.stage.hitArea(zone);
            if (stageX >= area.x && stageX <= area.x + area.width && stageY >= area.y && stageY <= area.y + area.height) {
                return zone.group || "";
            }
        }
        return "";
    }

    // iOS 的资料库场景保留指针拖动与长按；列表、弹层与详情使用触摸滚动。
    // 紧凑布局交给下面的专用手势，避免同一拖动触发两次滚轮。
    DragHandler {
        target: null
        acceptedDevices: PointerDevice.TouchScreen
        enabled: !root.stage.compactLayout && !root.backend.state.viewer &&
            (!root.stage.ios || root.backend.state.archiveTrackList ||
             !!root.backend.state.modal || root.backend.state.mode === "detail")
        xAxis.enabled: false
        property real previousY: 0
        onActiveChanged: previousY = 0
        onTranslationChanged: {
            if (active) {
                const delta = translation.y - previousY;
                previousY = translation.y;
                root.backend.wheelInput(centroid.scenePosition.x / root.stage.stageScale, centroid.scenePosition.y / root.stage.stageScale, delta / root.stage.stageScale, 0);
            }
        }
    }

    // 设置正文以稳定输入面接收点按和拖动，滚动过程中行重建也不会改变按压目标。
    MouseArea {
        id: settingsInput
        objectName: "settingsScrollInput"
        readonly property var region: root.backend.state.settingsScrollRect
        visible: !!region && !root.backend.state.closing && !root.backend.state.viewer
        x: region ? region.x * root.stage.stageScale : 0
        y: region ? region.y * root.stage.stageScale : 0
        width: region ? region.width * root.stage.stageScale : 0
        height: region ? region.height * root.stage.stageScale : 0
        property string pressedAction: ""

        onPressed: function (mouse) {
            root.stage.focusInputLayer();
            pressedAction = "";
            if (root.backend.stopSettingsFlick()) {
                return;
            }
            const stageX = (x + mouse.x) / root.stage.stageScale;
            const stageY = (y + mouse.y) / root.stage.stageScale;
            const hits = root.backend.hits;
            for (let index = hits.length - 1; index >= 0; --index) {
                const hit = hits[index];
                if (stageX >= hit.x && stageX <= hit.x + hit.width &&
                    stageY >= hit.y && stageY <= hit.y + hit.height) {
                    pressedAction = hit.action;
                    break;
                }
            }
        }
        onClicked: {
            if (pressedAction !== "") {
                root.backend.action(pressedAction);
            }
            pressedAction = "";
        }
        onCanceled: pressedAction = ""
        onWheel: function (wheel) {
            root.backend.wheelInput((x + wheel.x) / root.stage.stageScale,
                (y + wheel.y) / root.stage.stageScale, wheel.pixelDelta.y, wheel.angleDelta.y);
            wheel.accepted = true;
        }

        DragHandler {
            target: null
            acceptedDevices: PointerDevice.TouchScreen | PointerDevice.Mouse
            xAxis.enabled: false
            property real previousY: 0
            property real velocity: 0
            property real lastMoveMs: 0
            onActiveChanged: {
                if (active) {
                    settingsInput.pressedAction = "";
                    root.backend.stopSettingsFlick();
                    previousY = 0;
                    velocity = 0;
                    lastMoveMs = 0;
                }
            }
            onActiveTranslationChanged: {
                if (active) {
                    const delta = activeTranslation.y - previousY;
                    previousY = activeTranslation.y;
                    if (delta !== 0) {
                        root.backend.dragSettings(-delta / root.stage.stageScale);
                        velocity = -centroid.velocity.y / root.stage.stageScale;
                        lastMoveMs = Date.now();
                    }
                }
            }
            onGrabChanged: function (transition, point) {
                // 停顿后松手、系统取消或跨页面时都不续滑。
                if (transition === PointerDevice.UngrabExclusive && settingsInput.visible &&
                    Date.now() - lastMoveMs <= 90) {
                    root.backend.flickSettings(velocity);
                }
            }
        }
    }

    // 场景和列表各自接收从本区域开始的拖动，跨区后不切换手势所有者。
    Item {
        visible: root.stage.compactLayout && root.backend.state.mode === "archive" && !root.backend.state.modal &&
            !root.backend.state.viewer && !root.backend.state.lyricsMode && !root.backend.state.commentsMode
        width: root.stage.width
        height: (root.backend.state.archiveListY || 0) * root.stage.stageScale

        DragHandler {
            target: null
            acceptedDevices: PointerDevice.TouchScreen
            xAxis.enabled: false
            property real previousY: 0
            onActiveChanged: previousY = 0
            onTranslationChanged: {
                if (active) {
                    const delta = translation.y - previousY;
                    previousY = translation.y;
                    root.backend.wheelInput(centroid.scenePressPosition.x / root.stage.stageScale, centroid.scenePressPosition.y / root.stage.stageScale, root.stage.compactLayout ? delta : delta / root.stage.stageScale, 0);
                }
            }
        }
    }

    // 在稳定的输入面上区分点击与拖动，内容重绘时仍保留原来的手势目标。
    MouseArea {
        id: compactScrollInput
        objectName: "compactScrollInput"
        readonly property bool archive: root.backend.state.mode === "archive" && !root.backend.state.modal &&
            !root.backend.state.lyricsMode && !root.backend.state.commentsMode
        readonly property bool discover: root.backend.state.modal === "discover"
        readonly property var region: root.backend.state.compactScrollRect
        readonly property string gestureScope: [root.backend.state.modal, root.backend.state.mode,
            root.backend.state.lyricsMode, root.backend.state.commentsMode, root.width, root.height].join(":")
        visible: root.stage.compactLayout && !root.backend.state.closing && !root.backend.state.viewer &&
            (archive || !!region) && height > 0
        x: region ? region.x * root.stage.stageScale : 0
        y: (archive ? (root.backend.state.archiveListY || 0) : (region ? region.y : 0)) * root.stage.stageScale
        width: region ? region.width * root.stage.stageScale : root.width
        height: archive
            ? Math.max(0, ((root.backend.state.playerBounds || {}).y || 0) * root.stage.stageScale - y)
            : (region ? region.height * root.stage.stageScale : 0)
        acceptedButtons: Qt.LeftButton
        preventStealing: true
        hoverEnabled: true
        cursorShape: discover || hoverAction !== "" ? Qt.PointingHandCursor : Qt.ArrowCursor

        property bool gestureActive: false
        property bool archiveGesture: false
        property real originX: 0
        property real originY: 0
        property real previousX: 0
        property real previousY: 0
        property real velocity: 0
        property real lastMoveMs: 0
        property string axisLock: ""
        property string scrollGroup: ""
        property string pressedAction: ""
        property string hoverAction: ""

        function actionAt(mouseX, mouseY) {
            const stageX = (x + mouseX) / root.stage.stageScale;
            const stageY = (y + mouseY) / root.stage.stageScale;
            const hits = root.backend.hits;
            for (let index = hits.length - 1; index >= 0; --index) {
                const hit = hits[index];
                if (stageX >= hit.x && stageX <= hit.x + hit.width &&
                    stageY >= hit.y && stageY <= hit.y + hit.height) {
                    return hit.action;
                }
            }
            return "";
        }

        function finishGesture(released) {
            if (!gestureActive) {
                return;
            }
            gestureActive = false;
            const action = pressedAction;
            pressedAction = "";
            if (archiveGesture) {
                root.backend.action("mobile:archive-release");
            }
            if (!released) {
                return;
            }
            if (axisLock === "" && action !== "") {
                root.backend.action(action);
            } else if (axisLock !== "" && Date.now() - lastMoveMs <= 90) {
                root.backend.flickCompactScroll(velocity, axisLock === "x" ? scrollGroup : "");
            }
        }

        onPressed: function (mouse) {
            root.stage.focusInputLayer();
            const stoppedFlick = root.backend.stopCompactFlick();
            gestureActive = true;
            archiveGesture = archive;
            originX = mouse.x;
            originY = mouse.y;
            previousX = mouse.x;
            previousY = mouse.y;
            velocity = 0;
            lastMoveMs = Date.now();
            axisLock = "";
            scrollGroup = discover ? root.discoverGroupAt((x + mouse.x) / root.stage.stageScale,
                (y + mouse.y) / root.stage.stageScale) : "";
            pressedAction = stoppedFlick ? "" : actionAt(mouse.x, mouse.y);
            if (archiveGesture) {
                root.backend.pointer("pointercancel", 0, 0);
                root.backend.action("mobile:archive-begin");
            }
        }

        onPositionChanged: function (mouse) {
            if (!gestureActive) {
                hoverAction = actionAt(mouse.x, mouse.y);
                return;
            }
            if (axisLock === "") {
                const dx = Math.abs(mouse.x - originX);
                const dy = Math.abs(mouse.y - originY);
                if (dx > 6) {
                    pressedAction = "";
                }
                if ((discover ? Math.max(dx, dy) : dy) <= 6) {
                    return;
                }
                axisLock = dx > dy && scrollGroup !== "" ? "x" : "y";
            }
            const horizontal = axisLock === "x";
            const delta = horizontal ? mouse.x - previousX : mouse.y - previousY;
            previousX = mouse.x;
            previousY = mouse.y;
            if (delta === 0) {
                return;
            }
            const distance = -delta / root.stage.stageScale;
            const now = Date.now();
            const elapsed = Math.max(8, now - lastMoveMs);
            const sample = distance * 1000 / elapsed;
            // 反向拖动立即采用新方向；连续同向采样对短时抖动做平滑。
            velocity = sample * velocity <= 0 || elapsed > 90 ? sample : .65 * sample + .35 * velocity;
            lastMoveMs = now;
            root.backend.dragCompactScroll(distance, horizontal ? scrollGroup : "");
        }

        onReleased: finishGesture(visible)
        onCanceled: finishGesture(false)
        onExited: hoverAction = ""
        onGestureScopeChanged: finishGesture(false)
        onVisibleChanged: {
            if (!visible) {
                finishGesture(false);
            }
        }
        onWheel: function (wheel) {
            const stageX = (x + wheel.x) / root.stage.stageScale;
            const stageY = (y + wheel.y) / root.stage.stageScale;
            const group = discover ? root.discoverGroupAt(stageX, stageY) : "";
            const dx = wheel.pixelDelta.x || wheel.angleDelta.x / 8;
            const dy = wheel.pixelDelta.y || wheel.angleDelta.y / 8;
            if (group !== "" && Math.abs(dx) > Math.abs(dy)) {
                root.backend.dragCompactScroll(-dx / root.stage.stageScale, group);
            } else {
                root.backend.wheelInput(stageX, stageY, wheel.pixelDelta.y, wheel.angleDelta.y);
            }
            wheel.accepted = true;
        }
    }

    // 歌词和评论的页头下拉保留原来的独立手势。
    MouseArea {
        visible: root.stage.compactLayout && (root.backend.state.lyricsMode || root.backend.state.commentsMode) && !root.backend.state.modal
        y: 60 * root.stage.stageScale * (root.backend.state.compactUnit || 1)
        width: root.width
        height: 96 * root.stage.stageScale * (root.backend.state.compactUnit || 1)
        preventStealing: true
        property real originY: 0
        property bool moved: false
        property string tapAction: ""
        onPressed: function (mouse) {
            root.backend.stopCompactFlick();
            originY = mouse.y;
            moved = false;
            tapAction = "";
            const px = mouse.x / root.stage.stageScale;
            const py = (y + mouse.y) / root.stage.stageScale;
            // 与 QML 控件的堆叠顺序一致，优先处理后绘制的行内按钮。
            for (let index = root.backend.hits.length - 1; index >= 0; --index) {
                const hit = root.backend.hits[index];
                if (px >= hit.x && px <= hit.x + hit.width && py >= hit.y && py <= hit.y + hit.height) {
                    tapAction = hit.action;
                    break;
                }
            }
        }
        onPositionChanged: function (mouse) {
            if (!pressed || (!moved && Math.abs(mouse.y - originY) < 6)) {
                return;
            }
            moved = true;
            const prefix = root.backend.state.commentsMode ? "mobile:comments-drag:" : "mobile:lyrics-drag:";
            root.backend.action(prefix + Math.max(0, mouse.y - originY) / root.stage.stageScale);
        }
        onReleased: {
            if (moved) {
                root.backend.action(root.backend.state.commentsMode ? "mobile:comments-release" : "mobile:lyrics-release");
            } else if (tapAction) {
                root.backend.action(tapAction);
            }
        }
        onCanceled: {
            root.backend.action(root.backend.state.commentsMode ? "mobile:comments-drag:0" : "mobile:lyrics-drag:0");
            root.backend.action(root.backend.state.commentsMode ? "mobile:comments-release" : "mobile:lyrics-release");
        }
    }
}
