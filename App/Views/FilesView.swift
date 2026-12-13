import SwiftUI

/// 文件页：所有收发过的文件，按日期分组（BeamCore 的 RelativeDay），顶部筛选胶囊。
/// 文件库还没做（排在后面的里程碑），先如实说明，不假装“还没有文件”。
struct FilesView: View {
    var body: some View {
        ScrollView {
            EmptyState(
                title: "文件库还在做",
                systemImage: "doc.on.doc",
                message: "以后聊天里收发的照片、视频和文档会按日期收在这里。现在请到对应的聊天里查看。"
            )
            .containerRelativeFrame(.vertical)
        }
        .background(Color.beamBackground)
        .navigationTitle("文件")
        .beamLargeTitle()
    }
}
