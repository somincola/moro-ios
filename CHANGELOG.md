# Changelog / 更新日志

Published App Store updates, newest first. Chinese and English notes follow the published store text. Build numbers below are App Store build numbers; Xcode Cloud may assign a different number from the project settings.

按版本倒序整理的 App Store 发布记录。中英文说明以已发布商店文案为准；下列构建号为商店最终构建号，可能与工程中的构建号不同。

Source history in this repository begins with the 1.0.2 commercial baseline. Versions 1.0.0 and 1.0.1 are retained here as store history without source tags. The final 1.0.7 source is tagged `v1.0.7-build.37`; the original `v1.0.7` snapshot is preserved.

本仓库源码历史始于 1.0.2 商业版本基线。1.0.0、1.0.1 仅保留商店更新记录，不创建无对应源码的标签。1.0.7 最终源码使用 `v1.0.7-build.37` 标签，原 `v1.0.7` 快照保留。

[Latest release / 最新版本](https://github.com/somincola/moro-ios/releases/latest) · [All releases / 全部 Releases](https://github.com/somincola/moro-ios/releases) · [App Store](https://apps.apple.com/app/id6776115614)

## 1.10.0

App Store build / 构建号：**62**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.10.0) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.10.0)

### 中文

发帖切号、滑动手势、长文折叠与七档字号。

### English

Per-post account switch, swipe gestures, long-post collapse, and 7 text sizes.

## 1.9.4

App Store build / 构建号：**61**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.9.4) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.9.4)

### 中文

发帖投票现会自动读取当前 Mastodon 服务器的投票规则（最大选项数、单选项字数上限及可选时长范围），不再局限于固定 4 个选项。

全新优化投票编辑卡片：输入框边界与聚焦高亮更清晰，可删除选项改为独立的红色删除图标，并将投票时长与「允许多选」整合为紧凑控制栏，节省输入空间。

同步修复通知样式预览中的应用图标刷新，并补充备用图标在通知中的生效提示。

### English

Polls in the composer now adapt to your Mastodon server's actual limits — including maximum options, characters per option, and allowed poll durations — instead of staying fixed at 4 options.

Redesigned the poll editor with clearer input fields and focus highlights, distinct red delete buttons for removable options, and a compact bar combining poll duration and multiple choice to save vertical space.

Also kept the Notification Layout preview in sync with your active app icon and clarified how iOS refreshes notification icons after switching app icons.

## 1.9.3

App Store build / 构建号：**60**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.9.3) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.9.3)

### 中文

新增推送通知样式设置：在「设置 → 通知 → 通知样式」中，你可以为各类通知自定义标题前的动作符号（以轻中点分隔，默认不添加），即使对方昵称较长被截断，也能在锁屏上一眼辨认通知类型。

推送通知现支持显示发送者头像，并可随时在通知样式中开启或关闭，同时支持实时预览效果。

### English

Added Notification Layout settings: in Settings → Notifications → Notification layout, you can choose an optional prefix symbol for each notification type (separated by a middle dot, off by default) so you can recognize likes, boosts, follows, and more at a glance even when long display names truncate on the Lock Screen.

Push notifications now support showing the sender's avatar, with a simple toggle and live preview in Notification layout.

## 1.9.2

App Store build / 构建号：**59**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.9.2) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.9.2)

### 中文

完整支持 Mastodon v2 过滤动作：「完全隐藏」现会在时间线、通知、话题、列表、个人主页、搜索与回复中直接隐藏匹配嘟文，并新增「隐藏媒体并显示警告」选项。

全新过滤器管理与多关键词编辑：更清晰的规则卡片层级，支持为单条规则增删多个关键词与整词匹配。

优化过滤提醒横幅：直接展示命中的规则名称，并支持随时展开或重新隐藏嘟文。

反馈与关于页面新增 Moro 官方 Mastodon（@moro@m.somincola.org）与 X（@Moro_App）入口。

