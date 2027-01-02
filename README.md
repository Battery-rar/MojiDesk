# MojiDeck 0.7.5

Swift 6 原生 macOS 菜单栏应用。系统最低版本为 macOS 14，使用系统 SQLite、Vision 和 Core ML。应用内置量化的 Chinese-CLIP 双编码器和词表，运行时不联网，也不需要安装 Python。

仓库名为 MojiDesk，应用、Xcode 工程及共享 scheme 沿用 MojiDeck。直接克隆即可构建，项目包含两套离线 Core ML 模型。

## 工程与数据

```text
MojiDeck.xcodeproj/                        应用、测试 target 和共享 scheme
MojiDeck/
  Indexing/                               Vision OCR、Chinese-CLIP、索引队列与混合检索
  Settings/IndexSettings.swift            进度、暂停、恢复、重试与重建
  AppIcon.icon/                           Icon Composer 分层图标和 SVG 源文件
  Panel/PickerTabs.swift                  横向标签和 Emoji、颜文字内嵌分类
  App/AppDelegate.swift                   菜单栏、生命周期、目标应用和发送流程
  App/AppWindows.swift                    统一窗口生命周期与键盘粘贴
  App/WindowSidebar.swift                 标题栏下方的玻璃侧栏与选中项
  Library/GridEntry.swift                 共享滚动网格、批次读取与离屏回收
  Management/                             主页面板、分组侧栏、管理网格、多选与重复文件审查
  Management/DashboardView.swift          Apple Music 式角色书架与颜文字横向预览
  Management/TagEditor.swift              标签搜索、勾选与颜色编辑弹窗
  Management/DuplicatesView.swift         按内容分组的重复文件清理视图
  Settings/SettingsView.swift             登录项、快捷键、粘贴权限与缓存管理
  Library/Organization.swift              分组、标签、置顶与回收
  Library/DuplicateReview.swift           托管目录查重及副本复核
  Library/DuplicateGroups.swift           重复组读取、保留项排序与元数据合并
  Panel/PickerPanel.swift                 NSPanel、键盘分发、屏幕定位
  Panel/PickerView.swift                  SwiftUI 搜索、分类、网格与玻璃材质
  Panel/PickerModel.swift                 选择、搜索排序、最近使用
  Panel/MediaTile.swift                   异步加载图片与 GIF 悬停预览
  App/WindowSidebar.swift                 全高贴边液态玻璃侧边栏与共享布局常量
  Media/ImportSession.swift               批次进度、取消与报告
  Media/MediaFile.swift                   暂存、SHA-256、格式校验与 ImageIO 降采样
  Media/ThumbnailCache.swift              内存与磁盘缩略图
  Media/GIFPlayback.swift                 单动图播放器与逐帧解码
  Media/MediaPayload.swift                图片发送格式与降级
  Library/Catalog.swift                   内置文本与中英文别名
  Library/LibraryStore.swift              SQLite actor、建表、版本迁移和使用记录
  System/GlobalShortcut.swift             全局热键注册与注销
  System/PasteService.swift               辅助功能、剪贴板快照、定向粘贴
MojiDeckTests/
  IndexTests.swift                        断点、重建、异常与排序
  InferenceTests.swift                    真实图文推理、计算计划与内存采样
  LibraryTests.swift                      持久化与检索
  MediaTests.swift                        媒体迁移、导入、缓存、播放与粘贴策略
  OrganizationTests.swift                 分组排序、批量更新、重复扫描与设置
  SystemTests.swift                       窗口、按键、剪贴板与预览附件
Docs/Architecture.md                      数据模型、模块边界和分期验收
```

