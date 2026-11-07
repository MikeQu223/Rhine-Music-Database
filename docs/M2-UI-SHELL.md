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

依赖方向固定为 tokens → responsive/motion → components → shell；组件不读取
路由或业务状态，外壳不直接摆放子页面。

## 2. 断点与窗口分类

`RhineBreakpoints.classify(shortestSide)` 只依赖窗口短边，保证横竖屏切换时
分类稳定：

| 短边 | 窗口类 | 典型场景 |
| --- | --- | --- |
| < 600 | `compact` | 手机竖屏 360×800、411×891；手机横屏 800×360 |
| 600 – 839.9 | `medium` | 小平板竖屏 600×800、桌面窄窗 1024×768 的短边 768 |
| >= 840 | `expanded` | 平板/桌面 1280×800、1280×900 |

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
| `sheetHandleWidth` / `sheetHandleHeight` | 36 / 4 | 底部弹层拖拽把手 |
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
- 任何层（顶栏、列表行、播放条、弹层、Toast）都不使用绝对定位叠放内容；
  列表行高不小于 48 dp，因此在 200% 字号下靠 `ConstrainedBox(minHeight:)` 增长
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
4. `RhineKeyboardAutoScroll` 在 inset 增长超过 8 dp 时，先按
   `Scrollable.ensureVisible` 把当前聚焦控件带回视口（纵向 55% 处，减弱动效时
   时长为 0）；没有聚焦控件、或焦点不在任何可滚动区域内时，才回退到把列表推到
   末尾。inset 回落（键盘收起）不触发滚动，列表停留在用户当前阅读位置。

## 6. 旋转后的状态保留

控制器是唯一状态源，旋转只改变几何，不重建状态：

| 状态 | 载体 | 旋转行为 |
| --- | --- | --- |
| 选中分区 | `RhineShellController.selectedIndex` | 保留 |
| 各分区滚动位置 | `scrollControllerFor(index)` + `scrollOffsetFor` | 先 `invalidateLayout()` 记录，再 `restoreScrollOffsets()` 回填 |
| 搜索草稿 | `draftController(id)`/`draftText(id)` | 同一 `TextEditingController` 实例，保留 |
| 标签页选中 | `tabIndexFor`/`selectTab` | 保留 |
| 弹层栈 | `modals`/`topModal` | 保留（旋转不关闭弹层） |
| 页面内滚动（PageStorage） | `pageBucket` | 保留 |

回填不是"一帧了事"：旋转后的第一帧列表可能尚未测量，`maxScrollExtent` 仍为 0，
此时偏移会保持 pending 而不是被夹到 0。外壳因此在一个几何变化后最多重试 3 帧
（`pendingScrollRestore` 为真才继续），失败则保留 pending 供下一次几何变化再试。
旋转不会销毁任何 `ScrollController`，所以不存在"旧 position 被提前 dispose"的泄漏。

## 7. 动效与减弱动效

- `rhinePageTransition` 在 `MediaQuery.disableAnimations` 为真时直接返回 child：
  首帧即完成，无隐式动画、无中间态。
- 过渡使用 `CurveTween` + `Animation.drive`，而不是 `CurvedAnimation`：
  `buildTransitions` 每帧都会执行，而 `CurvedAnimation` 会给父动画挂状态监听且
  从不移除，属于逐帧累加的监听泄漏。反向播放通过判断 `AnimationStatus.reverse`
  选用出场曲线来保持观感。
- 组件内的时长统一取 `context.rhineDuration(...)`，减弱动效时返回
  `Duration.zero`（导航指示条直接使用 `RhineMotion.base`，不再写 160 ms 字面量）。

## 8. 系统栏策略

- 两端都进入 edge-to-edge，状态栏与手势条背景透明，画布延伸到系统栏下方。
- 图标亮度跟随主题（深色画布用浅色图标），iOS 的 `statusBarBrightness` 取反；
  两个对比度强制开关都关闭，避免平台在字标上再刷一层灰色遮罩。
- 内容不自行绘制到系统栏下：外壳用 `SafeArea` 让出 `viewPadding`；弹层的
  遮罩层留在安全区之外，保证点击遮罩与手势返回一致。
- 系统栏外观是声明式的：`RhineSystemUiScope` 只在挂载与主题变化时请求
  edge-to-edge 并推一次样式，真正生效的是
  `AnnotatedRegion<SystemUiOverlayStyle>`；`RenderView` 每帧重新采样状态栏与
  手势条位置的注解，所以嵌套作用域卸载后外层注解自动重新生效，既不需要也不
  应该在 `dispose` 里回写宿主样式（`SystemChrome.latestStyle` 是仅测试可见
  API，生产代码不读取）。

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
  回到视口、无焦点回退到末尾、键盘收起不滚动、更换控制器重置 inset 记录）。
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
