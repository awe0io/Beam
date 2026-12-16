import BeamCore
import Observation
import SwiftUI

// 新建群聊（聊天页右上角“+”→“新建群聊”）和群聊详情里的“邀请成员”。
// 加人和“添加好友”一样填用户名，加的时候当场问服务器这个人在不在，在了列成一行（名字 + 完整 ID，防冒充），能删。

/// 核对过的一个人。
struct PickedMember: Identifiable, Hashable {
    let user: MatrixUserID
    let name: String
    var id: String { user.description }
}

/// 输用户名、当场核对、攒成名单。
@MainActor
@Observable
final class MemberPickerModel {
    var input = "" {
        didSet { if input != oldValue { error = nil } }
    }
    private(set) var members: [PickedMember] = []
    private(set) var isChecking = false
    private(set) var error: String?
    /// 每次没加上加一（输入框晃一下、警告触感）。
    private(set) var rejections = 0
    /// 每加上一个加一（成功触感）。
    private(set) var additions = 0

    /// 已经在群里的人（邀请成员时），不用再加。
    var existing: Set<String> = []

    func add(using app: AppModel) async {
        guard !isChecking, let chat = app.chat else { return }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let user = MatrixUserID.contact(fromInput: text, defaultServer: app.session?.userID.server ?? "") else {
            return reject(MatrixAccountError.invalidUsername.message)
        }
        if user == app.session?.userID { return reject("这是你自己，建群时会自动带上你") }
        if members.contains(where: { $0.user == user }) { return reject("已经加过了") }
        if existing.contains(user.description) { return reject("已经在群里了") }
        isChecking = true
        defer { isChecking = false }
        do {
            let name = try await chat.displayName(of: user)
            // 等服务器期间输入框又改了：这个结果照样加上（核对的是当时输的那个人），只是不清掉新输的。
            members.append(PickedMember(user: user, name: name))
            if input.trimmingCharacters(in: .whitespacesAndNewlines) == text { input = "" }
            additions += 1
        } catch {
            reject(error.userMessage)
        }
    }

    func remove(_ member: PickedMember) {
        members.removeAll { $0.id == member.id }
    }

    private func reject(_ message: String) {
        error = message
        rejections += 1
    }
}

/// 名单和输入框：放进 Form 里用（两个 Section）。
struct MemberPickerSections: View {
    @Bindable var model: MemberPickerModel
    /// 正在提交（建群、邀请）时不让改名单。
    var isLocked = false

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool

    var body: some View {
        Section {
            HStack(spacing: 8) {
                TextField("用户名", text: $model.input)
                    .focused($focused)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.asciiCapable)
                    #endif
                    .submitLabel(.done)
                    .onSubmit(add)
                    .accessibilityIdentifier("member-username")
                if model.isChecking {
                    ProgressView()
                } else {
                    Button("添加", action: add)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .disabled(model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("member-add")
                }
            }
            .disabled(isLocked)
            .modifier(Shake(trigger: reduceMotion ? 0 : model.rejections))
        } header: {
            Text("加人")
        } footer: {
            if let error = model.error {
                Text(error).foregroundStyle(.red)
            } else if let server = app.session?.userID.server {
                Text("填对方在 \(server) 上的用户名，别的服务器上的人填完整 ID（比如 @amy:example.com）。")
            }
        }
        if !model.members.isEmpty {
            Section("要拉进来的人（\(model.members.count)）") {
                ForEach(model.members) { member in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(member.name)
                            // 完整 ID 别人改不了，昵称谁都能改：拿不准是不是本人看这个。
                            Text(member.id)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        Button {
                            model.remove(member)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.red)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isLocked)
                        .accessibilityLabel("不拉 \(member.name)")
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func add() {
        Task {
            await model.add(using: app)
            focused = true
        }
    }
}

/// 新建群聊：群名（可以不填）+ 拉人，右上角“建群”。建好直接进这个群。
struct NewGroupSheet: View {
    let onCreated: (_ roomID: String, _ name: String) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var picker = MemberPickerModel()
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("群名（可以不填）", text: $name)
                        .disabled(isWorking)
                        .accessibilityIdentifier("group-name")
                } footer: {
                    Text("不填就按成员的名字显示。群里的消息和文件都端到端加密，被拉的人接受邀请后才能看到。")
                }
                MemberPickerSections(model: picker, isLocked: isWorking)
            }
            .formStyle(.grouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("新建群聊")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(macOS)
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                #endif
                ToolbarItem(placement: .confirmationAction) {
                    if isWorking {
                        ProgressView()
                    } else {
                        Button("建群", action: create)
                            .disabled(picker.members.isEmpty || picker.isChecking)
                            .accessibilityIdentifier("group-create")
                    }
                }
            }
        }
        .sensoryFeedback(.success, trigger: picker.additions)
        .sensoryFeedback(.warning, trigger: picker.rejections)
        .topNotice("没建成", message: $error)
        .interactiveDismissDisabled(isWorking)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 440, minHeight: 420)
        #endif
    }

    private func create() {
        guard let chat = app.chat, !isWorking, !picker.members.isEmpty else { return }
        isWorking = true
        let members = picker.members
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { isWorking = false }
            do {
                let roomID = try await chat.createGroup(name: trimmed.isEmpty ? nil : trimmed, members: members.map(\.user))
                dismiss()
                onCreated(roomID, trimmed.isEmpty ? members.map(\.name).joined(separator: "、") : trimmed)
            } catch {
                self.error = error.userMessage
            }
        }
    }
}

/// 群聊详情里的“邀请成员”。
struct InviteMembersSheet: View {
    let roomID: String
    /// 已经在群里的人的完整 ID。
    let existing: Set<String>
    let onInvited: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var picker = MemberPickerModel()
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                MemberPickerSections(model: picker, isLocked: isWorking)
            }
            .formStyle(.grouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("邀请成员")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(macOS)
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                #endif
                ToolbarItem(placement: .confirmationAction) {
                    if isWorking {
                        ProgressView()
                    } else {
                        Button("邀请", action: invite)
                            .disabled(picker.members.isEmpty || picker.isChecking)
                    }
                }
            }
        }
        .onAppear { picker.existing = existing }
        .sensoryFeedback(.success, trigger: picker.additions)
        .sensoryFeedback(.warning, trigger: picker.rejections)
        .topNotice("没邀请成", message: $error)
        .interactiveDismissDisabled(isWorking)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 440, minHeight: 360)
        #endif
    }

    private func invite() {
        guard let chat = app.chat, !isWorking, !picker.members.isEmpty else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await chat.invite(picker.members.map(\.user), to: roomID)
                dismiss()
                onInvited()
            } catch {
                self.error = error.userMessage
            }
        }
    }
}
