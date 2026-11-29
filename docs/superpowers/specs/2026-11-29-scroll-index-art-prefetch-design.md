# Flutter 滚动索引与图片预热设计

日期：2026-11-29

状态：设计已获批准；实现前等待用户审阅本规格。

## 目标

把两个独立的滚动热点分开处理：

1. **发现页与“我的音乐”图格**：让索引准备、图片读取与 Canvas 绘制分层；按数据代次预索引，在滚动时只读取可见窗口及相邻一行，减少滑动后的加载显示延迟和往返重复请求。
2. **主资料库**：消除拖动期间跨 controller、state、HUD 的重复全量投影和查找；以不可变索引快照维持当前的选中、目录、分页、惯性和吸附语义。

验收以可重复的操作/命令数量与缓存请求计数证明滚动成本不再随总条目数增长；设备帧耗时需在实现后单独测量，不预先承诺 FPS 收益。

## 方案比较

- **仅在 painter 裁剪**：代码改动小，但绘制前的列表映射、图库全量扫描、`_collectionsDigest()` 和选中项线性查找仍发生在滚动帧中。
- **缓存整份投影**：可避免部分重复映射，但若缓存签名仍扫描列表，或 key 只比较长度，会留下 O(N) 开销或同长度替换后的陈旧数据；图库也仍需遍历所有 tile 才能跳过屏外项。
- **按 generation 构建索引 + 可见窗口读取**（采用）：在数据变化时由有界 worker 准备不可变快照；滚动帧只读 count/index 和可见窗口。图片 I/O 与 UI 绘制使用独立边界，预取和缓存受限。

## 共用后台与版本模型

- 建立数据索引 worker pool。索引任务只在源数据代次变化时提交，不在 pointer move、惯性帧或每帧 build 中启动 isolate。初始 CPU 并发上限为 `max(1, min(4, Platform.numberOfProcessors - 1))`；按独立 lane/数据分组提交任务，保留一个核心给 UI，队列有界。
- 每个任务携带单调 generation 与源数据身份。结果含原始 global index、条目总数和需要的不可变行/身份索引。只有仍匹配当前 generation 的结果可原子发布；过期排队任务可丢弃，已运行任务的迟到结果忽略。新源数据与对应索引必须成对发布，UI 不得混用 generation；索引未就绪时保持上一代完整快照或由页面加载状态替代。
- 源失效必须处理不可变列表引用替换及显式版本，不得只用 `.length`。保留已有 catalog/query/directory/phase 等 cache key 维度。同长度替换、账号/目录切换必须生成新快照。
- worker 只处理纯 Dart 数据；Canvas、`PortraitCanvas`、`ui.Image` 和 Flutter UI state 留在 UI/图像引擎侧。测量 isolate 数据传输开销；若传输复制成为瓶颈，避免在滚动时序列化，并在数据载入边界优化传输格式。

## 图片 I/O 与轻缓存

- 把 `BasicArtCache` 的网络请求及同步文件系统工作（路径存在/大小检查、读取、原子写入、裁剪与 prune）移到长驻 I/O isolate。缓存目录仍由宿主在主 isolate 解析后传入；`HttpClient` 在 worker 内创建。使用有界请求队列，初始同时下载上限 4，优先级为当前可见请求高于预取请求；同 URL 的可见和预取请求合并。队列满时先移除过期预取，不能丢可见请求。
- 文件读写和请求仍遵守现有边界：单项 4MiB、磁盘最多 16 条/16MiB、请求超时 12 秒；失败仍表现为图片 miss，不阻塞 UI。worker 销毁时关闭 client、端口和文件任务。目录/缓存接口可注入 fake worker/transport，以保持现有测试可控。
- `ui.Image` 不跨 isolate 传递，也不改 Flutter 图像引擎的异步解码。保留 512px decode 和 24 张解码图 LRU。调用现有 `BasicCoverImages.prime()` 预热滚动方向上相邻的一行；反向滚动时可预热上一行。预取复用 URL 去重和现有缓存，不扩张缓存容量；已完成的有效网络响应可写入磁盘缓存，但旧 Discover generation 的回调不能更新当前页面。
- `DiscoverArtwork` 现有 scope/generation 规则继续负责可见封面回调。预热不能更改当前可见 scope。解码回调仅在 image 对象仍有效、且请求 generation/生命周期匹配时通知 UI。

## 发现页与“我的音乐”图格

