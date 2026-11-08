# M2 · UI 外壳几何与输入法策略

本文件记录 M2（外壳、组件层、响应式令牌）在静态层面的最终契约：断点分类、
几何令牌、布局归属、输入法（IME）与系统栏策略、旋转后的状态保留、动效降级，
以及验证方式与已知限制。

## 1. 范围

| 目录 | 内容 |
| --- | --- |
| `lib/ui/core/tokens/` | 颜色、字体、间距/尺寸、动效、主题与 `BuildContext` 扩展 |
| `lib/ui/core/responsive/` | 断点与窗口分类、`RhineLayout`/`RhineMetrics`、`RhineMediaQuery`、系统栏 |
| `lib/ui/core/motion/` | 页面/弹层过渡与 `RhinePageRoute`/`RhineSheetRoute` |
| `lib/ui/core/components/` | 顶栏、导航栏、标签栏、列表行、播放条、弹层、状态视图、Toast 等 |
| `lib/ui/shell/` | `RhineShell`、控制器（选中分区/弹层栈/滚动与草稿记忆）、弹层渲染层 |

依赖方向：`responsive`/`motion` 提供布局与动效原语，`tokens` 的主题依赖
`responsive` 的布局契约（`rhine_theme.dart` 与 `rhine_context.dart` 都 import
`rhine_breakpoints.dart`），`components` 依赖两者，`shell` 依赖全部。反向依赖
不存在：组件不 import `shell/`，也不读取路由或业务状态。

## 2. 断点与窗口分类

`RhineBreakpoints.classify(shortestSide)` 只依赖窗口短边，保证横竖屏切换时
分类稳定：

| 短边 | 窗口类 | 典型场景 |
| --- | --- | --- |
| < 600 | `compact` | 手机竖屏 360×800、411×891；手机横屏 800×360 |
| 600 – 839.9 | `medium` | 小平板竖屏 600×800、1280×800（短边 800）、1024×768（短边 768） |
| >= 840 | `expanded` | 1280×900、1920×1080 这类短边不小于 840 的窗口 |

- `RhineBreakpoints.compactMax = 600`、`mediumMax = 840` 是两个唯一的分界常量；
  测试（`test/ui/core/rhine_layout_test.dart`）在 599.9/600、839.9/840 两侧取值。
- `twoPane = isLandscape || isTablet`，因此 `medium` 竖屏也进入双栏。
- 舞台缩放 `stageScale = clamp(height / 1080, 0.75, 1.25)`；竖屏与平板的字号
  不走缩放，横屏按比例缩放并在 `RhineTypeScale.landscape` 内设置下限。
- 期望值在测试中是字面量表（而非复算实现公式），避免"测试复述实现"。

## 3. 几何令牌（`RhineSizes`）

组件不再内嵌设计像素值，全部集中在 `lib/ui/core/tokens/rhine_spacing.dart`：

| 令牌 | 值 (dp) | 用途 |
| --- | --- | --- |
| `minTouchTarget` | 48 | 可交互目标下限（WCAG 2.5.5 / Material） |
| `minVisualTarget` | 40 | 视觉图形下限，小于触控目标时由外层补足 |
| `brandBlockCompact` / `brandBlock` | 156 / 220 | 顶栏字标块最大宽度 |
| `topBarRuleCompact` / `topBarRule` | 28 / 34 | 顶栏字标与库名之间的竖分隔线高度 |
| `navIndicatorWidth` | 18 | 底部导航选中指示条宽度 |
| `tabIndicatorWidth` | 24 | 标签栏选中下划线宽度 |
| `coverCompact` / `coverLarge` | 40 / 52 | 播放条封面尺寸 |
| `listSelectionBar` | 22 | 列表行左侧选中条高度 |
| `listNumberColumn` | 30 | 列表行序号列宽 |
| `sheetHandleWidth` / `sheetHandleHeight` | 36 / 4 | 底部弹层顶部把手（纯装饰，不接手势） |
| `statusMaxWidth` | 420 | 空态/错误态正文最大宽度 |
| `actionMinWidth` | 88 | 对话框按钮最小宽度（高度用 `minTouchTarget`） |

`RhineMetrics.forLayout` 负责随窗口类变化的尺寸（顶栏 54/52/64、导航 46/50、
播放条 64/68/92、列表行 52/48/56、页边距 12/20），组件只读取 metrics，不再
自行判断窗口类来拼尺寸。

## 4. 布局契约

- `compact` 竖屏：顶栏 → 单栏内容 → 底部导航 → 播放条；导航与播放条同时
  可见时，内容区高度 = 可视高度 − 顶栏 − 导航 − 播放条。
- 双栏（横屏或平板）：索引栏宽度 = 可用宽度 × `splitFraction`（竖屏平板
  `1/2.4 ≈ 0.4167`，横屏 `0.40`，均夹在 `[0.38, 0.42]`），右侧为舞台；
  两栏之间是 1 dp 分隔线，不叠加内边距。
- 横屏 + 键盘：`RhineMetrics.immersiveKeyboard` 为真，顶栏、底部导航与播放条
  全部让位，只保留索引与舞台，避免"键盘上只剩一条缝"。
