# MojiDeck 0.4.3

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
  Management/                             分组侧栏、管理网格、多选与重复文件审查
  Settings/SettingsView.swift             登录项、快捷键、粘贴权限与缓存管理
  Library/Organization.swift              分组、标签、收藏、置顶与回收
  Library/DuplicateReview.swift           托管目录查重及副本复核
  Panel/PickerPanel.swift                 NSPanel、键盘分发、屏幕定位
  Panel/PickerView.swift                  SwiftUI 搜索、分类、网格与玻璃材质
  Panel/PickerModel.swift                 选择、搜索排序、最近使用
  Panel/MediaTile.swift                   异步加载图片与 GIF 悬停预览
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

`groups` 与 `items` 通过 `memberships` 多对多关联，`usage` 按条目记录次数和最近时间。首次启动时创建 `~/Library/Application Support/MojiDeck/library.sqlite`。媒体原图保存在同级 `Media/` 目录，`media` 表按 SHA-256 去重。快捷键与剪贴板偏好保存在 UserDefaults。完整结构见[架构与实施计划](Docs/Architecture.md)。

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
| 打开或收起 | 点击笑脸，或按 ⌃⌥M。右键菜单也可切换为 ⌃⌥E 或 ⌃⌥J |
| 搜索全部内置表情 | 直接输入「开心庆祝」「猫猫无语」「cat 喜欢」或「shrug」 |
| 移动与切换 | 方向键移动，Tab / ⇧Tab 前后切换分类并清空搜索，Esc 关闭 |
| 发送 | 单击或按回车。无辅助功能授权时只复制，随后手动按 ⌘V |
| 强制仅复制 | ⌥↩，保留结果供手动粘贴 |
| 允许自动粘贴 | 点击面板左下角齿轮，进入「粘贴与权限」，打开系统设置并在辅助功能中启用 MojiDeck |

## 图库管理与设置

右键菜单栏笑脸可直达「图库管理」「设置」或「关于 MojiDeck」。三页共用一个主窗口。按 ⌘, 进入设置，按 ⌘L 返回之前的图库位置，保留搜索、选择和滚动状态。管理窗口支持分组、图标与封面、收藏、置顶、批量标签、拖放、重复副本检查和最近删除。图片可以属于多个分组，在角色分组间拖动默认执行移动，按住 ⌥ 拖动可以同时保留原分组。⌘ 多选、⇧ 连选，标签用逗号分隔。右键分组可编辑或删除，右键分组中的图片可设为封面。关闭主窗口后回到菜单栏模式。

0.4.3 沿用 0.4.0 的 SQLite v4 数据库。首次从 0.3.x 升级会补建索引，0.3.x 无法直接读取新版数据库。若计划回退，请在退出应用后备份原有数据目录。设置使用系统登录项服务，允许查看辅助功能权限、切换快捷键预设、恢复剪贴板以及清理缩略图缓存。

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

1. 点击面板左下角的 **＋** 或菜单栏右键「导入图片…」，按 ⌘ 或 ⇧ 多选文件。也支持将多个文件 URL 拖到面板。批次按文件处理，取消后保留已导入的条目。点击导入摘要查看逐项错误。
2. 「置顶」在最前。点击「Emoji」或「颜文字」会在同一行展开子分类，再点一次收起。也可用 ⌥→ 展开、⌥← 收起。标签栏可横向滚动，也可用右侧菜单、Tab 或 ⇧Tab 切换。按文件名、角色或标签搜索会跨分类匹配。面板默认宽 440 点、高 582 点，高度按屏幕可用空间收缩。图库和面板均支持连续滚动，面板中 Page Up / Page Down 按可见行数移动。悬停 GIF 开始播放，移开停止。重复导入相同内容会跳过，若托管副本丢失可用相同文件修复。
3. 选中图片后按回车。默认「自动」在一个剪贴板项目内提供原图、文件引用和 PNG 表示，目标应用自行选取。原图为 PNG 时直接复用。若 GIF 变成静态图，在「设置 → 粘贴与权限 → 图片发送方式」中切到「文件」。只接受普通图片的应用可用「静态 PNG」。未命中强制 GIF 规则时使用该选项。⌥↩ 只复制所选格式。
4. 单文件上限 50 MiB，单边最多 16,384 像素。静态图最多 4,000 万像素，GIF 每帧最多 400 万像素，最多 400 帧、累计最多 1.2 亿像素。静态 PNG 转换将最长边限制在 1,600 像素。异常文件会被跳过，不会修改源文件。