- **竖屏 Discover 网格及列表**：由 clip bounds、scroll offset、tile/row stride 计算首末可见行，再通过索引读取；不可先遍历全量 `entries`。全量 count 仍用于总高度、滚动上界和状态。部分露出的首末行仍绘制；动作 key 与命中保留原始 global index。
- **横屏 Discover**：保留 `DiscoverCard.visibleIndices` 的现有窗口计算；增加封面实际图像矩形与 viewport 的交集检查，封面完全不可见时不发出 image command/不触发查询。边缘可见条目的命中行为保持不变。
- **“我的音乐” likes/playlists**：保留 painter 当前的 `visibleRows` 逻辑；宿主只准备当前活动分支的数据，不在每次 scroll rebuild 时全量映射非活动页面。source identity/generation 变化时替换索引快照。
- **“我的音乐” gallery**：先按 scroll offset、clip bounds、网格 stride 求可见行区间，再读取 `tiles[index]`；保留原始 tile index、播放/导航 action、总高和边缘 hit。历史 Discover 上限为 200，暂不作为大列表优化重点。
- 绘制仍在 UI isolate；Canvas 命令数、行转换和索引读取量应按可见窗口及相邻预取行有界，而非按全数据规模增长。

## 主资料库滚动链路

- `SirenController` 在数据 generation 变化时，通过 index worker 为各 lane 构建 `BasicListItem` 快照及 `(kind, id) -> index` 身份索引。保留 `BasicViewState.laneItems` 对现有消费者的兼容性，或提供等价不可变索引访问器；同 generation 的 `_publish()` 直接复用，不再对全部 liked/local playlist 字段计算逐帧 digest。
- `_observeWindow`、拖动、放手和惯性路径只读取稳定索引的总数、nearest row 和目标条目，不重新构造完整 `basicLibraryItems`。`basicSelectedItemIndex` 保留 `(kind,id)` 身份语义；目录继续使用 `directory.index`，身份索引不命中时保留现有 fallback。不得按标题、固定偏移或仅按长度确定选中项。
- `_buildPortraitFrame` 仅在真正需要的目录/主页分支消费资料库条目；用 indexed/lazy row projection 只为 painter 的 `visibleRows` 构造可见 `PortraitRow`。行总数仍由完整 index 提供。
- 滚动事件不等待 worker、不创建 isolate；小数 `listPosition`、nearest-row 预览、抬手吸附、selected item、目录/专辑切换、最大滚动范围、分页触发和惯性行为保持原样。

## 分步交付

1. **规格**：提交本文档；用户审阅后再写实施计划。
2. **Worker 与缓存基础**：实现 generation 索引 worker、图片 I/O worker、优先队列/去重/生命周期及 fake transport 测试，单独提交。
3. **Discover 与“我的音乐”**：实现窗口读取、活动分支投影与一行预热；补命令、索引、action 和往返缓存测试，单独提交。
4. **主资料库**：接入 lane 快照/身份索引、可见行投影和 generation 失效；补控制器与滚动联动测试，单独提交。

各步只暂存本步文件，不 push，不把用户已有或无关文件纳入提交。

## 验证

- index worker：与既有 `basicLibraryItems`/页面投影结果一致；各 lane、directory、album、query、同长度替换、追加、账号变化都更新正确；generation 乱序时不发布旧结果；同 generation 重复拖动不重建索引。
- 图格：使用大列表/计数型 indexed source，在顶部、中部、末尾及部分露边界滚动，断言读取数与 image/hit 命令数只随可见行变化；滚动最大值、global index/action 和播放命中保持不变。覆盖 `test/basic/discover_columns_test.dart` 与 `test/hud/portrait_gallery_page_test.dart`。
- 图片 I/O：fake transport 断言同 URL 去重、最大并发、可见请求优先、过期预取丢弃、超时/失败恢复、磁盘容量与反向滚动缓存命中；覆盖 worker 关闭和旧 generation 迟到回调。复用 `test/basic/user_scope_152_test.dart` 与 `test/basic/final_acceptance_155_test.dart` 的缓存测试。
- 主资料库：覆盖 `kind/id` 选择、directory index、身份 fallback、小数位置、拖动预览、吸附、惯性、分页和 source replacement。保留 `test/hud/portrait_scroll_bounds_test.dart`、`test/basic/library_scroll_inertia_test.dart` 的既有边界。
- 实施后跑定向 Flutter tests 与 `dart analyze`。设备 profile 记录冷/热缓存的 UI/raster 帧间隔、索引构建耗时、图片请求/缓存命中、worker 并发峰值和内存；未测的设备帧结果如实标注。

## 非目标

- 不移动 `ui.Image`/Canvas 到 isolate，不在滚动帧派生 worker。
- 不改变视觉布局、命中语义、滚动手势、分页或控制器业务规则。
- 不增加第三方依赖；不扩大 LRU/磁盘缓存上限，除非 profile 数据证明现有预算不足并另行确认。
- 不以“更大 isolate 数量”替代有界队列、代次隔离、去重和性能测量。
