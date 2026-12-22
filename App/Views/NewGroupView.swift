import BeamCore
import Observation
import SwiftUI

// 新建群聊（聊天页右上角“+”→“新建群聊”）和群聊详情里的“邀请成员”。
// 优先列出已有私聊好友直接勾选，顶部搜索框既可筛选好友，也可输入非好友的用户名按服务器核对后补加；
// 主操作按钮贴在底部（键盘升起时紧挨键盘上方），打完字大拇指顺手就能点。

/// 选中的一个人。
struct PickedMember: Identifiable, Hashable {
    let user: MatrixUserID
    let name: String
    var id: String { user.description }
}

/// 勾选好友或输用户名核对，攒成名单。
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
    /// 每通过用户名加上一个加一（成功触感）。
    private(set) var additions = 0
    /// 每次勾选/取消勾选好友加一（选择触感）。
    private(set) var selections = 0

    /// 已经在群里的人（邀请成员时），不用再加。
    var existing: Set<String> = []

    func isSelected(_ user: MatrixUserID) -> Bool {
        members.contains { $0.user == user }
    }

    func toggle(_ contact: DirectContact) {
        if let index = members.firstIndex(where: { $0.user == contact.user }) {
            members.remove(at: index)
        } else {
            guard !existing.contains(contact.id) else { return }
            members.append(PickedMember(user: contact.user, name: contact.name))
        }
        error = nil
        selections += 1
    }

    func add(using app: AppModel, knownContacts: [DirectContact]) async {
        guard !isChecking, let chat = app.chat else { return }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let user = MatrixUserID.contact(fromInput: text, defaultServer: app.session?.userID.server ?? "") else {
            return reject(MatrixUserID.looksLikeEmail(text)
                ? String(localized: "填对方的用户名，不是邮箱") : MatrixAccountError.invalidUsername.message)
        }
        if user == app.session?.userID { return reject(String(localized: "这是你自己，建群时会自动带上你")) }
        if members.contains(where: { $0.user == user }) { return reject(String(localized: "已经选过了")) }
        if existing.contains(user.description) { return reject(String(localized: "已经在群里了")) }
        // 已经是已有好友：直接本地选中，不用再走一次网络查姓名。
        if let known = knownContacts.first(where: { $0.user == user }) {
            members.append(PickedMember(user: known.user, name: known.name))
            input = ""
            additions += 1
            return
        }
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
        selections += 1
    }

    private func reject(_ message: String) {
        error = message
        rejections += 1
    }
}

/// 选人主体：顶部搜索 / 输用户名框、已选成员胶囊条、已有好友勾选列表。
private struct MemberPickerBody: View {
    @Bindable var model: MemberPickerModel
    var isLocked = false

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool

    private var availableContacts: [DirectContact] {
        DirectContact.from(rooms: app.rooms).filter { !model.existing.contains($0.id) }
    }

