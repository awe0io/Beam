import SwiftUI

/// 原生展示的法律文档（隐私政策、用户协议），内容与仓库 `docs/PRIVACY.md`、`docs/TERMS.md` 保持一致。
enum LegalDocument: String, Identifiable, Hashable {
    case privacy
    case terms

    var id: String { rawValue }

    var title: String {
        switch self {
        case .privacy: String(localized: "隐私政策")
        case .terms: String(localized: "用户协议")
        }
    }

    var updatedDate: String {
        switch self {
        case .privacy: "2026-12-22"
        case .terms: "2026-12-22"
        }
    }

    /// 供 `LegalLinksText` 拦截自定义链接在应用内原生打开。
    var internalURL: URL {
        URL(string: "beam-legal://\(rawValue)")!
    }

    static func from(internalURL url: URL) -> LegalDocument? {
        guard url.scheme == "beam-legal", let host = url.host(percentEncoded: false) else { return nil }
        return LegalDocument(rawValue: host)
    }
}

/// 隐私政策和用户协议的原生阅读页：连续文档排版（不切碎成卡片），不跳出到外部浏览器。
struct LegalDocumentView: View {
    let document: LegalDocument

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("最后更新：\(document.updatedDate)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                switch document {
                case .privacy:
                    privacyContent
                case .terms:
                    termsContent
                }
            }
            .textSelection(.enabled)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color.beamBackground)
        .navigationTitle(document.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: 隐私政策（对应 docs/PRIVACY.md）

    @ViewBuilder private var privacyContent: some View {
        paragraph("Beam 是一个端到端加密的聊天和文件互传 App，基于开放的 Matrix 协议。本政策说明 Beam App 和默认服务器 beam.awe0.com（下称“我们的服务器”）会处理哪些数据。如果你在 App 里换成了别的 Matrix 服务器，那台服务器上的数据由它的运营者负责，适用它的隐私政策。")

        section("我们看不到的") {
            labeledBullet("消息和文件的内容。",
                          "消息、照片、视频、文件在你的设备上加密后才发出去，只有聊天里的设备能解开。我们的服务器只存加密后的数据，没有解开的钥匙。")
            labeledBullet("你的聊天备份钥匙。",
                          "聊天记录的加密备份由你的通行密钥在本机保护后存在服务器上，解开的钥匙只在你的设备与通行密钥里，我们拿不到。")
            paragraph("例外：")
            labeledBullet("举报时你主动交给我们的内容。",
                          "举报一条消息时，App 会把那条的内容（太长的截到约 2000 字节）随举报一起发给我们审核（见用户协议）。")
            labeledBullet("服务器管理房间。",
                          "只有服务器管理员能看到的“服务器管理”会话按服务器的要求不加密，App 里会标明“这里不加密”。普通用户不会遇到。")
            labeledBullet("表情回应。",
                          "对消息点的表情回应（比如 👍）现在不加密（Beam 用的 Matrix SDK 不加密表情回应），服务器能看到你对哪条消息回应了哪个表情，看不到那条消息的内容。")
        }

        section("我们的服务器存了什么") {
            paragraph("为了让聊天能用，服务器需要存这些（Matrix 协议本身决定的）：")
            labeledBullet("账号：", "姓名、头像、账户 ID（和你以前用过的）、密码的哈希值。用于登录，让好友找到你。")
            labeledBullet("设备：", "设备名、设备 ID、最近一次使用的时间和 IP 地址。用于在“已登录的设备”里给你看，发现陌生设备。")
            labeledBullet("加密后的消息、文件和加密钥匙备份：", "用于送达到你和对方的各台设备。")
            labeledBullet("聊天的元数据：", "你在哪些聊天里、聊天成员、消息的时间和大小、已读到哪一条（已读回执；“我”页关掉后别人看不到，服务器照样记着）。用于把消息送到对的人、同步你各台设备的已读状态；这部分不是加密的。")
            labeledBullet("举报：", "谁举报的、举报的消息 / 用户 / 聊天、原因和 App 附上的消息内容。用于审核和处理举报，存在服务器上只有管理员在的房间里（这个房间不是端到端加密的），不写进日志。管理员怎么处理的（时间、动作、对象，比如“锁定了某个账号”）也记在这个房间里。")
            labeledBullet("访问日志：", "IP 地址、时间、请求的接口；计时日志另记每个请求的耗时和收发字节数（路径只记接口种类，不记设备、聊天、文件的 ID）。用于排查故障和速度问题、防止滥用（比如限制猜密码），每天轮转，留 7 天。")
            labeledBullet("邮箱：", "服务器打开了邮箱验证以后，注册时要填。用来登录、找回密码、发验证码、防止批量注册；和账号存在一起，别的用户看不到，注销账号时删除。验证码邮件由我们自己的邮件服务器发给你的邮箱服务商，发信日志里会有你的邮箱和发送结果。")
            labeledBullet("Apple 登录：", "用“通过 Apple 继续”登录、注册或者关联过才有：Apple 给这个 App 的用户标识，只用来认出是你。注册时还会用 Apple 给的邮箱（可以选“隐藏邮件地址”），和上面的邮箱一样处理。不存 Apple 的登录令牌；Apple 给的姓名只用来填好你的 Beam 姓名。用 Apple 确认来注销时，马上删除并撤销授权；用密码注销的，这个标识会留着，授权要你自己到 Apple 账号里移除。")
            paragraph("我们不要求手机号，不收集通讯录，不往你的邮箱发广告。")
        }

        section("App 在你设备上做的") {
            bullet("聊天记录存在设备上，用存放在钥匙串里的钥匙加密。登录凭据存在钥匙串里，不存你的密码。")
            bullet("在聊天里选照片和视频要相册权限（可以只给部分照片，不给也能用系统的照片选择器）。相册只在你的手机上读，用来显示可选的照片；只有你选中发送的那几张才会加密发出。发给别人的照片、视频带拍摄位置时会先问你要不要去掉（读不出来的按可能带位置处理）；发到只有你自己的“我的设备”不问。")
            bullet("扫一扫（加好友、登录电脑）时用相机，只在手机上认二维码，画面不保存、不上传。")
            bullet("在聊天里，App 只看剪贴板里有没有图片（只看类型，不读内容），有就提示可以一键发送；你点了发送才读出图片，加密发出。")
            bullet("打开应用锁后，Face ID / Touch ID 由系统在设备上验证，App 只知道“通过了没有”，拿不到你的面容或指纹数据。")
            bullet("没有广告、统计分析、追踪，也没有任何第三方 SDK 收集你的数据。")
        }

        section("分享数据") {
            paragraph("我们不出售、不出租你的数据，也不和广告商或数据商分享。只有在法律要求时，才会提供我们实际持有的数据；消息和文件的内容是加密的，我们无法提供。")
        }

        section("保存多久、怎么删除") {
            paragraph("数据保存到你注销账号为止。在 App 的“我 → 注销账号”里输入登录密码（或者用 Apple 确认）就能注销，也可以通过下面的方式联系我们删除。注销时：")
            bullet("在 App 里注销的，服务器上的加密钥匙备份马上删除。通过联系我们删除的，我们没有办法删这份备份，它会留在服务器上；它用你的备份密钥加密，我们解不开。")
            bullet("账号停用，登录凭据、设备、个人资料（名字、头像）和账号设置删除，你退出所有聊天，账户 ID 不会再给别人用。")
            bullet("你上传过的文件（加密的照片、视频、附件，以及头像）随后从服务器删除，一般在一天之内；删除后聊天里的对方也打不开了。")
            bullet("你发过的加密消息仍在聊天记录里（服务器只有密文，读不了），对方设备上已经收到的副本不受影响。")
            bullet("服务器的备份里还有注销前的数据：本机备份 7 天、异地加密备份最多 5 周后自动删除。备份只在整台服务器出故障时用来恢复。")
            paragraph("退出登录时，App 会删掉这台设备上的聊天数据。")
        }

        section("儿童") {
            paragraph("Beam 不面向 13 岁以下的儿童（在欧盟为 16 岁以下）。")
        }

        section("变更和联系") {
            linkedParagraph("本政策有变化时会更新说明并修改上面的日期。问题和请求可以在 [GitHub 项目主页](https://github.com/awe0io/Beam/issues) 联系我们。")
        }
    }

    // MARK: 用户协议（对应 docs/TERMS.md）

    @ViewBuilder private var termsContent: some View {
        paragraph("使用 Beam App 和默认服务器 beam.awe0.com（下称“服务”）即表示你同意本协议。不同意请不要注册或使用。")

        section("账号") {
            bullet("注册可能需要验证邮箱、填邀请码（注册时会告诉你要哪些）。你要对自己账号下的活动负责，保管好登录密码和通行密钥；如果通行密钥丢失且没有其他已登录设备，我们无法帮你找回加密的聊天记录。")
            bullet("你需要满足所在地区使用这类服务的最低年龄（不低于 13 岁，欧盟不低于 16 岁）。")
        }

        section("不允许的内容和行为（零容忍）") {
            paragraph("不得用 Beam 发送、存储或传播：")
            bullet("违法内容，包括任何涉及未成年人的性内容；")
            bullet("骚扰、威胁、仇恨、煽动暴力的内容；")
            bullet("垃圾信息、诈骗、恶意软件；")
            bullet("侵犯他人知识产权或隐私的内容。")
            paragraph("也不得攻击、滥用服务（比如批量注册、猜密码、绕过限制）。")
        }

        section("举报和拉黑") {
            paragraph("你可以在 App 里举报消息或用户，也可以拉黑对方，拉黑后不再看到对方的消息。因为内容是端到端加密的，我们看不到聊天内容；举报时 App 会把你举报的那几条内容一起交给我们审核。我们会在 24 小时内处理举报，对违规账号采取删除内容、停用账号等措施。")
        }

        section("服务") {
            bullet("服务按“现状”提供，我们会尽力保持可用，但不保证不中断、不丢失数据。附件大小有上限。")
            bullet("我们可以修改、暂停或停止服务，重大变化会提前告知。")
            bullet("Beam 的软件以 GPL-3.0 开源。")
        }

        section("责任限制") {
            paragraph("在法律允许的范围内，我们不对因使用或无法使用服务造成的间接损失负责。")
        }

        section("终止") {
            paragraph("你可以随时停止使用并注销账号。违反本协议的账号，我们可以停用。")
        }

        section("变更和联系") {
            linkedParagraph("本协议有变化时会更新说明并修改上面的日期；变化后继续使用即表示同意。问题可以在 [GitHub 项目主页](https://github.com/awe0io/Beam/issues) 联系我们。")
        }
    }

    // MARK: 连续文档排版零件

    // 正文都是 LocalizedStringResource：写在下面的中文原句就是 key，英文在 en.lproj（照 docs/*.md 的 English 一节）。

    private func section<Content: View>(_ heading: LocalizedStringResource, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading)
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func paragraph(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .font(.subheadline)
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func linkedParagraph(_ markdown: LocalizedStringResource) -> some View {
        Text((try? AttributedString(markdown: String(localized: markdown))) ?? AttributedString(localized: markdown))
            .font(.subheadline)
            .tint(Color.accentColor)
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func bullet(_ text: LocalizedStringResource) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "·")
                .foregroundStyle(.secondary)
            Text(text)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
    }

    private func labeledBullet(_ lead: LocalizedStringResource, _ detail: LocalizedStringResource) -> some View {
        var text = AttributedString(localized: lead)
        text.font = .subheadline.weight(.semibold)
        text.append(AttributedString(localized: detail))
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "·")
                .foregroundStyle(.secondary)
            Text(text)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
    }
}

/// 欢迎页、注册页底部弹出查看隐私政策 / 用户协议的原生 Sheet。
struct LegalDocumentSheet: View {
    let document: LegalDocument
    #if os(macOS)
    @Environment(\.dismiss) private var dismiss
    #endif

    var body: some View {
        NavigationStack {
            LegalDocumentView(document: document)
                #if os(macOS)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
                #endif
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 540)
        #endif
    }
}
