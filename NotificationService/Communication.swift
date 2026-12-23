import BeamCore
import Intents
import UIKit
import UserNotifications

/// 通信通知（docs/APPLE_SERVICES.md 第 1 项）：把发信人的头像和名字交给系统，通知上显示头像，专注模式能按人放行。
///
/// 不捐赠（`INInteraction.donate`）：捐了会留在系统的建议里，退出登录后从另一个进程清不清得掉没法保证。
/// 意图里不放正文。
enum Communication {
    /// 系统不认（没签上能力、意图不合规）就用原来的文字通知。
    static func content(
        _ content: UNNotificationContent, sender: NotificationSender, roomID: String
    ) -> UNNotificationContent {
        let picture = sender.avatar
            // 首字圆的颜色按聊天 ID 定，和聊天列表里那个聊天一样。
            ?? LetterAvatar.png(name: sender.groupName ?? sender.name, seed: roomID)
        let image = picture.map { INImage(imageData: $0) }
        let person = INPerson(
            personHandle: INPersonHandle(value: sender.userID, type: .unknown),
            nameComponents: nil,
            displayName: sender.name,
            image: sender.groupName == nil ? image : nil,
            contactIdentifier: nil,
            customIdentifier: sender.userID)
        let intent = INSendMessageIntent(
            recipients: sender.groupName == nil ? nil : [person],
            outgoingMessageType: .outgoingMessageText,
            content: nil,
            speakableGroupName: sender.groupName.map { INSpeakableString(spokenPhrase: $0) },
            conversationIdentifier: roomID,
            serviceName: nil,
            sender: person,
            attachments: nil)
        if sender.groupName != nil, let image {
            intent.setImage(image, forParameterNamed: \.speakableGroupName)
        }
        return (try? content.updating(from: intent)) ?? content
    }
}

/// 没有头像时的首字圆，样子和 App 里的 `Avatar`（App/Views/Components.swift）一致；系统会裁成圆形，这里画满方块。
private enum LetterAvatar {
    private static let palette: [UIColor] = [
        .systemBlue, .systemIndigo, .systemPurple, .systemPink, .systemOrange, .systemGreen, .systemTeal,
    ]

    static func png(name: String, seed: String) -> Data? {
        let side: CGFloat = 192
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let base = UIFont.systemFont(ofSize: side * 0.42, weight: .semibold)
        let font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 0) } ?? base
        let letter = NSAttributedString(
            string: AvatarSeed.initial(of: name), attributes: [.font: font, .foregroundColor: UIColor.white])
        return UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { context in
            palette[AvatarSeed.colorIndex(for: seed)].setFill()
            context.fill(bounds)
            let size = letter.size()
            letter.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2))
        }
    }
}
