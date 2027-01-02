# MojiDeck 架构与分步实施计划

## 数据模型

用系统 SQLite 管理分类、使用记录和后续索引。迁移由 `PRAGMA user_version` 驱动，建表与内置数据写入同一事务。数据库连接只归 `LibraryStore` actor 所有，UI 接收可跨隔离域传递的值。原图和缓存存放在数据库外，方便重新生成缓存。

### 已落地的 v1

| 表 | 字段 | 约束与用途 |
| --- | --- | --- |
| `items` | `id, kind, content, aliases, favorite, pinned` | 主键 id。内置文本使用固定的 `builtin:` 加原文。kind 支持 emoji、kaomoji、gif、png、jpeg，v1 只读写前两种。收藏和置顶列预留给管理窗口 |
| `groups` | `id, title, icon, position, builtin` | 稳定 ID 与展示名分离，内置组使用 SF Symbol 名。最近使用为派生视图 |
| `memberships` | `group_id, item_id, position` | 复合主键，两侧外键级联删除关联。同一条目在不同分类可独立排序，删除分类不删条目 |
| `usage` | `item_id, use_count, last_used` | 条目外键兼主键，复制完成或按键已投递时原子累加，时间取最大值 |

实际 DDL、预编译语句绑定和错误回滚见 [LibraryStore.swift](../MojiDeck/Library/LibraryStore.swift)。内置目录升级应按 ID 增量更新名称、别名与顺序，避免重建 usage。遇到未知高版本数据库时不覆盖，回到内存内置库并显示提示。

### 已落地的 v2

`media(item_id PK, sha256 UNIQUE, width, height, byte_count, frames, imported_at)` 关联 items。原图按 UUID 与实际格式命名，items.content 存文件名，items.aliases 存原始显示名。新增图库分组，迁移保持 v1 数据和 usage。当前版本使用有序 ID 索引与按需详情读取。数据库中不存放原始图像二进制。

### 已落地的 v3

新增 groups.cover_id、media.trashed_at、item_tags 和 duplicates。标签使用 (item_id, tag) 唯一约束，重复记录按 (item_id, filename) 累加。分组和图片排序分别使用 groups.position 与 memberships.position。批量修改统一在 SQLite 事务中执行。

### 已落地的 v4

`index_state` 保存单例暂停标志和模型修订号。`local_index` 以 media.item_id 为主键和外键，存储任务标识、OCR 文本、归一化向量及两个阶段各自的错误。媒体插入触发器在同一事务中建立待处理记录，老库在迁移时补齐。详见 [IndexStore.swift](../MojiDeck/Indexing/IndexStore.swift)。

## Phase 1 · 快速面板，已实现