    private var trimmedInput: String {
        model.input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredContacts: [DirectContact] {
        guard !trimmedInput.isEmpty else { return availableContacts }
        let needle = trimmedInput.lowercased()
        return availableContacts.filter {
            $0.name.lowercased().contains(needle)
                || $0.user.localpart.lowercased().contains(needle)
                || $0.id.lowercased().contains(needle)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                searchBar
                    .padding(.horizontal, 16)

                if let error = model.error {
                    Label(error, systemImage: "exclamationmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(Color.beamDanger)
                        .padding(.horizontal, 20)
                        .transition(.opacity)
                }

                if !model.members.isEmpty {
                    selectedStrip
                        .transition(.opacity)
                }

                contactsSection
                    .padding(.horizontal, 16)
            }
            .padding(.top, 12)
            .padding(.bottom, 20)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
            .animation(Motion.snappy(reduceMotion), value: model.members)
            .animation(Motion.snappy(reduceMotion), value: model.error)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.beamBackground)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("搜索好友或输入用户名", text: $model.input)
                .textFieldStyle(.plain)
                .focused($focused)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable)
                #endif
                .submitLabel(.done)
                .onSubmit(addByUsername)
                .accessibilityIdentifier("member-username")
            if model.isChecking {
                WaitingDots()
                    .foregroundStyle(.secondary)
            } else if !trimmedInput.isEmpty {
                Button("添加", action: addByUsername)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .accessibilityIdentifier("member-add")
            }
        }
        .font(.body)
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
        .background(Color.beamSurface, in: .beamCard)
        .overlay {
            RoundedRectangle.beamCard
                .strokeBorder(Color.beamDanger.opacity(model.error == nil ? 0 : 1), lineWidth: 1)
        }
        .disabled(isLocked)
        .modifier(Shake(trigger: reduceMotion ? 0 : model.rejections))
    }

    /// 横向滚动的已选成员条：贴满屏幕左右边滚，不在卡片留白处截断（DESIGN.md）。
    private var selectedStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.members) { member in
                    Button {
                        model.remove(member)
                    } label: {
                        HStack(spacing: 6) {
                            Text(member.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 8)
                        .frame(minHeight: 34)
                        .background(Color.beamSurface, in: Capsule())
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isLocked)
                    .accessibilityLabel("移除 \(member.name)")
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private var contactsSection: some View {
        if !filteredContacts.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text(trimmedInput.isEmpty ? String(localized: "好友") : String(localized: "匹配的好友"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                VStack(spacing: 0) {
                    ForEach(Array(filteredContacts.enumerated()), id: \.element.id) { index, contact in
                        if index > 0 {
                            HairlineDivider(leading: 68)
                        }
                        contactRow(contact)
                    }
                }
                .background(Color.beamSurface, in: .beamCard)
                .clipShape(.beamCard)
            }
        } else if let server = app.session?.userID.server {
            Text(availableContacts.isEmpty
                ? String(localized: "还没有聊过天的好友。在上面输入对方在 \(server) 上的用户名（别的服务器填完整 ID，比如 @amy:example.com），点“添加”即可拉人。")
                : String(localized: "没有匹配的好友。如果对方还不是好友，点上面“添加”按用户名查找。"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private func contactRow(_ contact: DirectContact) -> some View {
        let selected = model.isSelected(contact.user)
        return Button {
            model.toggle(contact)
        } label: {
            HStack(spacing: 12) {
                Avatar(name: contact.name, size: 36, colorSeed: contact.id)
                VStack(alignment: .leading, spacing: 2) {
                    Text(contact.name)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    // 完整 ID 别人改不了，姓名谁都能改：拿不准是不是本人看这个。
                    Text(contact.id)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.45))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 58)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isLocked)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func addByUsername() {
        Task {
            await model.add(using: app, knownContacts: availableContacts)
        }
    }
}

/// 新建群聊：第一步选好友（或按用户名补加），第二步填可选群名并建群；主按钮贴在底部 / 键盘上方。
struct NewGroupSheet: View {
    let onCreated: (_ roomID: String, _ name: String) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var picker = MemberPickerModel()
    @State private var isNamingGroup = false
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            MemberPickerBody(model: picker, isLocked: isWorking)
                .navigationTitle("新建群聊")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                #if os(macOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                }
                #endif
                .safeAreaInset(edge: .bottom) {
                    Button {
                        isNamingGroup = true
                    } label: {
                        OnboardingButtonLabel(
                            title: picker.members.isEmpty ? String(localized: "下一步") : String(localized: "下一步（已选 \(picker.members.count) 人）")
                        )
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(picker.members.isEmpty || picker.isChecking)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("group-next")
                }
                .navigationDestination(isPresented: $isNamingGroup) {
                    nameStep
                }
        }
        .sensoryFeedback(.selection, trigger: picker.selections)
        .sensoryFeedback(.success, trigger: picker.additions)
        .sensoryFeedback(.warning, trigger: picker.rejections)
        .topNotice(String(localized: "没建成"), message: $error)
        .interactiveDismissDisabled(isWorking)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 440, minHeight: 460)
        #endif
    }

    /// 第二步：可选群名 + 成员确认 + 底部建群按钮。
    private var nameStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("群名（可以不填）", text: $name)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .submitLabel(.done)
                        .onSubmit(create)
                        .disabled(isWorking)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 53)
                        .background(Color.beamSurface, in: .beamCard)
                        .accessibilityIdentifier("group-name")
                    Text("不填就按成员的名字显示。群里的消息和文件都端到端加密，被拉的人接受邀请后才能看到。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text("成员（\(picker.members.count)）")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                    VStack(spacing: 0) {
                        ForEach(Array(picker.members.enumerated()), id: \.element.id) { index, member in
                            if index > 0 {
                                HairlineDivider(leading: 68)
                            }
                            HStack(spacing: 12) {
                                Avatar(name: member.name, size: 36, colorSeed: member.id)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(member.name)
                                        .font(.body)
                                        .lineLimit(1)
                                    Text(member.id)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 20)
                            .frame(minHeight: 58)
                        }
                    }
                    .background(Color.beamSurface, in: .beamCard)
                    .clipShape(.beamCard)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 20)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.beamBackground)
        .navigationTitle("群名称")
        .navigationBarBackButtonHidden(isWorking)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .safeAreaInset(edge: .bottom) {
            Button(action: create) {
                OnboardingButtonLabel(title: String(localized: "建群"), isWorking: isWorking)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .disabled(isWorking || picker.members.isEmpty)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("group-create")
        }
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
                onCreated(roomID, trimmed.isEmpty ? members.map(\.name).joined(separator: String(localized: "、")) : trimmed)
            } catch {
                self.error = error.userMessage
            }
        }
    }
}

/// 群聊详情里的“邀请成员”：共用同一套好友勾选 + 用户名补加组件，按钮贴在底部。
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
            MemberPickerBody(model: picker, isLocked: isWorking)
                .navigationTitle("邀请成员")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                #if os(macOS)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                }
                #endif
                .safeAreaInset(edge: .bottom) {
                    Button(action: invite) {
                        OnboardingButtonLabel(
                            title: picker.members.isEmpty ? String(localized: "邀请") : String(localized: "邀请（\(picker.members.count) 人）"),
                            isWorking: isWorking
                        )
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(picker.members.isEmpty || picker.isChecking || isWorking)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity)
                }
        }
        .onAppear { picker.existing = existing }
        .sensoryFeedback(.selection, trigger: picker.selections)
        .sensoryFeedback(.success, trigger: picker.additions)
        .sensoryFeedback(.warning, trigger: picker.rejections)
        .topNotice(String(localized: "没邀请成"), message: $error)
        .interactiveDismissDisabled(isWorking)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 440, minHeight: 420)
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
