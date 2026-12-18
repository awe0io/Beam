import BeamCore
import SwiftUI

/// 推进聊天详情用的路径值（会话页顶上点头像或名字）。
struct RoomDetailsRoute: Hashable {
    let id: String
}

/// 聊天详情（会话页点顶上的头像或名字推进来，照 Luma）：大头像和名字，照片和文件、对方的完整 ID、成员、
/// 加密状态；举报、拉黑、退出会话。拉黑或退出后直接回到聊天列表（会话页也不留）。
struct RoomDetailsView: View {
    let roomID: String

    @Environment(AppModel.self) private var app
    @Environment(\.popToRoot) private var popToRoot
    @State private var details: RoomDetails?
    @State private var loadError: String?
    @State private var error: String?
    @State private var notice: String?
    @State private var isWorking = false
    @State private var isConfirmingLeave = false
    @State private var isConfirmingBlock = false
    /// 群聊成员里点了“拉黑”的那个人，等确认。
    @State private var blockingMember: RoomDetails.Member?
    @State private var isChoosingReportReason = false
    @State private var copied = false
    @State private var isInviting = false
    @State private var noticeTitle = String(localized: "已举报")
    @State private var isRenaming = false
    @State private var newName = ""
    @State private var verifyingPeer: RoomDetails.Member?

    private var summary: RoomSummary? { app.rooms.first { $0.id == roomID } }

