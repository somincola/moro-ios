# Push 通知与订阅契约

## 当前边界

Push 注册和 Mastodon Web Push 订阅属于生产链路。

- `PushRegistrationCenter` 管理系统通知授权、APNs device token 和 relay endpoint。
- `PushSubscriptionCoordinator` 在授权和设备令牌可用时检查每个有效会话。明确未取得 `push` 范围时暂停绑定，旧响应省略授权范围时由订阅接口判定。
- Web Push 的 `p256dh` 与 `auth` 密钥由 `WebPushKeyStore` 提供。
- `moroNotificationService` 从共享 Keychain 读取 Web Push 密钥，解密 relay 转发的 payload，改写通知内容并按 session 聚合 badge。
- `NotificationSettingsView` 读取现有订阅，并把通知类型和 policy 的变化经过防抖同步到服务器。应用内收件箱不按推送偏好过滤。
- `PushNotificationPayload` 只保留账号会话、通知 ID、类型和可选网页 URL；不会将密文、access token 或系统响应对象带入页面状态。
- `PushNotificationResolver` 使用通知所属账号解析目标；目标不可用时保留收件箱作为回退。
- 自动绑定失败不会阻塞登录或启动。临时错误有限退避，回前台重新检查未成功的会话。诊断日志不包含原始错误载荷或令牌。

## API 边界

- `GET /api/v1/push/subscription`：读取当前订阅。
- `POST /api/v1/push/subscription`：创建订阅或替换旧 endpoint。
- `PUT /api/v1/push/subscription`：更新 alerts 与 policy。
- `DELETE /api/v1/push/subscription`：删除订阅。
- `GET /api/v1/notifications/:id`：按通知 ID 获取具体通知及关联帖子/账号。通知 ID 不能作为帖子 ID 使用，也不能只在最新一页通知中查找。

## 生命周期契约

1. App 获取通知授权并注册远程通知。
2. APNs token 转为稳定的十六进制值。
3. 首登、追加、恢复、回前台和令牌变更均按已保存会话同步。按会话、实例、凭据摘要和设备令牌去重，每会话串行处理绑定，旧请求完成后以最新令牌为准。
4. 若服务器订阅已指向该 endpoint，则不重复创建；否则使用当前 Web Push 密钥重新绑定。
5. Notification Service 仅在共享会话列表仍有该 `x` 时解密和累加角标，交付前复核。无效或已移除的会话回退到通用标题并移除 `x`。冷启动在激活账号前先核对共享会话列表，空白回退不向其他账号累计角标，不读取 Mastodon access token。客户端无法保证取消系统弹窗或离线注销服务器订阅。
6. 用户修改订阅类型或 policy 时，仅在订阅存在后同步服务器；暂时失败保留本地设置，并等待后续变化或激活重试。明确缺少授权范围时提示重新登录，撤销被拒绝的待同步编辑，不向新凭据重放。
7. 普通切换保留其他会话的订阅。移除账号时先留存该会话客户端快照，清理本地任务和偏好，等待已发出的创建请求结束后尽力删除原订阅。离线失败不阻塞退出。详见[多账号推送与阅读互动契约](多账号推送与阅读互动契约.md)。

## 系统通知样式