`groups` 与 `items` 通过 `memberships` 多对多关联，`usage` 按条目记录次数和最近时间，`tags` 保存标签颜色与顺序，`item_tags` 关联图片和标签。首次启动时创建 `~/Library/Application Support/MojiDeck/library.sqlite`。媒体原图保存在同级 `Media/` 目录。每条媒体记录拥有独立 UUID，相同内容通过 SHA-256 聚合为重复组：多条记录可共享同一个物理文件，`items.content` 保存共享文件名，物理文件只在最后一个引用记录永久删除后才移除。快捷键与剪贴板偏好保存在 UserDefaults。完整结构见[架构与实施计划](Docs/Architecture.md)。

## 启动

用 Xcode 打开 `MojiDeck.xcodeproj`，选择 **MojiDeck → My Mac** 后按 ⌘R。应用只显示菜单栏笑脸。右键或按住 Control 点笑脸可查看选项和退出。建议使用 Xcode 26 或更高版本构建分层图标和玻璃效果。

也可以在项目根目录执行以下命令。这里只为当前终端选择 Xcode。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project MojiDeck.xcodeproj -scheme MojiDeck -destination 'platform=macOS' -derivedDataPath .build/Xcode -configuration Release build
open .build/Xcode/Build/Products/Release/MojiDeck.app
```

当前使用本地临时签名和 `local.mojideck.MojiDeck` 标识符，未公证。建议在固定路径运行一个副本，重新签名或移位后可能需要重新授权。分发前需要替换标识符并配置正式签名。

## 使用

| 操作 | 方法 |
| --- | --- |
| 打开或收起 | 点击笑脸，或按 ⌃⌥M。右键菜单也可切换为 ⌃⌥E、⌃⌥J、⌥空格或 Globe |
| 搜索全部内置表情 | 直接输入「开心庆祝」「猫猫无语」「cat 喜欢」或「shrug」 |
| 移动与切换 | 方向键移动，Tab / ⇧Tab 前后切换分类并清空搜索，Esc 关闭 |
| 发送 | 单击或按回车。无辅助功能授权时只复制，随后手动按 ⌘V |
| 强制仅复制 | ⌥↩，保留结果供手动粘贴 |
| 允许自动粘贴 | 点击面板左下角齿轮，进入「粘贴与权限」，打开系统设置并在辅助功能中启用 MojiDeck |

## 图库管理与设置

右键菜单栏笑脸可直达「主页」「图库管理」「设置」或「关于 MojiDeck」。这些页面共用一个主窗口。按 ⌘, 进入设置，按 ⌘L 返回之前的图库位置，保留搜索、选择和滚动状态。管理窗口支持分组、图标与封面、置顶、批量标签、拖放、重复文件清理和最近删除。图片可以属于多个分组，在角色分组间拖动默认执行移动，按住 ⌥ 拖动可以同时保留原分组。⌘ 多选、⇧ 连选。关闭主窗口后回到菜单栏模式。

图库与各管理页面使用原生窗口标题栏和 SwiftUI `.toolbar`：标题通过 `.navigationTitle` 显示在内容区左侧对齐位置，工具栏使用 `.toolbarBackground(.hidden, for: .windowToolbar)`，右侧搜索、剪贴板、导入和选中操作全部放进原生 `ToolbarItem` / `ToolbarItemGroup`，由 macOS 26 的 Liquid Glass 自动合成通透胶囊、高光边缘和阴影。常规状态右侧为剪贴板/导入胶囊与搜索胶囊；选中图片后切换为置顶、分组菜单、标签、移到最近删除、取消选择胶囊组与搜索胶囊。网格 `ScrollView` 延伸到窗口顶部，滚动时图片从原生工具栏玻璃胶囊下方穿过，并被全宽的顶部滚动边缘模糊层（`TopScrollEdgeEffect`）柔和模糊淡出；底部状态栏使用原生 `.glassEffect(.regular, in: Rectangle())` 液态玻璃托底和 0.5pt 细分隔线，主内容可以滚动到状态栏玻璃下方透出柔和色彩折射。

侧边栏角色分组支持拖拽排序：拖动分组时不会给目标行套蓝框，而是在上方或下方间隙显示 2pt 蓝色插入指示线和小圆点；只有把图库图片拖到分组行上时才高亮整行，表示移入该分组。拖拽分组时使用带材质底色的浮动预览卡片，避免与目标行文字重叠。

标签通过右键图片「标签…」或工具栏标签按钮在原生弹窗中管理：搜索或输入新标签回车创建，可选择颜色，已有标签以勾选列表展示并区分全选、半选（Mixed）和未选。侧栏「标签」分组列出全部标签、颜色圆点与数量，点击筛选；右键可重命名、改颜色或删除。关闭弹窗、点击外部或按 Esc 会自动保存。

「重复文件」按内容 SHA-256 分组展示，每组默认选择分辨率最高、文件最完整、最早导入的一条作为「保留」项，其余为「重复副本」。可单组或顶部「全部合并并清理」：先把副本的角色分组、标签与置顶合并到保留项，再仅按记录 ID 把副本移入最近删除。选中整组并删除时会提示每组至少保留 1 张。最近删除恢复只改该记录的回收状态；永久删除只有在没有其他记录引用共享物理文件时才删除磁盘文件。

侧栏「主页」提供 Apple Music 风格的角色面板：每个用户导入的角色分组对应一条横向预览，可用左右箭头或触控板滚动，点卡片或「查看全部」进入该角色分组。下方的「我的颜文字」横向展示已导入的颜文字（未导入时展示内置颜文字），点击卡片即可复制到剪贴板。

管理窗口使用全高贴边的原生液态玻璃侧边栏（SwiftUI `.glassEffect(.regular, in: Rectangle())`，macOS 26+）：侧边栏与窗口左、上、下边缘齐平（`cornerRadius = 0`），保留窗口原生交通灯按钮，彩色卡片滑入侧边栏下方时会透出 Liquid Glass 的清透折射与色彩透射；红绿灯下方是一层带渐变蒙版的 `.glassEffect(.clear, in: Rectangle())` 液态玻璃边缘，滚动内容从图层下方穿过并逐渐失焦淡出，不再与按钮重叠。侧边栏右侧只有一条 0.5pt、`Color.primary.opacity(0.08)` 的细分隔线，不使用圆角卡片、外边距或悬挂阴影。主内容层铺满整个窗口，标题与首张卡片通过内容边距对齐到侧边栏右侧；横向书架开启 `scrollClipDisabled`，向左滚动时卡片会直接滑入侧边栏下方并被材质模糊。

0.7.5 使用 SQLite v7（v7 将旧 favorite 合并到 pinned 后移除该列）：新增带颜色的 `tags` 表，并重构 `media` 表支持多个独立记录共享同一物理文件。升级时会把旧版 `duplicates` 日志物化为独立重复记录，并把原有标签回填到标签表。旧版本无法直接读取 v6 数据库；若计划回退，请在退出应用后备份原有数据目录。设置使用系统登录项服务，允许查看辅助功能权限、切换快捷键预设、恢复剪贴板以及清理缩略图缓存。

## 本地搜索

在「设置 → 搜索与索引」查看文字识别和图像向量进度。暂停会完成当前步骤，继续时只处理剩余步骤。支持失败重试和手动重建。快速面板跨分类搜索，图库限定在当前筛选或角色内。输入「生日蛋糕」「红色小汽车」可按画面搜索，输入图片中的字可查 OCR。图片和查询始终留在本机。模型按需加载，首次运行可能较慢。

[模型来源、内存策略与检索规则](Docs/Indexing.md)

## 从剪贴板导入

- 在图库或快速面板的图片分类中按 ⌘V，导入 Finder 复制的一个或多个图片文件，或剪贴板中的 GIF、PNG、JPEG、TIFF 截图。选中角色时会归入该组。TIFF 转换为 PNG，原始 GIF 优先于静态预览。直接粘贴的图片数据每批上限为 50 MiB。文件引用按单文件限制处理。
- 编辑搜索词或标签时保留文本粘贴。图库可点击剪贴板按钮或按 ⌥⌘V 明确导入图片。「重复文件」和「最近删除」不接受拖入或粘贴导入。
- 在「图库管理 → 颜文字」页顶部直接输入多行或按 ⌘V 粘贴。快速面板保留颜文字浏览、搜索和发送。每行一条，按回车换行，点击「导入」或按 ⌘↩ 保存。空行和重复项会跳过，保留中间空格。每批最多 1,000 行和 256 KiB，每条最多 128 个字符。导入后可在「我的」查看，支持搜索和最近使用。

## 关于与第三方资源

侧栏「关于 MojiDeck」提供可查找、选择和复制的离线文档。项目和上游代码的 MIT 许可、词表的 Apache 2.0 条款与模型权重的授权范围分别列出。Chinese-CLIP 权重及其转换产物的再分发权仍待维护者核实，正式发布二进制前请先确认。见[模型归属](MojiDeck/Notices/Model-Attribution.txt)和[组件清单](MojiDeck/Notices/Components.txt)。

## 导入和发送图片

1. 点击面板左下角的 **＋** 或菜单栏右键「导入图片…」，按 ⌘ 或 ⇧ 多选文件。也支持将多个文件 URL 拖到面板。批次按文件处理，取消后保留已导入的条目。点击顶部摘要查看逐项错误。
2. 「置顶」在最前。点击「Emoji」或「颜文字」会在同一行展开子分类，再点一次收起。也可用 ⌥→ 展开、⌥← 收起。标签栏可横向滚动，也可用右侧菜单、Tab 或 ⇧Tab 切换。按文件名、角色或标签搜索会跨分类匹配。面板默认宽 440 点、高 582 点，高度按屏幕可用空间收缩。图库和面板均支持连续滚动，面板中 Page Up / Page Down 按可见行数移动。悬停 GIF 开始播放，移开停止。导入相同内容会创建独立的重复副本记录并共享同一物理文件，可在「重复文件」中合并清理；若托管副本丢失，可用相同文件修复。
3. 选中图片后按回车。默认「自动」在一个剪贴板项目内提供原图、文件引用和 PNG 表示，目标应用自行选取。原图为 PNG 时直接复用。若 GIF 变成静态图，在「设置 → 粘贴与权限 → 图片发送方式」中切到「文件」。只接受普通图片的应用可用「静态 PNG」。未命中强制 GIF 规则时使用该选项。⌥↩ 只复制所选格式。
4. 单文件上限 50 MiB，单边最多 16,384 像素。静态图最多 4,000 万像素，GIF 每帧最多 400 万像素，最多 400 帧、累计最多 1.2 亿像素。静态 PNG 转换将最长边限制在 1,600 像素。异常文件会被跳过，不会修改源文件。

在「设置 → 粘贴与权限」中管理 GIF 规则。开关默认关闭，仅名单内的 App 强制转换（白名单）；开启后，名单内的 App 豁免，其他 App 强制转换（黑名单）。可从运行中的 App 或磁盘上的 .app 添加，按应用标识匹配。快速面板不再放置开关，统一在设置中管理。

强制输出只提供动画 GIF，不再附带会变成静态图的 PNG/TIFF 表示。默认写入经沙盒扩展授权的 `.gif` 文件 URL，兼容微信、企业微信、QQ、信息、Slack 等按文件名识别 GIF 的应用；Telegram 额外携带 `com.compuserve.gif` 数据，避免被当作静态图。PNG 和 JPEG 会缩放到最长边不超过 1600 像素并编码为两帧相同的 GIF，可能损失色彩和半透明细节。原 GIF 保留动画，图库文件不变。生成的 GIF 副本暂存在 `~/Library/Application Support/MojiDeck/Clipboard`，最多保留 60 个或 256 MiB。是否识别为表情由接收方决定。

面板优先靠近输入光标，在没有辅助功能权限或目标应用不提供有效坐标时跟随鼠标。只查询选区位置和边界，不读取文档正文。

「最近删除」可右键单张或选中多张后选择「永久删除」。删除只针对所选记录 ID；若多个重复记录共享同一物理文件，只有在最后一个引用记录被永久删除时才移除磁盘文件。确认后无法恢复，导入时的外部文件不受影响。

面板内置 128 个 Emoji 和 24 个颜文字。搜索综合内置别名、图片文件名、角色分组名、标签、图中文字、画面相似度和使用频率。

## 自动粘贴与隐私

- 先在目标应用里选中可编辑区域。面板不会主动激活 MojiDeck。确认后关闭面板，延迟约 70 毫秒，检查原应用仍在前台，再向该进程投递 ⌘V。没有授权、目标变化或无法生成事件时仅复制。等待期间若剪贴板已变化，取消本次发送。
- 右键菜单中「粘贴后恢复剪贴板」默认开启。自动粘贴前会读取当前剪贴板，系统可能询问粘贴板访问权限。快照仅保存在内存，最多保留 8 MiB，文字约 800 毫秒、图片约 2 秒后仅在所有权未变化时恢复。关闭该选项可避免读取旧内容。
- 快照不完整、内容过大或带有 ConcealedType 标记时跳过恢复，原内容可能被覆盖。只能尽力恢复当前剪贴板，无法控制第三方剪贴板管理器的历史。慢速目标可能在恢复后才读取内容，可关闭恢复或使用 ⌥↩。系统不会返回目标输入框是否真正插入成功的回执。
- 在「设置 → 通用」开启「接管系统 Control + Command + Space」。默认关闭。根据授权状态进入「系统设置 → 隐私与安全性」，为 MojiDeck 开启辅助功能（设备控制与数据访问）和输入监控，再返回打开接管。若系统要求重启应用，请先退出后重新打开。
- 接管工作时，应用仅拦截 ⌃⌘空格的按下事件，长按只切换一次。其他按键原样放行，程序不记录输入。权限撤销、安装失败、持续禁用或手动关闭时恢复普通快捷键。受保护输入和系统未投递给事件监听器的按键无法拦截。
- 要使用 Globe 单键，先在「系统设置 → 键盘」将「按下 🌐 键时」设为「不执行任何操作」，再选择 Globe。该预设需要上述权限，仅观察按键和修饰键变化以排除组合键，松开单独的 fn 键时切换面板。接管开启时，普通快捷键作为备用。
- 索引保存在本机图库数据库，清理缩略图不会删除索引。

## 验证

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project MojiDeck.xcodeproj -scheme MojiDeck -destination 'platform=macOS' -derivedDataPath .build/Xcode -parallel-testing-enabled NO test
```

测试需要已登录的图形会话，运行时会短暂显示面板。使用独立测试剪贴板，仅生成并检查 ⌘V 事件，不向其他应用发送按键。面板截图位于测试报告附件。

跨应用验收可在 TextEdit 空白文档中执行。先在未授权状态选择一个表情，确认只能手动粘贴。授权后用快捷键选择颜文字，确认原文档插入一次、无额外回车。再试中文输入法选词、切换应用、快速连续复制、多显示器和全屏窗口。对图片还需在实际聊天应用中验证三种粘贴方式是否按预期保留动画。

强制 GIF 可运行 `Tools/verify-gif-paste.sh`：脚本编译一个独立的接收应用，用生产代码写入剪贴板并通过真实 ⌘V 投递，分别在白名单与黑名单模式、文件与数据两种发送配置下检查接收方拿到的是可播放的 GIF。终端需要辅助功能权限。

## 许可与第三方资源

项目源码使用 [MIT 许可证](LICENSE)。Chinese-CLIP 模型及词表的来源与转换方式见[模型说明](Docs/Indexing.md)，上游项目的[许可声明](MojiDeck/Indexing/Models/ChineseCLIP-LICENSE.txt)随工程保留。