1. `LSUIElement` 和 `NSStatusItem` 提供后台入口。启动时只注册一个普通全局热键，首次呼出才打开 SQLite。热键切换先注册新组合，失败时保留旧组合。菜单栏可独立呼出。
2. `AppDelegate` 保存呼出时的前台应用，通过辅助功能查询选区末尾的插入点，在其所在屏幕的可见区域定位，无法获取时使用鼠标位置。以 [.nonactivatingPanel](https://developer.apple.com/documentation/appkit/nswindow/stylemask-swift.struct/nonactivatingpanel) 初始化窗口，让它临时接收键盘输入，保持原应用在前台。只有面板可见时存在外部鼠标点击监视器。Esc、失去键窗口状态或发送都会收起并释放面板。
3. `PickerView` 使用 LazyVGrid。普通分类 8 列，包含颜文字的结果 3 列。只在面板外层使用 [glassEffect](https://developer.apple.com/documentation/swiftui/view/glasseffect%28_%3Ain%3A%29)，编译器低于 Swift 6.2 或系统低于 macOS 26 时回退到系统材质。开启降低透明度时采用窗口底色。输入法有 marked text 时保留候选操作。
4. `PickerModel` 按空白分词，各词都要命中。完整别名每词 10 分，子串 4 分，历史次数最多加 5 分。同分保持内置顺序。最近使用单独按时间倒序。152 条文本在内存过滤，图片按异步 SQL 查询返回的稳定 ID 顺序显示。
5. `PasteService` 根据权限、目标进程和当前剪贴板状态选择手动复制或 [按 PID 投递](https://developer.apple.com/documentation/coregraphics/cgevent/posttopid%28_%3A%29)。通过 [changeCount](https://developer.apple.com/documentation/appkit/nspasteboard/changecount) 防止延迟恢复覆盖新的复制结果。按键投递只代表已尝试粘贴。

验收覆盖真实 NSPanel 键窗口与前台应用、网格键盘操作、混合别名、SQLite 重开、外键、独立剪贴板、连续发送和修饰键。系统权限授权后的端到端插入需要在真实目标中另验。

## Phase 2 · 媒体导入、缓存与发送，已实现

1. `ImportSession` 将多选或拖放的文件逐个交给 `MediaStager` actor，与 SQLite 和主线程隔离。用 256 KiB 分块计算 SHA-256 并保存到同卷暂存文件。检查 ImageIO 实际类型、文件结束标记、尺寸、帧数和逐帧缩略图解码状态。严格检查结束标记可能拒绝带额外尾部数据的图片。限制详见 [README](../README.md)。
2. `LibraryStore` 用 BEGIN IMMEDIATE 保护查重和写入。摘要相同且内容相同的条目直接跳过，原图缺失或损坏时用同摘要副本修复。新增条目同时写入 items、memberships 和 media，提交前移动原图，失败时回滚并移除新副本。首次导入清理超过 24 小时的 UUID 暂存文件。文件系统与 SQLite 不共享原子事务，若移动后、提交前进程被强制终止，仍可能留下未关联原图。
3. `ThumbnailCache` 通过 [ImageIO](https://developer.apple.com/documentation/imageio/cgimagesourcecreatethumbnailatindex%28_%3A_%3A_%3A%29) 按最长边 160 像素降采样。磁盘键包含摘要、尺寸和版本，首次写入及之后每 128 次写入按修改时间清理到 128 MiB 预算。内存 NSCache 目标 12 MiB、240 项，按实际行字节数乘高度计费，收到内存压力通知时清空。缓存损坏重新生成，磁盘写入失败仍显示内存图。
4. `GIFPlayback` 只维护一个悬停对象，等待 100 毫秒再启动，按源帧间隔逐帧解码，最短间隔 40 毫秒。图像源禁用预缓存，读取后显式释放 ImageIO 帧缓存。移出、换页、换组或关窗时取消任务并清空当前帧。
5. `MediaPayload` 准备单项多表示剪贴板。自动模式提供原图、持久文件 URL 和 PNG，原图为 PNG 时复用。文件模式只放 URL，静态模式转换第一帧或静态图片，最长边限制 1600 像素。对同一目标应用保存最近一次选用的模式。目标可能选择任意一种表示，应用只投递一次 ⌘V，避免重复发送。没有授权时保留手动复制。

## Phase 3 · 管理与设置窗口，已实现

- AppWindows 用 NSHostingController 承载两个独立 NSWindow。打开时临时切换普通应用模式，关闭最后一个窗口后释放图库视图并恢复菜单栏模式。管理窗口继续使用 LazyVGrid、单 GIF 播放器和共享缩略图缓存。macOS 26 以上在导入按钮与批量操作栏使用原生玻璃效果。
- 角色组可以设置系统图标、单个 Emoji 和组内图片封面。侧栏拖动修改排序，网格拖动修改全部图库或当前分组内的顺序。置顶图片排在前面。移出分组时解除对应封面。删除分组只删除关联。最近删除支持恢复。确认永久删除时，按 UUID 和格式定位托管文件，暂存并校验摘要，在 SQLite 事务中删除关联记录，提交后清理文件和缩略图。启动时根据记录是否仍存在恢复或清理中断的删除。
- 重复导入只保留文件名与命中次数。另行扫描托管目录时先排除已入库的文件，再按大小、SHA-256 和实际内容比对。用户确认后再次核对路径、文件类型、数据库归属和文件内容，只允许把额外副本移至系统废纸篓。
- 设置窗口读取 [SMAppService 登录项](https://developer.apple.com/documentation/servicemanagement/smappservice/register%28%29) 的实际状态并展示审批提示。缓存清理只处理缩略图命名规则匹配的文件，不删除托管图片。设置沿用三种快捷键预设。
- 管理窗口与设置截图来自测试宿主，测试会跳过真实快捷键注册，登录状态也取决于宿主安装位置。真实登录自启、鼠标拖放与系统废纸篓操作需手测。

### v0.3.1 · 侧栏、标签和连续滚动

- AppWindows 使用 fullSizeContentView、透明标题栏与隐藏的标题，保留系统窗口按钮。图库和设置共用 WindowSidebar，macOS 26 以上使用 glassEffect，降低透明度时使用实色。侧栏按当前分类高亮，关闭独立的矩形焦点装饰。
- 快速面板的标签按最近、Emoji、颜文字、用户角色及其他图库筛选排序。角色可带封面或自定义图标。默认 440 × 582 点，小屏按可见区域限高。搜索和最近使用均不再截断到 60 项。
- LibraryStore.mediaIndex 只读取匹配项的 ID、收藏、置顶和最近使用时间。两种网格以 ID 保持滚动位置和多选，MediaBatch 在任一格进入可见范围时异步读取最多 36 条详情，最后一格离开时取消任务并清空详情。MediaTile 单独释放离屏图像并停止动图。NSCache 仍按预算保留可重用缩略图。全选操作覆盖当前筛选结果。
- 集成测试在临时图库中创建 320 张图片，分到两个角色组，验证 Tab、跨原有 60 项边界移动、往返滚动、切换分组、跨批多选及离屏回收。

## Phase 4 · 本地 OCR、图文向量与混合检索，已实现

- IndexController 负责唤醒单个后台处理任务和报告进度，LocalAnalysis 和 ChineseCLIP 在独立 actor 执行识别。没有待办时停止，无定时轮询。暂停以及关闭应用均保留已提交的阶段。
- 管理窗口和面板共用 SearchQuery 与 MediaRanking。快速返回精确和部分字面命中，随后用语义和频率重新排序。未完成索引的图片仍可按原名、标签或角色检索。
- 详见[模型与索引](Indexing.md)，包括量化参数、设备选择、资源回收与测试方法。

### v0.4.1 · 侧栏、内嵌分类和图标

- 图库和设置共用贴边侧栏、统一标题栏与系统窗口按钮。正文背景和侧栏材质独立，支持降低透明度。图库角色分组可以收起，保留拖放和封面。
- PickerTabs 和 PickerModel 共享一个展开状态。Emoji 细分为表情、手势、动物和符号。颜文字按开心、低落、激动和日常划分。内置文本 ID 和原有数据不变，展开内容可通过 Tab、⇧Tab 和菜单选择。系统降低动态效果时停用展开动画。
- 设置和导入按钮位于快速面板底部。图片发送方式移到「粘贴与权限」，全局偏好 imageSendMode 默认自动。图片原始数据、文件和 PNG 降级策略保持不变。
- [应用图标](../MojiDeck/AppIcon.icon) 使用 [Icon Composer](https://developer.apple.com/icon-composer/) 格式，分为卡片、贴纸、笑脸和星光四层。构建时由 Xcode 生成 Assets.car 与 AppIcon.icns。

### v0.4.2 · 单窗口和导入

- AppWindows 只持有一个 LibraryWindow。图库、设置、关于通过 MainPage 切换，图库网格保留原滚动视图，隐藏时停用输入和辅助功能访问。主窗口使用不透明系统背景，旧系统侧栏采样窗口内部。
- 快速面板继续使用非激活 NSPanel。玻璃、边缘裁剪、拖入高亮和外部阴影共用同一连续圆角路径。定位以实际可见区域为准，阴影区域不扩大表情网格。
- 图片文件引用和剪贴板字节共用 ImportSession。原始 GIF、PNG、JPEG 保留原格式，TIFF 转换为 PNG。临时文件在成功、失败或取消后清理。重复文件、最近删除和非图库页面不会接受图片导入。
- 图库管理的「颜文字」页维护多行草稿，用户确认后写入 SQLite 并同步面板。按换行拆分，保留内部空格，批次内及已有文本去重。新条目使用现有 kaomoji 分组及稳定文本 ID，按批次置于该分组前方，无需数据库迁移。
- 关于页直接读取包内的许可、组件清单和模型说明。依赖变动时检查 [组件清单](../MojiDeck/Notices/Components.txt)、[模型说明](../MojiDeck/Notices/Model-Attribution.txt) 和 ImportAndNoticeTests，并核对 MojiDeck-LICENSE.txt 与仓库 LICENSE。

## Phase 5 · 自定义快捷键、可选接管与发布验证

1. 设置页加入任意组合录制、冲突提示与恢复默认。普通全局热键独立工作。接管 ⌃⌘Space 默认关闭，不改写系统快捷键偏好。
2. 开关开启且权限满足时才在独立 run loop 创建 [CGEventTap](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate%28tap%3Aplace%3Aoptions%3Aeventsofinterest%3Acallback%3Auserinfo%3A%29)。只匹配精确修饰键和 Space，处理成对按下与抬起、忽略长按重复，其他事件原样放行。不记录输入，不在回调查数据库、等待锁或同步等待主线程。
3. 关闭开关、权限撤销、创建失败、超时或系统禁用时，立即停止拦截并回到普通热键。清理 tap、run loop source 和按键状态。设置页显示实际运行状态和授权路径。系统保留快捷键、受保护输入或特定版本可能阻止接管，应如实提示。
4. 在真实硬件覆盖 macOS 14、15 和 26 以上的明暗色、降低动态效果、VoiceOver、中文输入法、多显示器与全屏。比较冷启动、后台空闲、滚动万图、GIF 悬停和索引过程的内存与 CPU。验证重复切换和权限撤销期间正常键入不丢失。发布前配置稳定签名、沙箱与权限兼容性验证、开发者 ID 和公证。