### English

Full Mastodon v2 filter support: "Hide completely" now removes matching posts from timelines, notifications, hashtags, lists, profiles, search, and replies, alongside a new "Hide media with a warning" option.

Redesigned Filter Management and multi-keyword editing: clearer rule cards and support for adding, editing, and removing multiple keywords per filter with whole-word matching.

Upgraded filter warning banners: clearly display the matched rule name and let you toggle between showing and re-hiding posts anytime.

Added official Moro Mastodon (@moro@m.somincola.org) and X (@Moro_App) links in Feedback and About.

## 1.9.1

App Store build / 构建号：**58**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.9.1) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.9.1)

### 中文

优化了部分界面细节，并修复了一些已知问题。

### English

Refined UI details and fixed several issues.

## 1.9.0

App Store build / 构建号：**57**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.9.0) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.9.0)

### 中文

原生支持 iPad，宽屏自动双栏分屏，支持多窗口并行。

新增灵动岛与锁屏实时活动，媒体上传发布进度随时可见。

新增控制中心控件与锁屏单行小组件，直达发帖、搜索与收件箱。

接入系统 Spotlight 聚焦搜索，直达本地书签、列表与远程实例。

扩展快捷指令与 Siri 套件，支持预填文本发帖与打开远程站。

新增外接键盘快捷键与底层跨平台架构优化，体验更稳健。

### English

Native iPad support with adaptive split view and multi-window isolation.

Live Activities on Dynamic Island and Lock Screen for media upload progress.

Control Center controls and inline Lock Screen widget for Post, Search, and Inbox.

CoreSpotlight indexing to jump straight to bookmarks, lists, and remote servers.

Expanded Shortcuts and Siri intents for pre-filled posting and remote timelines.

Hardware keyboard shortcuts and modular core architecture improvements.

## 1.8.0

App Store build / 构建号：**56**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.8.0) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.8.0)

### 中文

新增 iCloud 同步，跨设备同步偏好与列表顺序。

支持通知分组，自动聚合同类喜欢、转发与关注。

新增远程实例时间线，可浏览他站动态并直接互动。

定时发布回归，支持预约发帖及随时改期或取消。

统一优化弹窗与按钮手感，修复带图无法切光标问题。

### English

iCloud Sync keeps your preferences and list order in sync across devices.

Grouped notifications automatically combine similar likes, boosts, and follows.

Remote instance timelines let you browse other servers and interact right away.

Scheduled posts are back—schedule, reschedule, or cancel anytime.

Refined sheets and button feel, plus fixed cursor tapping with attached photos.

## 1.7.0

App Store build / 构建号：**55**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.7.0) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.7.0)

### 中文

新增限时静音功能：静音任意账号时，你可以自由选择静音时长（30 分钟、1 小时、6 小时、24 小时、7 天或永久），并可决定是否同时隐藏来自该账号的通知，到期后自动恢复。

新增独占列表（Exclusive Lists）支持：在创建或编辑列表时开启「从首页隐藏」，列表成员的嘟文将仅出现在该列表中，不再混入首页时间线；列表页也同步焕新为顶部横向切换，并支持长按拖动排序与完整编辑。

新增账号备注：可在任意用户主页添加仅自己可见的私人备注，并随 Mastodon 账号跨设备同步，方便随时记下关注原因或背景信息。同时优化了书签、喜欢页面与多处交互细节。

### English

Timed Mute is here: when muting an account, choose a duration (30 minutes, 1 hour, 6 hours, 24 hours, 7 days, or indefinitely) and decide whether to hide notifications from that account as well — it automatically unmutes when time is up.

Exclusive Lists support: turn on “Hide from Home” when creating or editing a list so posts from its members appear only in that list instead of your Home timeline. Lists also get a cleaner tab switcher, drag-to-reorder management, and full list editing.