- 键盘下的最小可见行数由 `landscapeThreeRowKeyboardInset`
  （`360 − 3 × 48 = 216`）表达：800×360、inset 216 时仍保留 3 行 48 dp 列表行；
  inset 240 时退化为 2 行 + 可滚动余量。
- 内容排版不使用绝对定位叠放：顶栏、列表行、播放条都在 Column/Row 的正常流里。
  只有覆盖层（弹层遮罩 `rhine_modal_layer.dart`、外壳 `Stack`、Toast）使用
  `Stack`/`Positioned.fill` 铺满宿主，它们不参与内容尺寸计算。
- 列表行高不小于 48 dp，因此在 200% 字号下靠 `ConstrainedBox(minHeight:)` 增长
  而不是裁剪。

## 5. 输入法（IME）几何策略

原则：**键盘高度只在最外层应用一次。**

1. 外壳的 `Scaffold` 使用 `resizeToAvoidBottomInset: true`，body 会随
   `viewInsets.bottom` 收缩；`RhineShell` 在把弹层挂到 body 内之前，把
   `MediaQuery.viewInsets.bottom` 清零，于是 `RhineModalSheet` 不会第二次抬升。
2. `RhineModalSheet` 的高度上限取 `min(布局视口高度 − inset, 父约束最大高度) − 16`：
   - 在外壳内，父约束已是键盘收缩后的 body，取 `min` 不会超出 body；
   - 在独立路由（`showRhineSheet`）内没有父级收缩，只能靠布局视口减去 inset，
     此时 `AnimatedPadding` 负责实际抬升。
3. 弹层正文始终是 `SingleChildScrollView`，因此 inset 变化只会改变可视高度，
   不会产生溢出；`AnimatedPadding` 的时长取 `RhineMotion.fast`，减弱动效时为 0。
4. `RhineKeyboardAutoScroll` 是给分区自行包在滚动区域外的能力，
   `RhineShell` 不会自动挂载它（列表归属由功能层决定）。一次键盘入场会跨多帧：
   inset 相对稳定基线增长超过 8 dp 时，第一帧按 `Scrollable.ensureVisible`
   （`keepVisibleAtEnd`）做一次带动画的归位（时长取组件的 `duration`，减弱动效
   时为 0）；后续增长帧只做零时长纠偏，让聚焦控件跟住最终视口，而不会每帧重启
   动画。聚焦控件本身是 `EditableText` 时直接让位——框架已在 `didChangeMetrics`
   里做过一次 caret 归位，重复滚动只会互相打架。没有聚焦控件、或焦点不在任何
   可滚动区域内时，才回退到把列表推到末尾。
   inset 回落（键盘收起，逐帧或一步到位）只更新基线并重新 arm，本身不滚动，因此
   下一次打开仍会归位；列表停留在用户当前阅读位置。控制器被替换时只递增
   generation 丢弃已排队的归位，不改基线——已经打开的键盘不会被误判成新增长。
   外壳内 inset 取自 `RhineShellScope.layout.keyboardInset`：`Scaffold` 会把
   body 的 `viewInsets.bottom` 清零（收缩由它自己完成），直接读 `MediaQuery`
   永远是 0；独立使用（无外壳）时才回退到 `MediaQuery.viewInsets`。

## 6. 旋转后的状态保留

控制器是唯一状态源，旋转只改变几何，不重建状态：

| 状态 | 载体 | 旋转行为 |
| --- | --- | --- |
| 选中分区 | `RhineShellController.selectedIndex` | 保留 |
| 各分区滚动位置 | `scrollControllerFor(index)` + `scrollOffsetFor` | 先 `invalidateLayout()` 记录并标记待回填分区，再 `restoreScrollOffsets()` 回填 |
| 搜索草稿 | `draftController(id)`/`draftText(id)` | 同一 `TextEditingController` 实例，保留 |
| 标签页选中 | `tabIndexFor`/`selectTab` | 保留 |
| 弹层栈 | `modals`/`topModal` | 保留（旋转不关闭弹层） |
| 页面内滚动（PageStorage） | `pageBucket` | 保留 |

回填不是"一帧了事"：旋转后的第一帧列表可能尚未测量，`maxScrollExtent` 仍为 0，
此时该分区保持 pending 而不是被夹到 0。pending 按分区记录
（`Set<int>`，`pendingScrollRestore` 表示集合非空）：一个尚未布局的分区不会
拖住其他分区。外壳在一个几何变化后最多重试 3 帧，每轮重试都显式
`ensureVisualUpdate()`（post-frame 回调本身不调度帧），预算用尽时调用
`cancelScrollRestore()` 清空，避免过期偏移长期挂起。用户对某分区滚动或
`scrollToTop` 会立即取消该分区的 pending。旋转不会销毁任何 `ScrollController`，
所以不存在"旧 position 被提前 dispose"的泄漏。

## 7. 动效与减弱动效

- `rhinePageTransition` 在 `MediaQuery.disableAnimations` 为真时直接返回 child：
  首帧即完成，无隐式动画、无中间态。
