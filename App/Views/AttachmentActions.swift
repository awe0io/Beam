import BeamCore
import SwiftUI

/// 附件面板里点进去的几页，在面板里往右推，不另弹一层。
enum AttachmentPage: Hashable, Identifiable {
    case location, poll, formatted
    var id: Self { self }
}

/// 附件面板相册网格上面那一排：文件、位置、投票、文字格式（docs/RICH_MESSAGES.md“入口”）。
struct AttachmentActions: View {
    /// “我的设备”只有自己，没有人可投票。
    let showsPoll: Bool
    let onFiles: () -> Void
    let onPage: (AttachmentPage) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            action(String(localized: "文件"), icon: "folder", id: "attachment-files", perform: onFiles)
            action(String(localized: "位置"), icon: "location", id: "attachment-location") { onPage(.location) }
            if showsPoll {
                action(String(localized: "投票"), icon: "chart.bar", id: "attachment-poll") { onPage(.poll) }
            }
            action(String(localized: "文字格式"), icon: "bold.italic.underline", id: "attachment-format") { onPage(.formatted) }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private func action(_ title: String, icon: String, id: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(Color.primary.opacity(0.06), in: .beamMedium)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.beamSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
