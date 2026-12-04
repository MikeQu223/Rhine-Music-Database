import QtQuick
import QtQuick.Controls.Basic as Controls
import QtQuick.Window
import QtQuick.Dialogs
import Rhine.Native 1.0

// UI 叠加层：HUD、透明输入层、表单、搜索框、窗口边框与性能面板。
// FG 下这一层按显示帧率重新叠加在真实帧和插值帧之上（插值帧只对 3D 有意义），
// 所以它必须与 Scene3D.qml 彻底分离。默认路径下仍由 Main.qml 的 Window 直接承载，
// 层级、坐标与交互保持与拆分前完全一致。
//
// 与原 Main.qml 的差异只有两类，且都不改变行为：
//   1. 原来读 root.stageScale / root.stageWidth / root.height / root.visibility 的地方，
//      改成自身属性或宿主注入（见下面的 stageScale/stageWidth/hostWindow/frameless）。
//   2. 原来被 Main.qml 用 id 直接引用的 inputLayer / accountField / captchaField，
//      现在在组件内部，宿主改为调用 focusInputLayer() / clearCredentials()。
Item {
    id: overlay
    objectName: "overlayRoot"

    // 舞台换算：原来是 Window 上的 root.stageScale 与 root.stageWidth。
    // 默认由 Main.qml 注入；不注入时按自身尺寸回退，这样 FG 宿主只设置尺寸
    // 也能得到同一套舞台坐标。height 为 0 时避免除零（离屏窗口创建到设尺寸之间会短暂为 0）。
    property real stageScale: height > 0 ? height / 1080 : 1
    property real stageWidth: width / stageScale

    // 受控呈现使用原生 QWindow；默认路径由 Main.qml 注入 QML Window。
    readonly property bool controlledHost: typeof rhineHostWindow !== "undefined" && rhineHostWindow !== null
    readonly property bool windows: Qt.platform.os === "windows"
    readonly property bool controlledMetalHost: Qt.platform.os === "osx" && controlledHost
    property Window hostWindow: null
    readonly property var chromeHostWindow: windows && controlledHost ? rhineHostWindow : hostWindow
    property bool frameless: controlledHost && Qt.platform.os === "windows"
    readonly property bool ios: Qt.platform.os === "ios"
    readonly property bool compactLayout: rhine.state.compactLayout === true
    readonly property bool glassPage: width > height && rhine.state.glassPage === true
    readonly property real textScale: rhine.state.textScale || 1
    readonly property bool phoneLogin: rhine.state.modal === "login" && rhine.state.loginMethod === "phone"
    // 背景和原生按钮共用快捷键层。手机号表单可输入时，离屏宿主可以从该层补回焦点。
    readonly property bool phoneLoginNeedsFocus: phoneLogin && accountField.visible && !accountField.readOnly &&
        !accountField.activeFocus && !captchaField.activeFocus

    function hitArea(hit) {
        return Qt.rect(hit.x, hit.y, hit.width, hit.height);
    }

    // 原 Main.qml 直接引用组件内部的 id，拆层后改为函数调用，效果等价。
    function focusInputLayer() {
        inputLayer.forceActiveFocus();
    }
    // 离屏窗口失去焦点后按当前面板恢复，不能把输入框焦点一律交回快捷键层。
    function restoreInputFocus() {
        if (settingsSearchInput.visible && rhine.state.settingsSearchFocus) {
            settingsSearchInput.forceActiveFocus();
            return;
        }
        if (!windows) {
            focusInputLayer();
            return;
        }
        if (phoneLogin && accountField.visible) {
            if (!accountField.activeFocus && !captchaField.activeFocus) {
                accountField.forceActiveFocus();
            }
        } else if (searchInput.visible && searchInput.enabled) {
            searchInput.forceActiveFocus();
        } else if (formFields.visible && accountField.enabled) {
            accountField.forceActiveFocus();
        } else {
            inputLayer.forceActiveFocus();
        }
    }
    function clearCredentials() {
        accountField.text = "";
        captchaField.text = "";
    }

    Connections {
        target: rhine
        function onClearCredentials() {
            overlay.clearCredentials();
        }
    }
    Loader {
        active: overlay.windows ? overlay.controlledHost : overlay.controlledMetalHost
        sourceComponent: LocalMusicDialogs {
            hostWindow: overlay.windows ? overlay.chromeHostWindow : Window.window
            backend: rhine
        }
    }
    Loader {
        sourceComponent: Item {
            id: pluginDialogs

            readonly property var nativeParent: overlay.controlledHost ? rhineHostWindow : overlay.hostWindow

            function openDialog(dialog) {
                dialog.parentWindow = nativeParent;
                dialog.open();
                // 受控 Linux 窗口只有 QWindow。桌面未提供原生文件框时，Qt Quick 回退需要 QQuickWindow。
                if (Qt.platform.os === "linux" && overlay.controlledHost && !dialog.visible) {
                    fallback.activeDialog = dialog;
                    fallback.show();
                    dialog.parentWindow = fallback;
                    dialog.open();
                }
            }

            function closeFallback() {
                fallback.activeDialog = null;
                fallback.hide();
            }

            Window {
                id: fallback
                property var activeDialog: null
                title: "导入莱茵插件"
                width: 720
                height: 520
                transientParent: pluginDialogs.nativeParent
                modality: Qt.WindowModal
                flags: Qt.Dialog
                onClosing: {
                    if (activeDialog) {
                        activeDialog.close();
                    }
                }
            }
            FileDialog {
                id: pluginPackageDialog
                objectName: "pluginPackageDialog"
                title: "导入插件包"
                nameFilters: ["莱茵插件包 (*.rhineplugin)"]
                onVisibleChanged: rhine.playSurfaceSound(visible)
                onAccepted: {
                    pluginDialogs.closeFallback();
                    rhine.importPluginPackage(selectedFile);
                }
                onRejected: pluginDialogs.closeFallback()
            }
            FolderDialog {
                id: pluginFolderDialog
                objectName: "pluginFolderDialog"
                title: "导入插件文件夹"
                onVisibleChanged: rhine.playSurfaceSound(visible)
                onAccepted: {
                    pluginDialogs.closeFallback();
                    rhine.importPluginFolder(selectedFolder);
                }
                onRejected: pluginDialogs.closeFallback()
            }
            FolderDialog {
                id: downloadDirectoryDialog
                objectName: "downloadDirectoryDialog"
                title: "选择音乐下载目录"
                onVisibleChanged: rhine.playSurfaceSound(visible)
                onAccepted: {
                    pluginDialogs.closeFallback();
                    rhine.setDownloadDirectory(selectedFolder);
                }
                onRejected: pluginDialogs.closeFallback()
            }
            Connections {
                target: rhine
                function onPluginPackageRequested() {
                    pluginDialogs.openDialog(pluginPackageDialog);
                }
                function onPluginImportRequested() {
                    pluginDialogs.openDialog(pluginFolderDialog);
                }
                function onDownloadDirectoryRequested() {
                    pluginDialogs.openDialog(downloadDirectoryDialog);
                }
            }
        }
    }
    // 竖屏歌词页的封面色彩背景独立于 HUD，避免背景动画触发整张 HUD 重绘。
    LyricsBackdrop {
        id: lyricsBackdrop
        anchors.fill: parent
        engine: rhine
        playbackActive: rhine.state.playbackActive === true
        reducedMotion: rhine.state.reduced === true
        darkTheme: rhine.state.dark === true
        controlsOpacity: {
            const value = rhine.state.lyricsControlsOpacity;
            return value === undefined ? 1 : value;
        }
        controlsTop: (rhine.state.lyricsControlsTop || 0) / 1080
        opacity: rhine.state.playerModeProgress || 0
        visible: overlay.compactLayout && rhine.state.modal === "" && (rhine.state.playerModeProgress || 0) > 0.001
    }
    Hud {
        anchors.fill: parent
        engine: rhine
    }
    // 透明 QML 输入层使用原舞台坐标；可见画面由同一份字形和材质绘制。
    MouseArea {
        id: inputLayer
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton
        focus: true
        onPressed: function (mouse) {
            forceActiveFocus();
            // 双指捏合期间不让第一根手指的事件继续驱动单指旋转。
            if (viewerPinch.active) {
                return;
            }
            rhine.pointer("pointerdown", mouse.x / overlay.stageScale, mouse.y / overlay.stageScale);
        }
        onPositionChanged: function (mouse) {
            if (viewerPinch.active) {
                return;
            }
            rhine.pointer("pointermove", mouse.x / overlay.stageScale, mouse.y / overlay.stageScale);
        }
        onReleased: function (mouse) {
            if (viewerPinch.active) {
                return;
            }
            rhine.pointer("pointerup", mouse.x / overlay.stageScale, mouse.y / overlay.stageScale);
        }
        onExited: rhine.pointer("pointerleave", 0, 0)
        onCanceled: rhine.pointer("pointercancel", 0, 0)
        onWheel: function (wheel) {
            rhine.wheelInput(wheel.x / overlay.stageScale, wheel.y / overlay.stageScale, wheel.pixelDelta.y, wheel.angleDelta.y);
            wheel.accepted = true;
        }
        Keys.onPressed: function (event) {
            event.accepted = rhine.keyEvent(event.key, event.modifiers, event.text, event.isAutoRepeat);
        }
    }
    // 阻止事件进入资料库
    MouseArea {
        objectName: "playerBarInputShield"
        property var region: rhine.state.playerBounds
        visible: !!region
        x: region ? region.x * overlay.stageScale : 0
        y: region ? region.y * overlay.stageScale : 0
        width: region ? region.width * overlay.stageScale : 0
        height: region ? region.height * overlay.stageScale : 0
        hoverEnabled: true
        acceptedButtons: Qt.AllButtons
        cursorShape: Qt.ArrowCursor
        onEntered: {
            rhine.pointer("pointercancel", 0, 0);
            rhine.pointer("pointerleave", 0, 0);
        }
        onPressed: inputLayer.forceActiveFocus()
        onWheel: function (wheel) {
            wheel.accepted = true;
        }
    }
    // ── 键盘快捷键（两条路径共用这一份） ──
    //
    // 默认路径有真实 QQuickWindow，Qt.WindowShortcut 即可；FG 路径的离屏窗口没有平台窗口，
    // 永远不会被激活，快捷键地图匹配不到 WindowShortcut，必须显式声明 Qt.ApplicationShortcut。
    //
    // QML Shortcut 只在平台事件路径里被处理：直接 sendEvent 到离屏窗口不经过快捷键地图，
    // 任何 context 都不会触发，所以 FG 不能靠转发事件实现快捷键。
    readonly property int shortcutContext: {
        if (windows) {
            return controlledHost ? Qt.ApplicationShortcut : Qt.WindowShortcut;
        }
        return hostWindow === null ? Qt.ApplicationShortcut : Qt.WindowShortcut;
    }
    // The offscreen host needs ApplicationShortcut, but auxiliary windows have their own F11.
    // Scope window actions to the real host so Qt does not treat the two bindings as ambiguous.
    readonly property bool hostShortcutsEnabled: !controlledHost || rhineHostWindow.active
    Shortcut {
        sequences: [StandardKey.Quit]
        context: overlay.shortcutContext
        onActivated: Qt.quit()
    }
    Shortcut {
        sequences: Qt.platform.os === "osx" ? [StandardKey.FullScreen, "F11"] : ["F11"]
        context: overlay.shortcutContext
        enabled: overlay.hostShortcutsEnabled
        onActivated: rhine.toggleFullscreen()
    }
    Shortcut {
        sequence: "F10"
        context: Qt.WindowShortcut
        enabled: !overlay.controlledHost
        onActivated: rhine.action("performance:toggle")
    }
    Item {
        id: controls
        width: overlay.stageWidth
        height: 1080
        scale: overlay.stageScale
        transformOrigin: Item.TopLeft
        Repeater {
            model: rhine.hits
            delegate: Item {
                id: hitItem
                required property var modelData
                readonly property bool backdrop: modelData.action === "archive:overview:panel" || modelData.action === "settings:dismiss-options"
                readonly property bool collectionDetails: modelData.action === "music:directory-info"
                readonly property bool radioOption: modelData.radio === true
                property rect area: overlay.hitArea(modelData)
                x: area.x
                y: area.y + (rhine.state.modal && !modelData.fixed ? rhine.state.modalOffset || 0 : 0)
                width: area.width
                height: area.height
                Accessible.ignored: backdrop || radioOption
                Accessible.role: Accessible.Button
                Accessible.name: modelData.label
                Accessible.onPressAction: rhine.action(modelData.action)
                Loader {
                    anchors.fill: parent
                    active: hitItem.radioOption
                    clip: true
                    sourceComponent: Item {
                        readonly property real unit: rhine.state.compactUnit || 1
                        Controls.RadioDelegate {
                            id: option
                            readonly property color accent: rhine.state.dark ? "#f2ac29" : "#805600"
                            y: hitItem.modelData.fullTop - hitItem.area.y
                            width: hitItem.width / parent.unit
                            height: hitItem.modelData.fullHeight / parent.unit
                            scale: parent.unit
                            transformOrigin: Item.TopLeft
                            padding: 10
                            spacing: 8
                            text: hitItem.modelData.label
                            checked: hitItem.modelData.checked
                            font.family: rhineFontFamily
                            font.pixelSize: 14
                            font.weight: checked ? Font.DemiBold : Font.Normal
                            focusPolicy: Qt.NoFocus
                            palette.text: rhine.state.dark ? "#eceee2" : "#121314"
                            indicator: Text {
                                x: option.mirrored ? option.leftPadding : option.width - width - option.rightPadding
                                y: (option.height - height) / 2
                                width: 18
                                horizontalAlignment: Text.AlignHCenter
                                text: "✓"
                                font.pixelSize: 16
                                color: option.accent
                                visible: option.checked
                            }
                            background: Rectangle {
                                color: "transparent"
                                border.width: hitItem.modelData.focused ? 1 : 0
                                border.color: option.accent
                            }
                            onClicked: rhine.action(hitItem.modelData.action)
                        }
                    }
                }
                MouseArea {
                    anchors.fill: parent
                    enabled: !hitItem.radioOption
                    hoverEnabled: true
                    cursorShape: backdrop ? Qt.ArrowCursor : Qt.PointingHandCursor
                    onEntered: rhine.pointer("pointerleave", 0, 0)
                    onPositionChanged: function (mouse) {
                        // 集合标题可点击时，继续将悬停坐标交给 HUD 显示截断的全名。
                        if (hitItem.collectionDetails) {
                            const p = mapToItem(controls, mouse.x, mouse.y);
                            rhine.pointer("pointermove", p.x, p.y);
                        }
                    }
                    onExited: {
                        if (hitItem.collectionDetails) {
                            rhine.pointer("pointerleave", 0, 0);
                        }
                    }
                    onPressed: {
                        inputLayer.forceActiveFocus();
                        if (!overlay.ios) {
                            rhine.action(modelData.action);
                        }
                    }
                    onClicked: {
                        if (overlay.ios) {
                            rhine.action(modelData.action);
                        }
                    }
                    onWheel: function (wheel) {
                        var p = mapToItem(inputLayer, wheel.x, wheel.y);
                        rhine.wheelInput(p.x / overlay.stageScale, p.y / overlay.stageScale, wheel.pixelDelta.y, wheel.angleDelta.y);
                        wheel.accepted = true;
                    }
                }
            }
        }
        // 检索与个人库
        MouseArea {
            id: searchScrollArea
            // 空列表的登录按钮由上面的 Repeater 响应，只有结果行需要拦截拖动。
            visible: !overlay.compactLayout && rhine.state.resultListHasRows === true
            enabled: visible
            x: rhine.state.searchListX || 0
            y: (rhine.state.searchListY || 0) + (rhine.state.modalOffset || 0)
            width: rhine.state.searchListWidth || 0
            height: rhine.state.searchListHeight || 0
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            property real dragOriginY: 0
            property real lastDragY: 0
            property bool dragged: false
            onEntered: rhine.pointer("pointerleave", 0, 0)
            onPressed: {
                if (rhine.state.closing) {
                    return;
                }
                dragOriginY = mouse.y;
                lastDragY = mouse.y;
                dragged = false;
            }
            onPositionChanged: function (mouse) {
                if (!pressed || rhine.state.closing) {
                    return;
                }
                if (Math.abs(mouse.y - dragOriginY) > 6) {
                    dragged = true;
                }
                if (dragged) {
                    // 拖拽距离先换算成窗口像素，再沿用手势层的滚轮换算。
                    var p = mapToItem(inputLayer, mouse.x, mouse.y);
                    var previous = mapToItem(inputLayer, mouse.x, lastDragY);
                    var delta = p.y - previous.y;
                    if (delta !== 0) {
                        rhine.wheelInput(p.x / overlay.stageScale, p.y / overlay.stageScale, delta, 0);
                        lastDragY = mouse.y;
                    }
                }
            }
            onReleased: {
                if (rhine.state.closing || dragged) {
                    return;
                }
                var px = (rhine.state.searchListX || 0) + mouse.x;
                var py = (rhine.state.searchListY || 0) + mouse.y;
                for (var index = 0; index < rhine.hits.length; ++index) {
                    var hit = rhine.hits[index];
                    var area = overlay.hitArea(hit);
                    var inside = px >= area.x && px <= area.x + area.width && py >= area.y && py <= area.y + area.height;
                    var scrollable = hit.action.indexOf("music:result:") === 0 || hit.action.indexOf("music:expand:") === 0
                                  || hit.action.indexOf("music:search-play:") === 0;
                    if (inside && scrollable) {
                        rhine.action(hit.action);
                        break;
                    }
                }
            }
            onWheel: function (wheel) {
                var p = mapToItem(inputLayer, wheel.x, wheel.y);
                rhine.wheelInput(p.x / overlay.stageScale, p.y / overlay.stageScale, wheel.pixelDelta.y, wheel.angleDelta.y);
                wheel.accepted = true;
            }
        }
    }
    TouchInput {
        stage: overlay
        backend: rhine
    }
    // 封面查看页的触控：单指拖动交给 inputLayer → NativeViewer 做球面旋转；
    // 双指捏合走与桌面滚轮同一条通路做缩放；双指拖动（质心位移）做平移。
    // 只收触摸屏事件，桌面鼠标与滚轮语义不变。
    PinchHandler {
        id: viewerPinch
        target: null
        acceptedDevices: PointerDevice.TouchScreen
        enabled: !!rhine.state.viewer
        // 双指平移的差分锚点：上一次质心的场景坐标。
        property point lastPan: Qt.point(0, 0)
        // 把双指质心相对上次的位移转发成 pan（x/y 是舞台像素增量，与
        // NativeViewer::pointer 的 "pan" 分支约定一致）。同时挂两个信号是
        // 双保险：Qt 版本不同，translationChanged 与 centroidChanged 哪个存在
        // 都能触发；都存在时第二次调用位移差为 0，天然幂等。
        function forwardPan() {
            if (!active) {
                return;
            }
            const now = centroid.scenePosition;
            const dx = now.x - lastPan.x;
            const dy = now.y - lastPan.y;
            lastPan = now;
            // 首帧质心坐标未就绪时的异常跳变直接丢弃，防止画面甩飞。
            if (dx === 0 && dy === 0 || Math.abs(dx) > overlay.width * 0.4 || Math.abs(dy) > overlay.height * 0.4) {
                return;
            }
            rhine.pointer("pan", dx / overlay.stageScale, dy / overlay.stageScale);
        }
        onActiveChanged: {
            if (active) {
                // 第二根手指落下时结束可能已开始的单指旋转，避免两个手势叠加。
                rhine.pointer("pointercancel", 0, 0);
            }
            // 手势开始/结束时重置差分锚点；active 瞬间质心可能未就绪，
            // forwardPan 的大位移保护会兜住这种情况。
            lastPan = active ? centroid.scenePosition : Qt.point(0, 0);
        }
        // Qt 6 的 activeScale 没有 onActiveScaleChanged：它的 NOTIFY 是
        // scaleChanged(delta)，delta 就是这一帧捏合距离的乘法变化量。
        onScaleChanged: function (delta) {
            if (!active || !isFinite(delta) || delta <= 0) {
                return;
            }
            // wheelInput 的正 delta 在 viewer 里缩小相机半径（放大画面）。
            // 350 来自 NativeViewer 的 pow(0.95, 0.7*|delta|*0.01) 与 -delta*8 的换算：
            // 让 log(捏合比例) 线性映射到与桌面滚轮同样的缩放速度。
            const p = centroid.scenePosition;
            rhine.wheelInput(p.x / overlay.stageScale, p.y / overlay.stageScale, Math.log(delta) * 350, 0);
        }
    }
    // 双指质心位移 → 平移。Connections 的函数语法在信号不存在时只会静默跳过
    // （不会像 onXxx: 属性赋值那样让整个 Overlay 加载失败）。
    Connections {
        target: viewerPinch
        function onTranslationChanged() {
            viewerPinch.forwardPan();
        }
        function onCentroidChanged() {
            viewerPinch.forwardPan();
        }
    }
    // 验证码只在输入组件和单次登录请求中短暂存在，提交后立即清空。
    Item {
        id: formFields
        visible: rhine.state.modal === "playlist-form" || overlay.phoneLogin
        x: (rhine.state.inputX || 0) * overlay.stageScale
        y: (rhine.state.modalOffset || 0) * overlay.stageScale
        width: (rhine.state.inputWidth || 0) * overlay.stageScale
        height: overlay.height
        opacity: rhine.state.modalOpacity || 0
        onVisibleChanged: {
            accountField.text = "";
            captchaField.text = "";
            if (visible) {
                accountField.forceActiveFocus();
            }
        }
        readonly property bool accountVisible: !overlay.compactLayout || !!rhine.state.compactaccount
        readonly property bool captchaVisible: !overlay.compactLayout || !!rhine.state.compactcaptcha
        readonly property bool submitVisible: !overlay.compactLayout || !!rhine.state.compactsubmit
        readonly property real accountTop: overlay.compactLayout && rhine.state.compactaccount ? rhine.state.compactaccount.y : 430
        readonly property real captchaTop: overlay.compactLayout && rhine.state.compactcaptcha ? rhine.state.compactcaptcha.y : 541
        readonly property real submitTop: overlay.compactLayout && rhine.state.compactsubmit ? rhine.state.compactsubmit.y : (rhine.state.modal === "login" ? 611 : 530)
        function submit() {
            if (rhine.state.modal === "login" && rhine.state.loginBusy) {
                return;
            }
            rhine.submitForm(accountField.text, captchaField.text);
            captchaField.text = "";
        }
        Rectangle {
            id: accountBackground
            visible: formFields.accountVisible
            x: 0
            y: formFields.accountTop * overlay.stageScale
            width: rhine.state.modal === "login" ? parent.width - 180 * overlay.stageScale : parent.width
            height: 55 * overlay.stageScale
            color: rhine.state.dark ? "#30312b" : "#d9d8ce"
            border.width: 1
            border.color: accountField.activeFocus ? "#929876" : (rhine.state.dark ? "#66675e" : "#a29f92")
        }
        TextInput {
            id: accountField
            objectName: "accountField"
            visible: formFields.accountVisible
            anchors.fill: accountBackground
            leftPadding: 14 * overlay.stageScale
            rightPadding: leftPadding
            verticalAlignment: TextInput.AlignVCenter
            color: rhine.state.dark ? "#eeeeeb" : "#161914"
            font.pixelSize: 19 * overlay.stageScale * overlay.textScale
            cursorVisible: activeFocus && !rhine.performance.idle
            maximumLength: rhine.state.modal === "login" ? 11 : 100
            readOnly: rhine.state.modal === "login" && rhine.state.loginBusy
            inputMethodHints: rhine.state.modal === "login" ? Qt.ImhDigitsOnly : Qt.ImhNone
            Accessible.name: rhine.state.modal === "playlist-form" ? "歌单名称" : "手机号码"
            KeyNavigation.tab: captchaField.visible ? captchaField : null
            Keys.onReturnPressed: {
                if (rhine.state.modal !== "login") {
                    formFields.submit();
                } else {
                    captchaField.forceActiveFocus();
                }
            }
            Keys.onEscapePressed: rhine.action("close-modal")
        }
        Rectangle {
            visible: rhine.state.modal === "login" && formFields.accountVisible
            x: parent.width - width
            y: formFields.accountTop * overlay.stageScale
            width: 170 * overlay.stageScale
            height: 55 * overlay.stageScale
            enabled: !rhine.state.loginBusy && rhine.state.smsRetrySeconds === 0 && accountField.text.length === 11
            color: "#777b60"
            opacity: enabled ? 1 : 0.5
            Text {
                anchors.centerIn: parent
                text: rhine.state.smsRetrySeconds > 0 ? rhine.state.smsRetrySeconds + " 秒后重发" : "发送验证码"
                color: "#f0eee5"
                font.pixelSize: 14 * overlay.stageScale * overlay.textScale
            }
            Accessible.role: Accessible.Button
            Accessible.name: "发送短信验证码"
            Accessible.onPressAction: {
                if (enabled) {
                    rhine.sendLoginCode(accountField.text);
                }
            }
            MouseArea {
                anchors.fill: parent
                onClicked: rhine.sendLoginCode(accountField.text)
            }
        }
        Rectangle {
            id: captchaBackground
            visible: rhine.state.modal === "login" && formFields.captchaVisible
            x: 0
            y: formFields.captchaTop * overlay.stageScale
            width: parent.width
            height: 55 * overlay.stageScale
            color: rhine.state.dark ? "#30312b" : "#d9d8ce"
            border.width: 1
            border.color: captchaField.activeFocus ? "#929876" : (rhine.state.dark ? "#66675e" : "#a29f92")
        }
        TextInput {
            id: captchaField
            objectName: "captchaField"
            visible: rhine.state.modal === "login" && formFields.captchaVisible
            anchors.fill: captchaBackground
            leftPadding: 14 * overlay.stageScale
            rightPadding: leftPadding
            verticalAlignment: TextInput.AlignVCenter
            color: rhine.state.dark ? "#eeeeeb" : "#161914"
            font.pixelSize: 19 * overlay.stageScale * overlay.textScale
            cursorVisible: activeFocus && !rhine.performance.idle
            maximumLength: 8
            readOnly: rhine.state.loginBusy
            inputMethodHints: Qt.ImhDigitsOnly | Qt.ImhSensitiveData
            Accessible.name: "短信验证码"
            KeyNavigation.backtab: accountField
            Keys.onReturnPressed: formFields.submit()
            Keys.onEscapePressed: rhine.action("close-modal")
        }
        Rectangle {
            visible: formFields.submitVisible
            x: parent.width - width
            y: formFields.submitTop * overlay.stageScale
            enabled: rhine.state.modal !== "login" || !rhine.state.loginBusy
            width: 170 * overlay.stageScale
            height: 36 * overlay.stageScale
            color: "#777b60"
            opacity: enabled ? 1 : 0.5
            Text {
                anchors.centerIn: parent
                text: rhine.state.modal === "login" ? "登录 →" : "保存 →"
                color: "#f0eee5"
                font.pixelSize: 14 * overlay.stageScale * overlay.textScale
            }
            Accessible.role: Accessible.Button
            Accessible.name: "提交表单"
            Accessible.onPressAction: formFields.submit()
            MouseArea {
                anchors.fill: parent
                onClicked: formFields.submit()
            }
        }
    }
    Repeater {
        model: overlay.ios ? ["seek"] : ["seek", "volume"]
        delegate: MouseArea {
            required property string modelData
            property var region: rhine.state[modelData]
            readonly property bool glassSeek: modelData === "seek" && rhine.state.glassPlayer === true
            readonly property bool showGlassSeekFocus: glassSeek && enabled && (containsMouse || pressed)
            visible: !!region
            enabled: visible && !rhine.state.closing
            hoverEnabled: glassSeek
            x: region ? region.x * overlay.stageScale : 0
            // 播放栏固定在窗口下沿，不随弹窗入场偏移。
            y: region ? region.y * overlay.stageScale : 0
            width: region ? region.width * overlay.stageScale : 0
            height: region ? region.height * overlay.stageScale : 0
            cursorShape: Qt.PointingHandCursor
            onShowGlassSeekFocusChanged: {
                if (modelData === "seek") {
                    rhine.setGlassSeekExpanded(showGlassSeekFocus);
                }
            }
            onPressed: function (mouse) {
                rhine.adjustPlayer(modelData, mouse.x, width);
            }
            onPositionChanged: function (mouse) {
                if (pressed) {
                    rhine.adjustPlayer(modelData, mouse.x, width);
                }
            }
        }
    }
    Rectangle {
        visible: searchInput.visible
        x: searchInput.x
        y: searchInput.y
        width: searchInput.width
        height: searchInput.height
        readonly property bool nativeGlass: overlay.glassPage && rhine.state.nativeGlassPage === true
        color: nativeGlass && rhine.state.glassInsetColor
            ? rhine.state.glassInsetColor : (rhine.state.dark ? "#ffffff" : "#141613")
        // 玻璃遮罩下由 Qt 补齐输入区域的底色，保留文字、光标及输入法绘制。
        opacity: nativeGlass ? (searchInput.playlistSearch ? 1 : (rhine.state.modalOpacity || 0))
            : overlay.glassPage || searchInput.modalSearch ? 0 : (rhine.state.modalOpacity || 0) * 0.045
    }
    TextInput {
        id: searchInput
        objectName: "musicSearchInput"
        readonly property bool playlistSearch: rhine.state.playlistSearchActive === true
        readonly property bool playlistPageSearch: rhine.state.playlistSearchScoped === true
        readonly property bool modalSearch: rhine.state.modal === "search" || rhine.state.modal === "saved"
        readonly property real inputOffset: playlistSearch ? 0 : (rhine.state.modalOffset || 0)
        readonly property real searchFontSize: {
            if (playlistSearch) {
                return 14;
            }
            if (overlay.compactLayout) {
                return 14 * rhine.state.compactUnit;
            }
            return 22;
        }
        readonly property string searchPlaceholder: {
            if (playlistPageSearch) {
                return "搜索当前歌单中的歌曲、歌手或专辑";
            }
            if (playlistSearch) {
                return "搜索当前歌单内的歌曲";
            }
            if (rhine.state.localMusic) {
                return "检索本地歌曲、歌手、专辑或文件夹";
            }
            return "搜索歌曲、歌手、专辑或歌单";
        }
        readonly property color searchTextColor: {
            if (modalSearch || playlistSearch) {
                return rhine.state.dark ? "#e9e7da" : "#222a25";
            }
            return rhine.state.dark ? "#ebebeb" : "#141613";
        }
        verticalAlignment: TextInput.AlignVCenter
        leftPadding: overlay.compactLayout ? 0 : (playlistSearch ? 14 : 18) * overlay.stageScale
        rightPadding: 14 * overlay.stageScale
        renderType: Text.NativeRendering
        visible: (modalSearch || playlistSearch) && (!overlay.compactLayout || rhine.state.compactInputVisible === true)
        enabled: !rhine.state.closing
        x: (rhine.state.inputX || 0) * overlay.stageScale
        y: ((rhine.state.inputY || 302) + inputOffset) * overlay.stageScale
        width: (rhine.state.inputWidth || 0) * overlay.stageScale
        height: (rhine.state.inputHeight || 54) * overlay.stageScale
        font.family: rhineFontFamily
        font.pixelSize: Math.min(searchFontSize * overlay.stageScale * overlay.textScale,
                                 Math.max(searchFontSize * overlay.stageScale, height - 8 * overlay.stageScale))
        color: searchTextColor
        opacity: overlay.compactLayout || playlistSearch ? 1 : (rhine.state.modalOpacity || 0)
        clip: true
        cursorVisible: activeFocus && !rhine.performance.idle
        selectByMouse: true
        Accessible.name: searchPlaceholder
        function syncTextFromState() {
            if (playlistSearch) {
                text = rhine.state.detailQuery || "";
            } else {
                text = rhine.state.query || "";
            }
        }
        onTextEdited: rhine.query(text)
        onVisibleChanged: {
            if (visible) {
                syncTextFromState();
                forceActiveFocus();
            } else {
                inputLayer.forceActiveFocus();
            }
        }
        onPlaylistPageSearchChanged: {
            if (visible) {
                syncTextFromState();
            }
        }
        Keys.onEscapePressed: {
            if (playlistSearch) {
                rhine.action("music:playlist-search-close");
            } else {
                rhine.action("close-modal");
            }
        }
        function submitSearch(event) {
            if (inputMethodComposing) {
                event.accepted = false;
                return;
            }
            event.accepted = true;
            if (event.isAutoRepeat) {
                return;
            }
            if (playlistSearch) {
                rhine.action("music:playlist-search-close");
            } else {
                rhine.searchAccepted(text, event.modifiers);
            }
        }
        Keys.onReturnPressed: function (event) { submitSearch(event) }
        Keys.onEnterPressed: function (event) { submitSearch(event) }
        Text {
            anchors.fill: parent
            visible: !searchInput.playlistSearch && searchInput.text.length === 0 && !searchInput.preeditText
            text: searchInput.searchPlaceholder
            font: searchInput.font
            leftPadding: searchInput.leftPadding
            verticalAlignment: Text.AlignVCenter
            color: (rhine.state.modal === "search" || rhine.state.modal === "saved") ? (rhine.state.dark ? "#a2aa9d" : "#626b60") : "#777777"
        }
    }
    Rectangle {
        id: settingsSearchBackground
        readonly property var region: rhine.state.settingsSearchRect
        readonly property real designUnit: overlay.compactLayout
            ? (rhine.state.compactUnit || 1) * overlay.stageScale : overlay.stageScale
        visible: !!region
        opacity: overlay.compactLayout ? 1 : (rhine.state.modalOpacity ?? 0)
        enabled: !rhine.state.closing
        x: region ? region.x * overlay.stageScale : 0
        y: region ? region.y * overlay.stageScale : 0
        width: region ? region.width * overlay.stageScale : 0
        height: region ? region.height * overlay.stageScale : 0
        color: overlay.compactLayout ? "transparent"
            : overlay.glassPage && rhine.state.glassInsetColor ? rhine.state.glassInsetColor
            : (rhine.state.dark ? "#222924" : "#f0efe5")
        border.width: overlay.compactLayout ? 0 : Math.max(1, overlay.stageScale)
        border.color: settingsSearchInput.activeFocus ? "#d5a348" : rhine.state.dark ? "#596052" : "#a4aa9a"
        Text {
            objectName: "settingsSearchPlaceholder"
            anchors.fill: settingsSearchInput
            verticalAlignment: Text.AlignVCenter
            visible: settingsSearchInput.text.length === 0 && !settingsSearchInput.preeditText
            font: settingsSearchInput.font
            color: overlay.compactLayout ? (rhine.state.dark ? "#a1ad99" : "#525654")
                                         : (rhine.state.dark ? "#aeb6a5" : "#60685a")
            text: "搜索设置"
        }
        TapHandler {
            enabled: overlay.compactLayout
            onTapped: {
                settingsSearchInput.forceActiveFocus();
                Qt.inputMethod.show();
            }
        }
        TextInput {
            id: settingsSearchInput
            objectName: "settingsSearchInput"
            anchors.fill: parent
            anchors.leftMargin: (overlay.compactLayout ? 38 : 14) * settingsSearchBackground.designUnit
            anchors.rightMargin: 14 * settingsSearchBackground.designUnit
            readonly property string pageText: rhine.state.settingsSearchText || ""
            readonly property bool pageFocused: rhine.state.settingsSearchFocus === true
            verticalAlignment: TextInput.AlignVCenter
            font.family: rhineFontFamily
            font.pixelSize: (overlay.compactLayout ? 14 : 16) * settingsSearchBackground.designUnit *
                overlay.textScale
            color: overlay.compactLayout ? (rhine.state.dark ? "#eceee2" : "#121314")
                                         : (rhine.state.dark ? "#e9e7da" : "#222a25")
            clip: true
            selectByMouse: true
            maximumLength: 200
            Accessible.name: "搜索设置"
            onTextEdited: rhine.settingsSearch(text)
            onPageTextChanged: {
                if (text !== pageText)
                    text = pageText;
            }
            onPageFocusedChanged: {
                if (pageFocused && visible) {
                    forceActiveFocus();
                } else if (activeFocus) {
                    if (overlay.compactLayout)
                        Qt.inputMethod.hide();
                    inputLayer.forceActiveFocus();
                }
            }
            onActiveFocusChanged: {
                if (activeFocus)
                    rhine.action("settings:search");
            }
            Keys.onPressed: function (event) {
                if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                    rhine.key(event.key === Qt.Key_Backtab || (event.modifiers & Qt.ShiftModifier) ? "Backtab" : "Tab", false);
                    event.accepted = true;
                }
            }
            function submitSearch(event) {
                if (inputMethodComposing) {
                    event.accepted = false;
                    return;
                }
                if (!event.isAutoRepeat)
                    rhine.key("Enter", false);
            }
            Keys.onReturnPressed: function (event) { submitSearch(event) }
            Keys.onEnterPressed: function (event) { submitSearch(event) }
            Keys.onEscapePressed: rhine.key("Escape", false)
        }
    }

    // 两条呈现路径共用真实宿主的窗口按钮、拖动与边缘缩放。
    Loader {
        id: chromeLoader
        anchors.fill: parent
        z: 999
        active: overlay.chromeHostWindow !== null
        sourceComponent: WindowChrome {
            window: overlay.hostWindow
            nativeWindow: overlay.windows ? overlay.chromeHostWindow : null
            onMinimizeRequested: rhine.minimizeWindow()
            enabled: overlay.frameless
            visible: enabled && overlay.chromeHostWindow.visibility !== Window.FullScreen
            dark: rhine.state.dark === true
        }
    }
    Loader {
        anchors.fill: parent
        z: 1000
        sourceComponent: PerformancePanel {}
    }
}