Account Notes: add private notes on any profile — visible only to you and synced across devices with your Mastodon account — so you can remember who someone is or why you followed them. Bookmarks, Favorites, and transitions across the app have also been refined.

## 1.6.0

App Store build / 构建号：**54**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.6.0) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.6.0)

### 中文

回到 Moro 时，首页时间线现在能更稳地停在你上次读到的位置，即使有新帖到达或滑动中切出也不再跑偏。在「设置 › 阅读与媒体 › 重新打开时」里，你可以选择保持阅读位置（默认）、按离开时长智能回到最新（支持 30 分钟到 24 小时自定义），或总是显示最新（带短时防误触保护）。

新增跨设备同步阅读进度（Beta）：通过 Mastodon 官方 Marker API 同步首页进度，在网页端或其他设备读到更新的内容时自动跟进，在本机回看旧帖则不会倒推进度。

### English

Your home timeline now holds your exact reading spot more reliably when you return to Moro, even when new posts arrive or you leave mid-scroll. Under Settings → Reading & Media → On Reopen, choose whether to keep your reading position (default), smart-refresh after a custom away interval (30 minutes to 24 hours), or always open at the latest posts with a brief grace period against quick app switches.

Cross-device reading sync (Beta) is here too: powered by Mastodon’s Marker API, newer progress from the web or another device moves your home timeline forward automatically, while browsing older posts on this device won’t roll progress back.

## 1.5.1

App Store build / 构建号：**53**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.5.1) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.5.1)

### 中文

在帖子详情点「查看互动」，就能看看谁喜欢或转发了这条帖子。个人资料昵称、简介、附加信息和置顶嘟文也能显示自定义动态表情。

主屏幕小组件换了新设计，长按 Moro 图标即可搜索或发帖。新增雨林大象图标，自定义导航里的账号切换菜单也会跟随头像位置弹出。

### English

Open a post’s interactions to see who favorited or boosted it. Custom emoji now come to life in profile names, bios, profile fields, and pinned posts.

Home Screen widgets have a new look. Touch and hold the Moro icon to search or write a post, or choose the new rainforest elephant app icon. The account switcher now opens next to your avatar wherever you place it in the tab bar.

## 1.3.2

App Store build / 构建号：**48**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.3.2) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.3.2)

### 中文

做了一些优化，\
修复视频图片的发帖选取问题；

### English

Made some improvements.\
Fixed issues selecting videos and photos when composing posts.

## 1.3.1

App Store build / 构建号：**47**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.3.1) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.3.1)

### 中文

- 从相册直接分享照片：选择 Moro 后图片会进入发帖编辑器，由你决定何时发布

- 回到 Moro 时时间线停在原来的位置，新嘟文轻点即可查看

- 通知中轻点行为或时间打开对应嘟文，轻点头像或昵称打开个人主页

- 在支持的服务器上，单条嘟文可添加更多附件

- 问题修复与细节打磨

### English

- Share photos straight from Photos: choose Moro and they open in the composer, ready for you to post

- Your timeline keeps its place when you come back, with new posts one tap away

- In Notifications, tap the action or the time to open the post, and the avatar or name to open the profile

- More attachments per post on servers that allow them

- Bug fixes and polish

## 1.3.0

App Store build / 构建号：**46**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.3.0) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.3.0)

### 中文

Moro 1.3 让 iPhone Duo 更顺手：

- 展开横握时，点开嘟文才在右侧打开面板，可随时关闭或全屏查看

- 各页面的操作移到侧边栏，界面更清爽

- 列表页全新设计，在 iPhone Duo 上双栏浏览

- 动态头像、GIF 与视频播放更流畅、更省内存

- 默认主题蓝色更沉稳

- 性能优化与问题修复

### English

Moro 1.3 makes iPhone Duo even better:

- Held open, a post opens in a side panel only when you tap it; close it or go full screen any time

- Every tab's controls move to the side bar for a cleaner layout

- Redesigned Lists, with two columns on iPhone Duo

