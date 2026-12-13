import SwiftUI

/// 文件页：所有收发过的文件，按日期分组（BeamCore 的 RelativeDay），顶部筛选胶囊。
/// 现在还没有文件来源，只有空状态。
struct FilesView: View {
    var body: some View {
        ScrollView {
            EmptyState(
                title: "还没有文件",
                systemImage: "doc.on.doc",
                message: "聊天里收发的照片、视频和文档都会收在这里，在“我的设备”里发一个试试。"
            )
            .containerRelativeFrame(.vertical)
        }
        .background(Color.beamBackground)
        .navigationTitle("文件")
        .beamLargeTitle()
    }
}