- 过渡使用 `CurveTween` + `Animation.drive`，而不是 `CurvedAnimation`：
  `buildTransitions` 每帧都会执行，而 `CurvedAnimation` 会给父动画挂状态监听且
  从不移除，属于逐帧累加的监听泄漏。
- 进、出使用同一条 `easeOutCubic`（`_rhineTransitionCurve`）：曲线不在 builder
  里按 `AnimationStatus` 切换，因为中途反向（push 未结束就 pop）会让同一帧跳到
  另一条曲线的值，弹层的位移与透明度共用这条曲线时尤其明显。需要方向化曲线时
  应改用能跨帧持有 `CurvedAnimation` 的 StatefulWidget，而不是在 build 里新建。
- 组件内的时长统一取 `context.rhineDuration(...)`，减弱动效时返回
  `Duration.zero`（导航指示条直接使用 `RhineMotion.base`，不再写 160 ms 字面量）。

## 8. 系统栏策略

- 两端都进入 edge-to-edge，状态栏与手势条背景透明，画布延伸到系统栏下方。
- 图标亮度跟随主题（深色画布用浅色图标），iOS 的 `statusBarBrightness` 取反；
  两个对比度强制开关都关闭，避免平台在字标上再刷一层灰色遮罩。
- 内容不自行绘制到系统栏下：外壳的 `SafeArea` 让出 `MediaQueryData.padding`
  （top/left/right；bottom 为 false，底部由播放条自己的 `SafeArea(top: false)`
  处理，导航栏无系统 inset 需求）；弹层的遮罩层留在安全区之外，保证点击遮罩与
  手势返回一致。
- 系统栏外观是声明式的：`RhineSystemUiScope` 只在挂载与主题变化时请求
  edge-to-edge，并调用一次命令式 `RhineSystemUi.apply` 预置 `SystemChrome`
  的样式缓存——真正持续生效的是 `AnnotatedRegion<SystemUiOverlayStyle>`；
  `RenderView` 每帧重新采样状态栏与手势条位置的注解，所以嵌套作用域卸载后
  外层注解自动重新生效，既不需要也不应该在 `dispose` 里回写宿主样式
  （`SystemChrome.latestStyle` 是仅测试可见 API，生产代码不读取）。
- 这条链路有两个前提：采样点必须落在某层 `AnnotatedRegion` 的 `sized` 覆盖
  范围内，双双未命中时 `RenderView` 直接早退、保留上一次样式；因此稳态外壳应
  常驻并作为主要注解来源；外壳挂载前与卸载后的启动/加载阶段由 `RhineApp`
  外层 scope 兜底，不要用 `SystemChrome` 直接覆盖样式。

## 9. 验证

- 静态校验：本阶段按要求未运行 `flutter`/`dart`/`pub`/`build`/`test`/
  `analyze`/Gradle/adb，所有结论来自代码审读与既有测试的断言对照。
- 布局与令牌：`test/ui/core/rhine_layout_test.dart`（7 个基准窗口、
  `stageScale` 字面量表、`RhineMetrics` 结果高度与可见行数）、
  `rhine_geometry_tokens_test.dart`（令牌值 + 组件不再内嵌字面量）、
  `rhine_tokens_test.dart`（字体、主题、动效）。
- 组件：`test/ui/components/rhine_components_test.dart`（48 dp 触控目标、
  键盘下弹层可滚动而不溢出、竖屏确认走底部弹层）。
- 外壳：`test/ui/shell/rhine_shell_test.dart`（单栏/双栏、旋转后分区/草稿/
  滚动位置/弹层保留、横屏键盘沉浸、返回键逐个出栈、键盘自动滚动）、
  `rhine_shell_controller_test.dart`（索引、弹层栈、滚动与草稿记忆）。
- 键盘避让：`test/ui/shell/rhine_keyboard_auto_scroll_test.dart`（聚焦控件
  回到视口、无焦点回退到末尾、键盘收起不滚动、键盘增长后的最终帧纠偏、重开
  键盘重新归位、同 inset 交换不额外滚动；中间帧增长与同帧增长未单独断言）。
- 弹层：`test/ui/shell/rhine_modal_layer_test.dart`（Escape 与
  `dismissibleByBack`、遮罩点击策略、焦点进入与归还、竖屏底部弹层 /
  横屏对话框）。
- 系统栏：`test/ui/core/rhine_system_ui_test.dart`（注解样式、edge-to-edge
  请求、嵌套作用域卸载后外层注解重新生效）。
- 截图：`test/ui/rhine_golden_test.dart` 与 `rhine_shell_golden_test.dart`
  覆盖 7 个窗口 × 明暗两套主题，默认跳过，需 `--dart-define=RHINE_GOLDENS=true`
  并生成基准图后才能比对。

### 已知静态限制

- 未编译/未跑测试，因此不能排除拼写级错误；所有改动均以既有断言与导入路径
  人工核对。
- 基准图未生成（需要真实字体与设备无关的光栅化环境），golden 断言仍为跳过状态。
- 弹层渲染层（焦点陷阱、Escape 键）在并行工作中独立演进，本文只描述其与
  几何/输入法相关的契约。