- 「设置 → 通知 → 通知样式」把配置保存在本机 App Group，供此设备的所有账号使用。扩展在每次解密后读取配置，设置页使用同一格式化逻辑实时预览。
- 系统渲染应用图标，标题和正文来自实例。收信账号副标题支持「仅多账号时」「始终」「关闭」。缺少可靠的收信账号摘要时留空。
- 标题前缀符号按 `notification_type` 独立配置，所有类型默认均为「无」（默认即最简原生样式）。用户可为常用 6 类及可折叠的其余类型挑选预设、自选单个可见字符或设为「无」；配置了符号时以轻中点分隔显示为 `符号 · 原标题`，设为「无」时不加前缀也不留分隔符。
- 「显示头像」是独立开关，默认开启。扩展只在开启且实例提供 `icon` 时获取图片。头像通过匿名 HTTPS 请求获取、缩小为 PNG 并显式声明 `UTType.png` 类型提示后作为通知附件交付；下载失败或扩展到期时，仍交付已准备的文字、跳转信息和 badge。
- Mastodon 载荷中的 `access_token` 仅作凭据，展示模型不读取它。
- iOS 26.2 和 27.0 模拟器的本地系统横幅均验证了单行前缀与点击跳转。两个模拟器的横幅都未绘出头像，27.0 的系统日志确认已接收 PNG 附件，Quick Look 生成缩略图失败。真机右侧缩略图仍需验证。[Mastodon 官方 iOS 扩展采用相同的图片附件方式](https://github.com/mastodon/mastodon-ios/blob/develop/NotificationService/NotificationService.swift#L60-L76)。

## 系统通知快捷操作与点击

- App 根据本机设置注册操作和顺序，服务扩展为 `mention`、`status`、`quote` 选择相应通知分类。默认只启用喜欢。转发默认要求系统认证，可在设置内更改。回复进入前台，用户确认后才发帖。
- 普通点击和回复在主线程登记路由，清除和未知动作直接结束。喜欢、转发、收藏等待后台执行完成或超时。代理使用 completion handler，在主线程完成一次回调。
- 后台操作只使用 `x` 指定的收信会话及其客户端。先按通知 ID 找到原帖，URL 回退时核对原帖 URL 或 URI。已完成的操作保持当前状态，禁止重复点按变为撤销。可见性未知、私密或私信帖子不能后台转发。
- 操作默认分配 20 秒。服务器已确认的成功不会因缓存落盘超时而改判失败。超时结果未知，请打开原帖核对。失败提醒另外最多等待 2 秒，前台展示和点击都不计未读。无有效归属时只开收件箱。
- 回复要求明确的收信会话。若与当前账号不同，先通过编辑器的保存或放弃确认，再切换全局账号。取消或切换失败后终止对应请求。会话缺失时仅打开收件箱。
- 每次点击生成一个 UUID 请求。冷启动时先保留请求，等主界面和当前会话就绪、应用激活后再导航。连续点击时，新请求替换旧请求；旧任务不能消费或打开新请求的目标。
- 全屏发帖、其他根弹窗、添加账号或发布进行中时，等待界面空闲再处理。底部与最小化编辑器只有目标和作者都相符时才能直接恢复。
- relay 的 `x` 是 percent-encoded `StoredAccountSession.id`。另一已保存账号的通知先切换账号；账号已移除时只打开收件箱，不使用当前账号请求另一服务器的本地 ID。
- 先切换到收件箱的通知页并清空旧详情，再异步解析。通知未解密、字段缺失、通知已删除、服务端不支持接口和离线均不阻断进入应用。
- 有关联的普通帖子进入帖子详情；关注通知进入关注者主页；关注请求仍留在通知页，以保留批准/拒绝入口。
- 私信仅在会话的最后一条消息 ID 与目标消息完全匹配时进入会话；无法匹配时进入私信列表。不得仅凭发送者猜测会话。
- 推送包含可识别的 Mastodon 帖子 URL 时，通过当前服务器解析完整 URL 后进入原生详情。普通网页、无法解析的链接回退收件箱。
- 解析期间用户切换了页面、打开其他详情或开始编辑，不再强制拉回目标详情。

Mastodon 的标准推送包含 `notification_id`，不保证提供帖子 URL。可选 URL 只是补充，主路径以[通知详情 API](https://docs.joinmastodon.org/methods/notifications/#get-one)为准。

采用显式主线程 completion handler 是针对系统通知生命周期的兼容性加固；[Airship 19.11.0 的修复记录](https://github.com/urbanairship/ios-library/releases/tag/19.11.0)也记录了 async delegate 在后台线程完成所带来的生命周期问题。没有反馈设备的崩溃堆栈时，不将这个风险直接认定为其唯一根因。

## 验证重点

- 新安装、拒绝授权、稍后授权与系统设置重新开启。
- APNs token 变化、账号切换、退出后回退到另一账号。
- 已存在正确 endpoint 时不重复创建；旧 endpoint 能被替换。
- alerts / policy 更新失败不会覆盖本地设置，也不会阻塞应用内通知列表。
- Release 构建具备正确 Push entitlement，relay 服务可用，并能在真机完成端到端到达验证。
- 密文无法解密、重复通知 ID 和 Extension 即将超时时均能安全回退到 best-attempt 内容。
- `PushNotificationTests` 覆盖后台回调、主线程 completion、字段容错、账号请求保存、连续请求、通知详情查询、私信匹配、取消与回退。
- `PushServiceIntegrationTests` 用加密样例验证扩展在两次投递之间读取修改后的样式。`PushNotificationLayoutTests` 覆盖字段排列、头像下载失败和扩展超时的回退。
- `PushNotificationUITests` 使用隔离的 DEBUG 传输和真实主界面验证启动时排队、跨账号切换、帖子 URL、异常回退，以及后台点击系统通知横幅。
- 本地通知用于验证系统横幅和点击回调。生产端到端验证在真机上覆盖实例加密、relay 转发、APNs 投递、扩展解密和点击。

2026-09-10 本地验证：iPhone 17 Pro / iOS 26.4 模拟器构建通过，`Moro-UnitTests` 512 项通过，`PushNotificationUITests` 5 项通过（含启动排队、返回收件箱、跨账号、URL、异常回退和系统横幅点击）。DEBUG 场景的注入由 `StateObject` 保证每次启动只执行一次，避免视图重建干扰返回检查。反馈设备的原始崩溃日志及生产 APNs 冷启动仍需真机复核；详见本地 `build/qa/push-notifications/verification.json`。

## 实现入口

- `moro/Core/Services/PushRegistrationCenter.swift`
- `moro/Core/Services/PushNotificationPayload.swift`
- `moro/Core/Services/PushNotificationResolver.swift`
- `moro/App/MainTabView.swift`
- `moro/App/RootTabCoordinator.swift`
- `moro/Core/Services/PushSubscriptionCoordinator.swift`
- `moro/Core/Services/WebPushKeyStore.swift`
- `moroNotificationService/NotificationService.swift`
- `moroPushShared/PushNotificationLayout.swift`
- `moroPushShared/PushNotificationDelivery.swift`
- `moro/Modules/Settings/NotificationSettingsView.swift`
- `moro/Modules/Settings/PushNotificationLayoutSettingsView.swift`
- `moro/Modules/Settings/PushLayoutCardEditor.swift`
- `moro/Modules/Settings/PushLayoutSymbolPicker.swift`
- `moro/Core/API/MastodonClient.swift`