在「设置 → 粘贴与权限」中管理 GIF 规则。开关默认关闭，仅名单内的 App 强制转换。开启后，名单内的 App 豁免，其他 App 强制转换。可从运行中的 App 或磁盘上的 .app 添加，按应用标识匹配。面板底部的「默认转 GIF」同步修改这一开关。强制输出只提供 GIF 数据。PNG 和 JPEG 会缩放到最长边不超过 1600 像素并编码为两帧相同的 GIF，可能损失色彩和半透明细节。原 GIF 保留动画，图库文件不变。是否识别为表情由接收方决定。

面板优先靠近输入光标，在没有辅助功能权限或目标应用不提供有效坐标时跟随鼠标。只查询选区位置和边界，不读取文档正文。

「最近删除」可右键单张或选中多张后选择「永久删除」。确认后无法恢复，导入时的外部文件不受影响。

面板内置 128 个 Emoji 和 24 个颜文字。搜索综合内置别名、图片文件名、角色分组名、标签、图中文字、画面相似度和使用频率。

## 自动粘贴与隐私

- 先在目标应用里选中可编辑区域。面板不会主动激活 MojiDeck。确认后关闭面板，延迟约 70 毫秒，检查原应用仍在前台，再向该进程投递 ⌘V。没有授权、目标变化或无法生成事件时仅复制。等待期间若剪贴板已变化，取消本次发送。
- 右键菜单中「粘贴后恢复剪贴板」默认开启。自动粘贴前会读取当前剪贴板，系统可能询问粘贴板访问权限。快照仅保存在内存，最多保留 8 MiB，约 800 毫秒后仅在所有权未变化时恢复。关闭该选项可避免读取旧内容。
- 快照不完整、内容过大或带有 ConcealedType 标记时跳过恢复，原内容可能被覆盖。只能尽力恢复当前剪贴板，无法控制第三方剪贴板管理器的历史。慢速目标可能在恢复后才读取内容，可关闭恢复或使用 ⌥↩。系统不会返回目标输入框是否真正插入成功的回执。
- 目前不接管 ⌃⌘Space，不安装全局键盘监听器。索引保存在本机图库数据库，清理缩略图不会删除索引。

## 验证

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project MojiDeck.xcodeproj -scheme MojiDeck -destination 'platform=macOS' -derivedDataPath .build/Xcode -parallel-testing-enabled NO test
```

测试需要已登录的图形会话，运行时会短暂显示面板。使用独立测试剪贴板，仅生成并检查 ⌘V 事件，不向其他应用发送按键。面板截图位于测试报告附件。

跨应用验收可在 TextEdit 空白文档中执行。先在未授权状态选择一个表情，确认只能手动粘贴。授权后用快捷键选择颜文字，确认原文档插入一次、无额外回车。再试中文输入法选词、切换应用、快速连续复制、多显示器和全屏窗口。对图片还需在实际聊天应用中验证三种粘贴方式是否按预期保留动画。

## 许可与第三方资源

项目源码使用 [MIT 许可证](LICENSE)。Chinese-CLIP 模型及词表的来源与转换方式见[模型说明](Docs/Indexing.md)，上游项目的[许可声明](MojiDeck/Indexing/Models/ChineseCLIP-LICENSE.txt)随工程保留。