    var body: some View {
        BeamForm {
            header
            if let details {
                content(details)
            } else if let loadError {
                Section { Text(loadError).foregroundStyle(Color.beamDanger) }
            } else {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .navigationTitle(details?.name ?? summary?.name ?? String(localized: "聊天详情"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        // 名字已经大大地写在头像下面，导航栏不再写一遍（硬规则 15）。
        .toolbar(removing: .title)
        #endif
        // 二级页面隐藏底栏，跟着转场淡入淡出（硬规则 8）。
        .hidesTabBarWithTransition()
        .disabled(isWorking)
        // 群聊右上角“+”邀请成员（硬规则 17：“添加”放导航栏右上角，不占整行）。私聊不能加人。
        .toolbar {
            if let details, !details.isDirect {
                ToolbarItem(placement: .primaryAction) {
                    Button("邀请成员", systemImage: "person.badge.plus") { isInviting = true }
                        .accessibilityIdentifier("room-invite")
                }
            }
        }
        .sheet(isPresented: $isInviting) {
            InviteMembersSheet(roomID: roomID, existing: Set(details?.members.map(\.id) ?? [])) {
                noticeTitle = String(localized: "已邀请")
                notice = String(localized: "邀请发出去了，对方接受后就会出现在成员里。")
            }
        }
        .sheet(item: $verifyingPeer, onDismiss: { Task { await load() } }) { peer in
            VerifyPeerSheet(userID: peer.id, name: peer.name)
        }
        .task { await load() }
        .topNotice(noticeTitle, message: Binding(get: { error == nil ? notice : nil }, set: { if $0 == nil { notice = nil } }), tone: .success)
        .topNotice(String(localized: "没成功"), message: $error)
    }

    /// 顶上：大头像（80pt）、名字（22pt 粗体）、下面一行小字（私聊是对方的完整账号，群是人数）。照 Luma，不放卡片。
    private var header: some View {
        Section {
            VStack(spacing: 6) {
                RoomAvatar(name: details?.name ?? summary?.name ?? "", url: summary?.avatarURL, size: 80, colorSeed: roomID)
                    .padding(.bottom, 6)
                Text(details?.name ?? summary?.name ?? "")
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                if let details {
                    Text(details.otherUser?.id ?? String(localized: "\(details.members.count) 位成员"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    @ViewBuilder private func content(_ details: RoomDetails) -> some View {
        // 这个聊天里收发过的照片、视频、文件，按日期排（#39 文件页轻量版）。
        Section {
            NavigationLink {
                MediaBrowserView(roomID: roomID)
                    .navigationTitle("照片和文件")
                    // 详情页已经藏了底栏，推进来的这页也要藏，不然底栏跟着冒出来。
                    .hidesTabBarWithTransition()
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
            } label: {
                Label("照片和文件", systemImage: "photo.on.rectangle")
            }
            .accessibilityIdentifier("room-media")
        }

        if let other = details.otherUser {
            Section {
                LabeledContent("昵称", value: other.name)
                Button {
                    Clipboard.copy(other.id)
                    copied = true
                } label: {
                    LabeledContent("账号") {
                        Text(copied ? String(localized: "已拷贝") : other.id)
                            .foregroundStyle(copied ? StatusTone.success.color : .secondary)
                            .textSelection(.enabled)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("拷贝账号")
            } footer: {
                Text("账号（@ 开头的完整 ID）别人改不了，昵称谁都能改。拿不准是不是本人，看账号。")
            }
        } else {
            // 群名：有权限（群主、管理员）才能点着改，系统输入弹窗，和“我”页改昵称一样。
            if details.canRename {
                Section {
                    Button {
                        newName = details.name
                        isRenaming = true
                    } label: {
                        LabeledContent("群名") {
                            HStack(spacing: 6) {
                                Text(details.name).foregroundStyle(.secondary)
                                Image(systemName: "pencil").foregroundStyle(.tertiary)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("修改群名")
                    .accessibilityIdentifier("room-rename")
                }
                .alert("修改群名", isPresented: $isRenaming) {
                    TextField("群名", text: $newName)
                    Button("取消", role: .cancel) {}
                    Button("保存") { rename(details) }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } message: {
                    Text("群里的人都会看到新名字。")
                }
            }
            Section {
                ForEach(details.members) { member in
                    if member.id == app.session?.userID.description {
                        LabeledContent(member.name, value: member.id)
                    } else {
                        // 点别人那一行：拷贝账号、拉黑（审核要求聊天里能拉黑，群聊没有私聊那样的详情页）。
                        Menu {
                            Button("拷贝账号", systemImage: "doc.on.doc") { Clipboard.copy(member.id) }
                            Button("拉黑 \(member.name)", systemImage: "hand.raised", role: .destructive) {
                                blockingMember = member
                            }
                        } label: {
                            LabeledContent(member.name, value: member.id)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("拷贝账号或拉黑")
                    }
                }
            } header: {
                Text("成员（\(details.members.count)）")
            } footer: {
                Text("点一个人可以拷贝账号或拉黑。")
            }
            .confirmationDialog(
                blockingMember.map { String(localized: "拉黑 \($0.name)？") } ?? "",
                isPresented: Binding(get: { blockingMember != nil }, set: { if !$0 { blockingMember = nil } }),
                titleVisibility: .visible,
                presenting: blockingMember
            ) { member in
                Button("拉黑", role: .destructive) { blockInGroup(member) }
            } message: { member in
                Text("\(member.id) 的消息和邀请都不会再收到，这个群聊还留着。以后可以在“我 → 高级 → 拉黑的人”里取消。")
            }
        }

        Section {
            Label(details.isEncrypted ? String(localized: "端到端加密") : String(localized: "没有加密"),
                  systemImage: details.isEncrypted ? "lock.fill" : "lock.open.fill")
                .foregroundStyle(details.isEncrypted ? StatusTone.success.color : StatusTone.danger.color)
            if details.isEncrypted, let other = details.otherUser {
                switch details.peerVerification {
                case .verified:
                    StatusValueRow(title: String(localized: "对方身份"), value: String(localized: "已验证"), tone: .success)
                case .violation:
                    StatusValueRow(title: String(localized: "对方身份"), value: String(localized: "身份已变化"), tone: .danger)
                    Button {
                        verifyingPeer = other
                    } label: {
                        HStack {
                            Text("重新验证对方身份")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                    }
                    .accessibilityIdentifier("room-verify-peer")
                case .unverified:
                    Button {
                        verifyingPeer = other
                    } label: {
                        HStack {
                            Text("验证对方身份")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text("未验证")
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("room-verify-peer")
                }
            }
        } footer: {
            if !details.isEncrypted {
                Text("服务器能看到这里的内容。")
            } else if let other = details.otherUser {
                Text(details.peerVerification == .verified
                     ? String(localized: "消息和文件只有你们能看到。你们已核对过表情，以后对方的加密身份要是变了会立刻提醒你。")
                     : String(localized: "消息和文件只有你们能看到。当面或语音比对一次 7 个表情，就能确认对面是 \(other.name) 本人。"))
            } else {
                Text("消息和文件只有这个聊天里的人能看到，服务器也看不到。")
            }
        }

        Section {
            Button("举报", systemImage: "flag", role: .destructive) { isChoosingReportReason = true }
                .confirmationDialog("举报的原因", isPresented: $isChoosingReportReason, titleVisibility: .visible) {
                    ForEach(ReportReason.allCases) { reason in
                        Button(reason.title) { report(details, reason: reason) }
                    }
                } message: {
                    Text("举报会发给服务器管理员。要举报某一条消息，在消息上长按。")
                }
            if let other = details.otherUser {
                Button("拉黑 \(other.name)", systemImage: "nosign", role: .destructive) { isConfirmingBlock = true }
                    .confirmationDialog("拉黑 \(other.name)？", isPresented: $isConfirmingBlock, titleVisibility: .visible) {
                        Button("拉黑并删除聊天", role: .destructive) { block(other.id) }
                    } message: {
                        Text("对方的消息和邀请都不会再收到，这个聊天也会删掉。以后可以在“我 → 高级 → 拉黑的人”里取消。")
                    }
            }
            Button(details.isDirect ? String(localized: "删除聊天") : String(localized: "退出群聊"),
                   systemImage: details.isDirect ? "trash" : "rectangle.portrait.and.arrow.right", role: .destructive) { isConfirmingLeave = true }
                .confirmationDialog(details.isDirect ? String(localized: "删除这个聊天？") : String(localized: "退出这个群聊？"),
                                    isPresented: $isConfirmingLeave, titleVisibility: .visible) {
                    Button(details.isDirect ? String(localized: "删除") : String(localized: "退出"), role: .destructive) { leave() }
                } message: {
                    Text("聊天记录会从你的设备上删掉，对方那边还在。")
                }
        }
    }

    private func load() async {
        guard let chat = app.chat else { return }
        do {
            details = try await chat.roomDetails(roomID: roomID)
        } catch {
            loadError = error.userMessage
        }
    }

    private func rename(_ details: RoomDetails) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let chat = app.chat, !name.isEmpty, name != details.name else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await chat.renameRoom(roomID: details.id, to: name)
                self.details?.name = name
                noticeTitle = String(localized: "已改名")
                notice = String(localized: "群里的人会看到新名字“\(name)”。")
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func report(_ details: RoomDetails, reason: ReportReason) {
        guard let chat = app.chat else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                if let other = details.otherUser {
                    try await chat.report(userID: other.id, reason: reason.rawValue)
                } else {
                    try await chat.report(roomID: details.id, reason: reason.rawValue)
                }
                noticeTitle = String(localized: "已举报")
                notice = String(localized: "服务器管理员会看到。需要的话也可以拉黑对方。")
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func block(_ userID: String) {
        guard let chat = app.chat else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await chat.block(userID: userID)
                // 拉黑成了、退出没成：不当全部成功（#118），留在这里说清楚，可以再点一次。
                do {
                    try await chat.leave(roomID: roomID)
                } catch {
                    self.error = String(localized: "已拉黑对方，但没能删掉这个聊天：\(error.userMessage)")
                    return
                }
                popToRoot()
            } catch {
                self.error = error.userMessage
            }
        }
    }

    /// 拉黑群里的一个人：不退群，提示一下。
    private func blockInGroup(_ member: RoomDetails.Member) {
        guard let chat = app.chat else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await chat.block(userID: member.id)
                noticeTitle = String(localized: "已拉黑")
                notice = String(localized: "\(member.name) 的消息和邀请都不会再收到了。")
            } catch {
                self.error = error.userMessage
            }
        }
    }

    private func leave() {
        guard let chat = app.chat else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await chat.leave(roomID: roomID)
                popToRoot()
            } catch {
                self.error = error.userMessage
            }
        }
    }
}
