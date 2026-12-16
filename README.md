<p align="center"><img src="assets/brand/logo.jpg" alt="Zero Player" width="240"></p>

# Zero Player

面向 **Windows 桌面和 Android 手机 / TV** 的影音播放器与阅读器。可以在本机看影视、听广播和音乐、读小说和出版图书，也能按需接入模型服务来改写、总结或翻译。无需单独部署业务后端。

**v0.9.0 阶段预发行** · [下载 Windows 新版](https://github.com/yixunfei/zero-player/releases/tag/v0.9.0) · [Android v0.9.0 开发测试包](https://github.com/yixunfei/zero-player/releases/download/v0.9.0/zero-player-0.9.0-android-arm64-devtest.apk) · [Windows v0.0.11 稳定版](https://github.com/yixunfei/zero-player/releases/tag/v0.0.11) · [Android v0.0.7 正式版](https://github.com/yixunfei/zero-player/releases/tag/v0.0.7)

## v0.9.0

**0.9.0+90** 默认发布绿色轻量版。可直接[下载预发行版](https://github.com/yixunfei/zero-player/releases/tag/v0.9.0)，也可以先了解这次的变化。

- **[AI 阅读与写作](#ai-阅读与写作)** 支持按章节改写、续写和补章。读长篇时可以只回顾已读内容，也能带着具体问题查找原文出处。
- **[渠道与备份](#内置渠道与按需导入)** 精简默认渠道，默认启用看剧AI。其他可分发渠道按模块保存，方便按需导入。自动刷新和后台检测默认关闭。
- **出版图书** 可按书名、作者或 ISBN 查找图书，领取公开分享，也可导入 EPUB、PDF、无 DRM 的 MOBI／AZW／AZW3 和 ZIP 离线阅读。

Android 开发测试版使用独立包名 `dev.zeroplayer.zero_player.devtest` 和已有测试签名，可与正式版并存；Android 最新正式版仍为 v0.0.7。Windows 安装器未做商业代码签名。Android/TV 真机、长期播放及后台生命周期仍待验收，来源可用性以实际网络为准。

全新安装提供可跳过的监管设置提示；首次在非监管状态关闭成人过滤需完成本机访问密码验证。监管开启期间禁止关闭成人过滤，普通备份不传递本机验证记录。

## 功能

- 影院与明亮主题，首页频道和搜索同栏展示，支持单类浏览、分类聚合、分页与继续观看。
- 可配置视频源与聚合搜索，标题纯文本清理、来源检查和失败提示。
- 点播、直播、播放快捷键、Windows 沉浸全屏和窗口恢复。
- 直播单击选中、双击播放，随包预检通过目录、更新复检后恢复，4/8/16 路测活、健康优先排序、同台别名合并、备用线路与可配置 XMLTV 节目表。
- 搜索默认查询全渠道，优先当前浏览来源；发现页推荐无当前来源，支持手动仅当前来源、失败重试与逐源进度。
- 统一成人过滤，监管模式覆盖点播、直播和广播；支持频道/关键词屏蔽，每次敏感操作验证密码，恢复码由用户自行保管。
- **在线广播（实验阶段）**：电台分组/搜索、收藏、广播与电视伴听分类、健康筛选/测活、失败换线、迷你播放器；离开页面继续播放，Windows 支持托盘收听与退出。
- **在线音乐**：默认浏览 QQ 音乐热歌，可选择网易云新歌和 Apple Music 中国区热门歌曲。Flutter 客户端直接请求各播放渠道，无需部署音乐服务器。首次搜索默认聚合 MY FREE MP3、网易云公开音频、Audius、酷狗公开音频和酷我试听，优先查询收藏渠道。可在“我的歌单”导入网易云公开歌单，在播放器查看网易云歌曲的同步歌词和可用译文。另有播放队列、历史续播、离线下载、迷你播放器和 Windows 托盘控制。实验性 LX 渠道的可用性受上游协议及地区限制。
- **听书**：中文书音FM、博看有声、喜马拉雅免费有声、Lit2Go 与 Gutenberg 公版朗读及两路文化播客；提供搜索、分类、书架、离线章节、续播、连续播放、定时暂停和离页后台播放。部分渠道已完成 Windows 原生样本验证，设备可用性仍需实际检查。
- 可手动检测渠道、查看延迟，也可按需开启后台复检。收藏和重复接口整理保持独立。
- 受控媒体网关、私网访问拦截、HLS 引用校验、原生脚本/协议限制与有界退出清理。
- 播放中特征跳过（默认关闭）：原画质直接播放，后台优先检测音频；没有规则、资源缺失或检测失败时继续播放。支持频道/全剧声画样本、保守/积极/提示策略、离线关键词检测。关键词始终先确认，默认跳过时长 20 秒，可调整并撤销。轻量关键词、OCR / ASR 资源在设置中手动下载，不随基础包安装。Android 实机性能待设备验收。
- 下载、续传、指定目录自动保存、离线播放与 TS/MP4 导出；本地视频播放、续播、内嵌音轨/字幕选择及 Windows 可选文件关联（v0.0.8）。设置、历史记录及用户数据保存在本机。
- 一次性导航引导、版权说明与开源许可证入口。

直播和广播都可以用空格组合关键词，例如「央视5+ 体育」或「FM101.7 华东」。搜索会匹配台名、分组和订阅名称等信息。检测线路时可以随时停止，在关闭窗口前继续检测剩余来源，或在完成后只重试异常来源。广播还可以单独检测某个电台。要找回已移除的电台，请在状态中选择「已移除」，点击恢复图标，再开始检测。

在「设置 → 通用 → 网络与存储 → 自动刷新与检测」中，可以分别开启广播列表、内置直播列表、点播订阅的自动刷新，以及影院后台检测、选源测速和出版图书渠道检测。默认全部关闭，已有的明确设置会保留。广播和直播仍可手动刷新。开启自动刷新后，打开相应页面时会更新缺失或超过 24 小时的列表，并检测需要复查的线路，可能产生较多网络请求。

广播内置源：[popocoding/awesome-m3u 的中国广播列表](https://raw.githubusercontent.com/popocoding/awesome-m3u/refs/heads/main/radio/cn.m3u)。首次离线可使用随包快照，刷新失败时保留旧列表。源站可能变更，列表收录不保证可播放性或授权。

## 小说阅读与下载

- 打开阅读菜单可分别调整行距和段间距。已加入书架并有阅读记录的作品，可从详情页右下角继续阅读，也可直接定位到上次读到的章节。
- Android 上按住正文再滑动仍可翻页或滚动。需要摘录时，在阅读菜单点「选择文本」，再长按选词、拖动手柄调整范围。点「完成选择」或按返回键即可继续阅读。Windows 可直接拖动鼠标选字，也可用 `Ctrl+Shift+A` 切换选择模式。
- 点朗读按钮从当前位置开始。长按按钮可选择从本章开头朗读，设置句级高亮、跟随翻页和定时停止。
- 在普通书架选择「离线下载 → 全本」，可开启「优先整本下载 TXT」。当前源码支持速读谷和得奇小说网的分卷 TXT。多本小说共享章节下载并发额度，TXT 合计最多同时下载 3 卷，还会遵守同站请求上限。下载时可查看分卷进度、已接收的大小和平均速度。先下完的卷会先保存，阅读和导出仍按目录顺序排列。想保存成一个文件，可在详情页选择「导出离线章节」，导出 TXT。分卷功能在 v0.9.0 发布后加入。
- 下载前会重新核对完整目录。分卷清单与目录不符时会逐章下载。如果个别分卷下载或校验失败，会先处理完其他分卷，再逐章补下缺少的部分。暂停后继续会重新核对目录，跳过已核验的章节和已完成的分卷。只接受同站、无需跳转的 TXT，每卷或单个整本文件最多 16 MiB。
- 如果 TXT 下载太慢，可以在详情页或下载管理里点「改为逐章下载」。已保存的章节会保留，本次只补缺少的章节。暂停后再继续仍会按原计划选择下载方式。存储空间不足时，清理空间后可继续下载。
- 区间下载按完整目录的序号计算。单本最多支持 100,000 章、1,200 页目录，超限时会提示。
- **继续下载**会核对原计划并跳过已完成的章节。**重试失败章节**只处理勾选的章节，可选原书源，或跳过原书源、仅从其他版本补齐。新建或继续计划时，还可选择原书源失败后自动换源。
- 在「设置 → 模块设置」选择模块，打开并发设置，分别调整搜索、检测和下载等任务。也可以在「设置 → 通用 → 网络与存储 → 分模块并发设置」集中管理。各项表示并发上限，实际速度还取决于站点和网络。
- 小说、漫画、听书各自保存并发设置，下载管理中的调节按钮可切换三者。遇到站点限流时，可在「共用并发限制」调低三个阅读模块合计的同站请求数。
- 在小说详情页打开「仅离线」后，选章和继续阅读只使用本机已下载的正文。遇到缺章时，可以从目录选择其他离线章节，也可以返回详情页补下缺章。点章节右侧的下载图标只下载这一章，删除前会请你确认。
- 书未下完时也能从详情页或书架选择「重建离线目录」。缺失或空白章节会跳过，已下载章节保留各自的边界。原目录仍可切换查看，补齐后可以再次重建。切换目录时会按原文位置续读。如果暂时找不到对应段落，原进度会保留，可切回原目录查看。

## AI 阅读与写作

在「设置 → 通用 → 模型服务」中添加自己的模型服务，再到「按用途选择模型」为改写、摘要、问答和翻译选择模型。想为某一本书单独调整时，打开「本书模型用途」。不配置模型也可以正常阅读和下载。

### 回顾情节与查找原文

在阅读器打开「标注与笔记」，选择「本章摘要」回顾当前章。保存完整目录后，可以打开「整书提要」，按「到当前章」「已读范围」或「整本书」生成提要。还没读完时，建议先选「已读范围」，减少提前看到后续情节的机会。

想查清某个人物何时登场，或前后两章的说法是否一致，可以在「AI 工作台 → 问答」里提出问题，跨章查找相关段落，再回到原文核对出处。AI 可能遗漏细节或理解有误，重要内容请以原文为准。

### 改写、续写与翻译

1. **先改一小段。** 在网络小说的「AI 工作台 → 改写」里选一段或连续几段，写下想法，或点「让 AI 读一读」看看有哪些选择。想保留后面的主线，可以选「接回原剧情」。确认要求后再生成，草稿可以编辑，第一次采用时可以直接给新分支起名。
2. **边读边接回后文。** 在分支阅读页点右下角的「本章衔接」，选择「开启随读修正」。例如你让船夫收起了原本沉入海底的铜铃，后面仍写着铜铃在海底，AI 可以建议改成“船员们以为铜铃还沉在海底”。先对照原句和建议，采用后才会改变分支正文。
3. **查看和合并不同走向。** 打开「AI 工作台 → 分支 → 管理与切换分支」，从剧情时间线查看每次改动。选好要保留的目标分支，点「合并分支」，从另一条分支挑选章节。两边都改过同一章时，可以对照正文和设定，选择「保留当前」或「采用来源」。两边的历史都会保留，合并后也能回退。想继续展开新剧情，可以整理人物设定和提纲，再开始「多章写作」。
4. 使用「AI 续写与补章」前，请先下载来源可核验的同书纯文字章节。补章会参考缺口前后的离线片段，补全本章会接着本章结尾写，续写会创作下一章。保存的 AI 章节有独立标记，原书缺章仍可继续下载。
5. 阅读外文作品时，可选「翻译本章」或「翻译整书」，用「本书术语表」统一人名和专有名词，在「翻译任务」里查看进度。

随读修正只在本次阅读当前分支时生效。书只下载了一部分也能用，翻到分支目录中缺少的原章时，可以同意按需缓存。阅读器先在本机查找相关人物、别名、近期改写过的措辞或你指定的词，匹配后才会把附近最多 1200 字和相关前文交给模型核对。隐含的矛盾可能漏掉，已经改写过的章节会跳过。

**发送前请检查范围和用量。** 请求会通过 HTTPS 将所选内容和相关上下文发送到你配置的服务，服务商可能计费。请确认有权处理这些内容。私密书籍不会向模型发送正文。恢复备份后，请在本机重新确认模型服务和用途绑定。

## 网盘下载与图书入库

在「发现 → 网盘资源 → 链接下载」粘贴分享文本，确认提取码后点「解析分享」。勾选文件可下载到同一目录。想离线阅读时，选择「下载并入库」，只会提交支持的图书和 ZIP，其他文件仍保留勾选。可在出版图书任务中查看进度。

- UC、123 和移动云盘会先尝试游客下载。需要登录时，可按提示添加会话，批量下载会从当前文件重试。分享已失效、提取码有误或分享方额度不足时，请检查原分享。
- 「网盘账号」支持临时登录 123 云盘。Android 9 及以上还可以在应用内打开夸克和 UC 的官方登录页，双指缩放后选择网页提供的登录方式。验证完成后点「登录完成，允许本次使用」。页面限时 5 分钟，只用于登录。夸克分享受限时，请自行转存，再选「下载夸克账号文件」并填写完整路径。
- 临时会话不写入图书任务。需要账号的图书下载请保持应用运行。可以在账号旁移除会话，停用网盘模块或结束应用也会清除临时会话。单独保存的「预登录配置」请在配置中移除。监管模式下不提供网盘账号管理。

## 内置渠道与按需导入

当前源码默认构建绿色轻量版。全新安装时，影视启用看剧AI、555电影、360资源站、洛雪TV、光速资源和最大资源采集网。网络漫画只启用新人漫画，网络小说启用影书网、精华书阁、得奇小说网、笔趣阁、速读谷、古龙全集和 UU看书。

看剧AI 遇到短时超时或限流时会保持原有开关状态。升级会尊重已保存的选择，如此前已停用，可在影视渠道管理中手动启用。

直播和广播保留复核后的内置列表。音乐、出版图书和网络听书沿用原有的默认选择。需要更多渠道时，可从[分模块渠道资源](resources/channels/README.md)选择对应文件。在小说、漫画或听书的渠道管理页中，选择「导入书源 → 导入来源文件」即可直接打开 ZIP。新书源默认停用，建议先检查再启用。

完整版供本地按需构建，额外收录的影视、小说和漫画渠道默认停用。两种版本均排除已识别的敏感成人渠道。升级时保留手动添加的渠道和历史记录。监管、成人过滤和渠道隔离规则继续生效。

## 下载与安装

| 使用场景 | 发布文件 |
| --- | --- |
| Windows 10/11 x64 安装 | windows-x64-setup.exe |
| Windows x64 便携运行 | windows-x64-portable.zip（完整解压后运行 zero_player.exe） |
| Android 8.0+ ARM64 手机/平板/TV | v0.0.7 的 android-arm64.apk |
| Android 8.0+ ARM64 开发测试 | v0.9.0 的 android-arm64-devtest.apk（测试签名，独立包名） |
| 审查/重新构建 | source.zip、third-party-notices.zip 与原生构建来源材料 |

本次 v0.9.0 提供 `zero-player-0.9.0-windows-x64-setup.exe` 和 `zero-player-0.9.0-windows-x64-portable.zip`，另附源码、第三方声明、原生来源及 `SHA256SUMS.txt`。Android 开发测试附件为 `zero-player-0.9.0-android-arm64-devtest.apk`，附测试说明；最新正式 Android 包仍为 v0.0.7。Windows 二进制未做商业代码签名；本轮未重新验收安装卸载或 Android/TV 实机。

不支持 32 位 ARM/x86 Android、Windows ARM64 原生版、macOS 或 iOS。便携包必须完整解压，不能仅复制 EXE。

## 开发

开发与测试使用下列命令；发行范围和已知限制见对应 GitHub Release。

使用 Flutter 3.44.1 / Dart 3.12.1，锁定依赖见 pubspec.lock。Android 构建需要 JDK 21 和 Android SDK；Windows 构建需要 Visual Studio C++ 桌面工具链。

~~~powershell
flutter pub get
flutter analyze
dart run tool/check_module_boundaries.dart
dart run tool/check_source_size.dart --project
flutter test
~~~

lib/features 按业务划分；lib/media 包含播放、HLS、回环网关、缓存与导出；lib/core 提供网络、数据库和平台边界；lib/app 负责依赖组合、路由与布局。模块依赖约束由 `tool/architecture/module_boundaries.dart` 定义，边界检查也随 `flutter test` 执行。平台测试和 Flutter 构建应串行执行，避免共享插件注册文件冲突。图标由 assets/brand/logo.jpg 通过 tool/generate_brand.py 生成。

仓库仅提交代码、测试、必要素材、依赖锁文件及 README/许可证。密钥、本地配置、下载工具链、测试产物、缓存和发行二进制均不进入 Git；发行文件通过 Releases 提供。

## 开源致谢

感谢以下项目及其贡献者。名称与链接用于注明来源，不表示上游为本项目或内置资源背书。

| 项目 | 在本项目中的用途 |
| --- | --- |
| [Flutter / Dart](https://github.com/flutter/flutter) | 跨平台应用框架与语言 |
| [LibreTV](https://github.com/LibreSpark/LibreTV) | 功能与公开接口协议参考；独立 Flutter/Dart 实现 |
| [media_kit](https://github.com/media-kit/media-kit)、[mpv](https://github.com/mpv-player/mpv) | 音视频播放及平台原生播放器 |
| [FFmpeg](https://ffmpeg.org/)、[FFmpegKit](https://github.com/sk3llo/ffmpeg_kit_flutter_android)、[Windows 移植](https://github.com/sk3llo/ffmpeg_kit_flutter) | 媒体处理、校验与导出 |
| [Riverpod](https://github.com/rrousselGit/riverpod)、[go_router](https://github.com/flutter/packages/tree/main/packages/go_router) | 状态管理与路由 |
| [Drift](https://github.com/simolus3/drift)、[sqlite3.dart](https://github.com/simolus3/sqlite3.dart)、[SQLite](https://sqlite.org/) | 本地数据持久化 |
| [window_manager](https://github.com/leanflutter/window_manager) | 桌面窗口控制 |
| [Dart html](https://github.com/dart-lang/tools/tree/main/pkgs/html)、[Dart XML](https://github.com/renggli/dart-xml) | HTML 与 XML 文档解析 |
| [Flutter packages](https://github.com/flutter/packages)、[Dart core](https://github.com/dart-lang/core) | 文件选择、存储路径、路径处理与摘要计算 |
| [awesome-m3u](https://github.com/popocoding/awesome-m3u) | 实验广播内置列表来源 |
| [m1ngzer/tingshu-sources](https://github.com/m1ngzer/tingshu-sources) | 书音FM公开接口协议参考；本项目独立实现，不运行其 JAR |
| [freefly22/tingshu-free-jar](https://github.com/freefly22/tingshu-free-jar) | 博看有声、喜马拉雅免费音轨公开接口协议参考；本项目独立实现，不运行其 JAR |
| [iptv-org/iptv](https://github.com/iptv-org/iptv) | 中国公开直播列表来源 |
| [morcodou/iptv.m3u8](https://gist.github.com/morcodou/647ac79ca1b63271b4d954e3cf9b4c68) | 国际电视精选来源。刷新时仅复检随包收录的线路 |
| [Xiaolai](https://github.com/lxgw/kose-font)、[Noto fonts](https://github.com/google/fonts) | 中文字体 |
| [Inno Setup](https://jrsoftware.org/isinfo.php)、[Pillow](https://github.com/python-pillow/Pillow) | Windows 安装器和品牌素材构建工具 |

各依赖保留其各自许可证，完整声明及原生组件来源见 [NOTICE.md](NOTICE.md)，发布包附第三方声明。不能将包含 mpv、FFmpeg 等组件的整个二进制包一概描述为 MIT。

## 版权与使用范围

本项目仅提供聚合和播放器入口，资源信息来自公开网络及用户配置的第三方渠道，不运营媒体源站。项目仅供学习交流；公开可访问不代表已获授权。媒体内容及相关商标的权利归各权利人，使用者应在合法授权范围内使用。若涉及内容版权问题，请联系对应渠道、内容提供方或列表维护方；项目自身代码问题可通过仓库 Issues 反馈。

应用不执行远程 Spider/JAR/JavaScript/Python，不绕过 DRM 或付费访问控制。默认无遥测和跨设备同步；联网加载频道、封面及播放资源会访问相关第三方服务。

项目代码采用 [AGPL-3.0-or-later](LICENSE)。测试通过不等于不存在所有缺陷；设备与源站差异仍可能影响体验。广播当前明确处于实验阶段。

## 构建与测试补充

维护网络小说渠道时，先核对 [Legado 来源](https://github.com/aoaostar/legado) 与项目已有审查记录，再更新[开发过滤名单](tool/book_source_exclusions.json)。请确认具体主机已失效，并检查搜索和发现入口是否迁移。单次超时或旧路径失效的渠道先保留待核实。更新上游审查输入后，运行 `flutter test --no-pub tool/build_channel_resources.dart` 生成绿色版清单和分模块文件。使用 `--dart-define=CHECK=true` 可校验生成结果。构建选项见[渠道资源说明](resources/channels/README.md)。

Windows 普通 Release：先设置 `FFMPEGKIT_LOCAL_DIR` 指向已校验的 FFmpegKit 目录，再运行 `flutter build windows --release`。Android ARM64 开发测试包：设置 `ORG_GRADLE_PROJECT_ZERO_PLAYER_DEVICE_TEST=true`，运行 `flutter build apk --release --target-platform android-arm64`；使用已有测试证书和独立包名。正式 Android 构建需要本地签名配置，密钥不入库。原生依赖摘要以 `tool/native_sources.json`、`tool/pdfium_checksums.json` 和平台构建配置为准。

历史书源审计工具依赖固定路径与字节摘要。其必要 JSON 测试数据位于 `test_support/book_source_audit/`；运行历史审计工具前执行 `python tool/prepare_book_audit_workspace.py`，将数据复制到已忽略的本地审计目录。该步骤不联网，也不覆盖已有的不同内容。常规 `flutter test` 直接读取测试数据，不依赖本地工作文档。
