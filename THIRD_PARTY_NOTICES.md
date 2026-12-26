# 第三方代码声明

## matrix-rust-sdk 和 matrix-rust-components-swift（The Matrix.org Foundation C.I.C.）

聊天、端到端加密、同步、设备验证用 [matrix-rust-sdk](https://github.com/matrix-org/matrix-rust-sdk)，
iOS 和 Mac 上通过基于官方 [matrix-rust-components-swift](https://github.com/matrix-org/matrix-rust-components-swift)
的公开分支 [awe0io/matrix-rust-components-swift](https://github.com/awe0io/matrix-rust-components-swift)
（模块 `MatrixRustSDK`，静态链接进 App，版本见 `BeamMatrix/Package.swift`）使用。
我们在公开分支 [awe0io/matrix-rust-sdk](https://github.com/awe0io/matrix-rust-sdk)（分支 `beam-26.12.07`）中做了修改：
在加密房间里对 `m.reaction` 走 Megolm 加密并隐藏外层 `m.relates_to`，取消表情回应改为发送加密的
`io.awe0.beam.reaction.remove` 事件以消除被撤回密文的幽灵气泡，并在时间线聚合层做了确定性裁决。
两者均以 Apache License 2.0 发布，版权归 The Matrix.org Foundation C.I.C. 及其贡献者；两个仓库都没有 NOTICE 文件。
许可全文：<https://www.apache.org/licenses/LICENSE-2.0>。

```
Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
```

## GlassIntroKit（Jiaxu Li）

欢迎页的液态玻璃开场（`App/Views/WelcomeView.swift`）用 [GlassIntroKit](https://github.com/Jiaxu-Li/GlassIntroKit) 0.2.0，
收进仓库 `Vendor/GlassIntroKit`、改过一部分（改了什么见那里的 README，改过的文件开头都写明），静态链接进 App。以 Apache License 2.0 发布，许可全文和完整的 NOTICE 随 App 一起带着（`App/Resources/ThirdPartyLicenses.txt`，“我 → 高级 → 开源致谢 → 许可全文”）。
它的 NOTICE 里和我们用到的部分有关的内容（演示 App 的森林图、文档里的设备外框我们没有用）：

```
GlassIntroKit
Copyright (c) 2026 Jiaxu Li

This product is licensed under the Apache License, Version 2.0.
See the LICENSE file for the full text.

Original works
--------------
The following are the author's own works and are included under the same
license:

  - The "hello" handwriting stroke.
  - The default mark design.

SF Symbols
----------
SF Symbols are Apple's and are subject to Apple's terms. GlassIntroKit uses
them through the system and does not redistribute them.
```

## WebRTC（The WebRTC project authors）

语音、视频通话的媒体部分用 [WebRTC](https://webrtc.org)，iPhone 上用 [stasel/WebRTC](https://github.com/stasel/WebRTC)
预编译的包（版本见 `project.yml`）。许可如下：

```
Copyright (c) 2011, The WebRTC project authors. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are
met:

  * Redistributions of source code must retain the above copyright
    notice, this list of conditions and the following disclaimer.

  * Redistributions in binary form must reproduce the above copyright
    notice, this list of conditions and the following disclaimer in
    the documentation and/or other materials provided with the
    distribution.

  * Neither the name of Google nor the names of its contributors may
    be used to endorse or promote products derived from this software
    without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
"AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Yohaku（Innei）

“我”页头像被吸进灵动岛的效果（`App/Views/IslandAvatarView.swift`）移植自 Innei 的
[Yohaku](https://github.com/Innei/Yohaku) 里的 `apps/mobile/modules/yohaku/ios/Settings/SettingsAvatarView.swift`（提交 d7c0b80）。
该文件照 [Telegram iOS](https://github.com/TelegramMessenger/Telegram-iOS) 的 `PeerInfoHeaderNode` 实现，
遮罩关键帧取自 Telegram 的 `UserAvatarMask.tgs`。Yohaku 仓库没有声明许可，版权归原作者。

## Dynamic-Island-SwiftUI-Demo

“我”页的页面结构（吊顶的名字和账号、滚到一半自动展开或收起，`App/Views/MeView.swift`）移植自 Konstantin Stolyarenko 的
[Dynamic-Island-SwiftUI-Demo](https://github.com/stolyarenkoks/Dynamic-Island-SwiftUI-Demo)。原许可如下：

```
The MIT License (MIT)

Copyright © December 06, 2026 Konstantin Stolyarenko

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

Additional Condition:
If you use this software in your project, you must provide clear attribution
to the original author (Konstantin Stolyarenko) and include a link to the
original repository: https://github.com/stolyarenkoks/Dynamic-Island-SwiftUI-Demo

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Element X iOS（Element Creations / New Vector）

扫码登录电脑时手机读二维码的做法（`App/Support/QRScanner.swift` 的相机取景、`BeamKit/Sources/BeamCore/QRLogin.swift`
的 `QRPayload` 从 `CIQRCodeDescriptor.errorCorrectedPayload` 拆出二进制内容）参照
[Element X iOS](https://github.com/element-hq/element-x-ios) 的 `QRCodeScannerView.swift` 和
`AVMetadataMachineReadableCodeObject.swift`（后者又基于 PetrusM 的 gist），按 Beam 的需要重写。
Element X iOS 以 AGPL-3.0-only 发布，版权归 Element Creations Ltd. 和 New Vector Ltd.。

## Matrix 规范（matrix-org/matrix-spec）

设备验证时表情的中文名（`BeamKit/Sources/BeamCore/Verification.swift` 的 `VerificationEmoji.chineseNames`）取自
[matrix-spec](https://github.com/matrix-org/matrix-spec) 的 `data-definitions/sas-emoji.json`（zh_Hans 翻译），
以 Apache-2.0 发布，版权归 The Matrix.org Foundation C.I.C.。