- Smoother animated avatars, GIFs and videos that use less memory

- A deeper default blue

- Performance improvements and bug fixes

## 1.2.0

App Store build / 构建号：**45**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.2.0) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.2.0)

### 中文

Moro 1.2 为 iPhone Duo 而来：

- 支持 iPhone Duo，展开后双栏浏览

- 大屏阅读更舒适

- 刷新、图片查看与连接更稳定顺手

- 性能优化与问题修复

### English

Moro 1.2 is ready for iPhone Duo:

- Support for iPhone Duo, with two columns when unfolded

- More comfortable reading on larger displays

- Smoother refreshing, image viewing and connections

- Performance improvements and bug fixes

## 1.1.0

App Store build / 构建号：**42**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.1.0) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.1.0)

### 中文

Moro 1.1 带来全新的开始：

- 全新开屏与登录：一张星网凝聚成星球；输入服务器域名，点亮属于你的那颗星

- 多账号：登录多个账号，长按「我」即可切换

- 外观：自选主题色，调整帖子字号

- 个人资料：一页编辑全部资料，轻松替换或移除头像与封面

- 帖子图片可保存与分享，新增敏感内容设置

- 可为关注的人开启新帖提醒

- 修复部分服务器上搜索页发现内容无法加载等问题

### English

Moro 1.1 is a fresh start:

- A new welcome and sign-in: a starry net gathers into a globe, and typing your server's domain lights up its star

- Multiple accounts: sign in to more than one and switch with a long press on Me

- Appearance: pick a theme color and adjust post text size

- Profile: edit everything on one page, and replace or remove your avatar and header with ease

- Save and share images from posts, plus new sensitive content settings

- Turn on new-post alerts for people you follow

- Fixed discovery not loading in Search on some servers, and other improvements

## 1.0.9

App Store build / 构建号：**39**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.0.9) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.0.9)

### 中文

修复发帖后的时间线插入顺序错误。

### English

Fixed incorrect timeline insertion order after posting.

## 1.0.8

App Store build / 构建号：**38**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.0.8) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.0.8)

### 中文

增加多语言适配。

### English

Added multilingual support.

## 1.0.7

App Store build / 构建号：**37**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.0.7-build.37) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.0.7-build.37)

### 中文

1. 重新设计举报流程，步骤更清晰，提升用户体验。
2. 优化通知收件箱与设置，改善个人资料、时间线切换和图片浏览体验。
3. 修复链接与 @提及无法点击、未读和置顶状态异常等问题。
4. 增加 Swift 兼容代码，提升 iOS 26.2 稳定性。

### English

1. Redesigned the reporting flow with clearer steps and an improved user experience.
2. Improved the notification inbox and settings, profile pages, timeline switching, and image viewing.
3. Fixed unresponsive links and @mentions, incorrect unread and pinned states, and other issues.
4. Added Swift compatibility code to improve stability on iOS 26.2.

### Source history / 源码说明

本 Release 使用最终线上构建 37 的源码标签 `v1.0.7-build.37`。原 `v1.0.7` 标签继续保留早期构建 33 的快照。

This release uses `v1.0.7-build.37`, the source of the final App Store build 37. The original `v1.0.7` tag preserves the earlier build 33 snapshot.

## 1.0.6

App Store build / 构建号：**29**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.0.6) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.0.6)

### 中文

- 新增「苹果软糖」「斑马印刷」「还没醒」三款应用图标，并为可选图标适配深色模式。

- 优化图片浏览与长图阅读：缩放、拖动更顺畅；图片描述按需查看，不再遮挡画面。

- 时间线自动补齐遗漏动态，改进新帖提醒；同时修复发帖、推送打开及部分昵称表情导致的问题。

### English

- Added three app icons—Apple Gummy, Zebra Print, and Not Awake—and dark variants for all selectable icons.

- Improved photo viewing and tall-image reading: smoother zooming and panning, with ALT descriptions shown on demand instead of covering the image.

