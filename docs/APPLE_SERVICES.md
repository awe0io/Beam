# 接入苹果服务（#203）

付费开发者账号能用上、对 Beam 有用的都接，一项一个 PR。共同前提：

- 免签包、自己搭的服务器照旧能用：没有签名能力就不显示入口，不报错。
- 不给苹果或系统留聊天内容。交给系统的（意图、捐赠、实时活动、小组件）最多到“谁、哪个聊天”，开着应用锁时一样都不给。
- 新的签名能力写进 `project.yml` 的 entitlements，云端自动签名会替 App ID 开；每项都先在分支上传一次 TestFlight 验签名。

## 1. 通信通知

通知上显示发信人头像（群聊是群头像），专注模式能按人放行。

- 签名：主程序加 `com.apple.developer.usernotifications.communication`，`NSUserActivityTypes` 加 `INSendMessageIntent`；通知扩展不用加（Element X 也只加在主程序）。Mac 版现在是临时签名，带受限能力会打不开，等第 4 项。
- `NotificationDecryptor` 除了字，多给一份 `NotificationSender`：发信人 ID、名字、房间 ID、群名（私聊为空）、头像数据。头像用 `getMediaThumbnail(192×192)`，尺寸和聊天列表一样，能命中 SDK 本机的媒体缓存；没缓存才下，最多等 3 秒，超时就不带头像，不耽误通知。
- 没头像的人：扩展里画一张和 App 一样的首字圆（颜色按同一套哈希，配色和哈希挪进 BeamCore 共用）。
- 交付：`INSendMessageIntent`（`content` 留空，不带正文；`conversationIdentifier` = 房间 ID；群聊填 `speakableGroupName`，头像设在群名那一项）→ `INInteraction` 方向 incoming → `donate` → `content.updating(from:)`。`updating` 失败就用原来的文字通知。
- 应用锁开着、记号对不上、解不开：不建意图、不捐赠，照旧“新消息”。捐赠前、交付前各核一次。
- 清理：退出登录、令牌失效、注销、打开应用锁时 `INInteraction.deleteAll()`；删掉一个聊天时按 `groupIdentifier`（= 房间 ID）删。退出后 3 秒的补扫里也再删一次（扩展是另一个进程，可能刚捐完）。
- 邀请不做成通信通知：陌生人能随便设名字和头像，不该借系统样式显得可信。
- 点系统建议里的人：`onContinueUserActivity(INSendMessageIntent)` 取房间 ID，走点通知那条路（解锁后再进）。房间不在当前账号里就不动。

## 2. 系统分享菜单

- 新目标 `BeamShareExtension`（`io.awe0.beam.share`），共用 App Group。界面只有“正在准备”，不在扩展里登录、开库、发消息（扩展内存小，SDK 发附件要整个读进内存）。
- 流程：把文件原样拷进共享容器 `ShareInbox/<uuid>/`（`loadFileRepresentation`，不转码；写一份清单，全部拷完才改名成可见）→ 用自定义网址 `io.awe0.beam:/share` 打开主程序 → 主程序解锁后弹“发给谁”（列表顶上是“我的设备”）→ 走现有发附件的路。
- 从响应链上拿 `UIApplication` 打开主程序不是正式接口（Element X 上架版在用）。打不开就在扩展里写明“打开 Beam 继续发送”，主程序回到前台时看收件箱里有没有没发的。
- 网址只当“去看收件箱”的信号，不带内容：谁都能打开这个网址。
- 收的类型：图片、视频、文件、文字、网址，一次最多 20 个，单个 100 MiB 以内，超了当场说。
- 清理：发出、取消、退出登录就删；超过 24 小时没处理的启动时删。文件保护 `completeUntilFirstUserAuthentication`，不进备份。
- 系统建议的人（分享菜单第一排）：主程序发出消息后捐赠 outgoing 意图，只带房间 ID、名字、头像。应用锁开着不捐。

## 3. 敏感图片识别

- `com.apple.developer.sensitivecontentanalysis.client`。先核实个人账号能不能签上，签不上这项就不做。
- 只看别人发来的图片和视频；`analysisPolicy == .disabled`（用户没开系统的“敏感内容警告”）就完全不跑，Beam 里不另设开关。
- 下好、还没显示时判断；判断期间显示占位，不先闪出原图。敏感的盖模糊和一句“可能是敏感内容”，点开才看，点开后这次会话里记住。结果只放内存，不上报、不写服务器。
- 看图页、照片和文件页、聊天详情用同一个判断。
- 模拟器上总是返回不敏感，只能真机试；测试用桩。

## 4. Mac 版签名、公证、上架

- 和 iOS 同一个 App 记录（bundle ID 相同）。`apple.yml` 加一轮 macOS 的 archive → 导出 `app-store-connect` → 传 TestFlight；自动签名用同一把钥匙。
- App Group 在 Mac 上要带团队前缀或用描述文件授权，先不共用容器：Mac 只有一个进程，用不着。
- 签上以后再开：通信通知、苹果登录、通行密钥、远程推送（App 没开时也能收）。各自单独 PR。
- 已经在用的临时签名包：钥匙串访问权、沙盒容器会不会变，先在测试账号上验升级，再定要不要重新登录。

## 5. 大文件传输的进度

- 用 iOS 26 的 `BGContinuedProcessingTask`，不自己写 ActivityKit：它让退到后台的传输继续跑，系统自己在灵动岛和锁屏显示进度、带停止按钮。自己写实时活动只有画面，App 一挂起上传照样断。
- 只有用户自己点了发送、加起来超过 10 MB 才登记；真正的上传还在原来的地方跑，任务只报进度。
- 标题只写“正在发送文件”和个数，不写文件名、发给谁。
- 系统提前收回和用户点停止分不出来：两种都当“暂停”，回来能接着发，不丢文件。
- 论坛有人报锁屏几分钟后失败，所以现有的 `beginBackgroundTask` 留着兜底，真机上验锁屏 5 分钟。

## 6. 小组件、快捷指令

- App Intents：“打开我的设备”“把文件发给我的设备”（快捷指令里能接文件）。发文件要打开 App。
- 小组件目标 `BeamWidgets`：桌面小号、锁屏圆形、控制中心按钮，点了打开“我的设备”。都是静态的，不读聊天库，不显示未读和内容。

## 7. App Attest

- 只在 Beam 自己的服务器、签名包上用；校验放 `beam-mailcode`，免签包和自托管没有它也照样能注册。
- 用处：发验证码、注册时带有效证明的放宽限流，没带的维持现在的限流。不能当成门槛。
- 证书链校验要引入 `cryptography` 和 CBOR 解析；钥匙计数器存进 mailcode 的数据目录。放最后做。

## 顺序

1 → 2 → 3 → 5 → 6 → 4 → 7。界面和手感类的传 TestFlight 让用户试过再合。