- Timeline gaps now fill automatically, and new-post notices are clearer. Fixed issues with publishing, opening push notifications, and some display-name emoji.

## 1.0.5

App Store build / 构建号：**27**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.0.5) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.0.5)

### 中文

- 重新设计发帖与回复，支持 @ 和话题标签补全及高亮。

- 优化搜索与底部导航，让浏览和输入更自然。

- 改善私信与通知，修复链接显示、跨站帖子打开和键盘遮挡问题。

### English

- Redesigned posting and replies with mention and hashtag suggestions and highlighting.

- Refined search and tab navigation for smoother browsing and typing.

- Improved messages and notifications; fixed link handling, opening remote posts, and keyboard overlap.

## 1.0.4

App Store build / 构建号：**26**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.0.4) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.0.4)

### 中文

- 优化探索与搜索，支持最近搜索，返回时保留列表位置。

- 改善个人资料编辑，支持附加信息排序、精选标签和显示设置。

- 优化回复串阅读、@ 自动填充和通知，修复编辑帖子时的链接与标签问题。

### English

- Improved Explore and search, with recent searches and your list position preserved when you return.

- Refined profile editing, with reorderable extra fields, featured hashtags, and display settings.

- Improved reply threads, automatic mentions, and notifications. Fixed link and hashtag issues when editing posts.

## 1.0.3

App Store build / 构建号：**17**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.0.3) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.0.3)

### 中文

- 支持动态自定义表情预览和图片多选上传。

- 优化帖子和个人资料解析，以及置顶帖子的样式和交互。

### English

- Animated custom emoji previews and multi-photo uploads.

- Improved post and profile rendering, plus pinned-post styling and interactions.

## 1.0.2

App Store build / 构建号：**12**。

[Release](https://github.com/somincola/moro-ios/releases/tag/v1.0.2) · [Source / 源码](https://github.com/somincola/moro-ios/tree/v1.0.2)

### 中文

- 改进搜索、探索、话题标签时间线、个人资料及交互状态同步

- 优化投票、代码块、提及、标签和单图布局

- 提升发帖体验，改进光标、键盘、表情、媒体及内容警告处理

- 改进私信、辅助功能、动态字体及布局一致性

- 修复互动数量、缓存刷新、视频资源释放及整体稳定性

### English

- Improved search, Explore, hashtag feeds, profiles, and interaction state syncing

- Refined polls, code blocks, mentions, tags, and single-image layouts

- Made composing smoother with more reliable cursor, keyboard, emoji, media, and content-warning handling

- Improved direct messages, accessibility, Dynamic Type, and layout consistency

- Fixed engagement counts, cache freshness, video resource cleanup, and overall stability

### Source history / 源码说明

现有 `v1.0.2` 标签保存商业仓库基线（工程构建号 11）；App Store 最终发布构建号为 12。

The existing `v1.0.2` tag preserves the commercial repository baseline (project build 11); the published App Store build is 12.

## 1.0.1

App Store build / 构建号：**10**。

Historical store record; this version predates the source history in this repository. / 历史商店版本，早于本仓库源码历史。

### 中文

本次更新统一了导航与页面样式，重新设计了通知和私信，优化了设置、关注与粉丝列表、帖子与媒体及话题标签渲染和探索页，并提升了多语言兼容性、布局一致性和稳定性。

### English

- Unified navigation and page styling

- Improved notifications, messages, Settings, and follow lists

- Enhanced post, media, hashtag, and Explore rendering

- Refined keyboard and emoji switching in the composer

- Fixed localization, layout, and stability issues

## 1.0.0

App Store build / 构建号：**7**。

Historical store record; this version predates the source history in this repository. / 历史商店版本，早于本仓库源码历史。

### 中文

首次发布。此版本未提供单独的更新说明。

### English

Initial release. No separate What’s New text was supplied for this version.
