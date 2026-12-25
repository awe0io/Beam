import BeamCore
import SwiftUI

/// “我 → 编辑资料”：姓名（别人看到的，能重名，随时改）和账户 ID（别人找你用的，一年改一次）。
/// 改了就存，没有“保存”按钮（规范硬规则 10）：按完成、离开输入框、离开这页时存。
struct ProfileEditView: View {
    @Environment(AppModel.self) private var app
    @State private var name = ""
    /// 输入框里原来放的姓名。和它一样就是没动过：不存，别处改了就跟着换。
    @State private var original: String?
    @FocusState private var focused: Bool

    /// Matrix 对姓名长度有限制，太长服务器会拒，这里先截住。
    private static let maxNameLength = 64

    private var currentName: String {
        app.pendingName ?? app.profile.displayName ?? app.session?.userID.localpart ?? ""
    }

    var body: some View {
        MePage(String(localized: "编辑资料")) {
            MeSection {
                MeRow {
                    Text("姓名").accessibilityHidden(true)
                } trailing: {
                    TextField("姓名", text: $name)
                        .textFieldStyle(.plain)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(save)
                        // 只截用户新输入的；原来就超长的姓名不动。
                        .onChange(of: name) { _, new in
                            if new != currentName, new.count > Self.maxNameLength {
                                name = String(new.prefix(Self.maxNameLength))
                            }
                        }
                        .accessibilityIdentifier("profile-name")
                }
                .onTapGesture { focused = true }
            } footer: {
                Text("别人在聊天里看到的名字，随时能改，可以和别人重名。")
            }
            MeSection {
                NavigationLink(value: MeRoute.accountID) {
                    MeRow {
                        Text("账户 ID").foregroundStyle(Color.primary)
                    } trailing: {
                        if let session = app.session {
                            Text(app.handle(session.userID.description))
                                .foregroundStyle(.beamSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        MeChevron()
                    }
                }
                .buttonStyle(MeRowButtonStyle())
                .accessibilityIdentifier("profile-account-id")
            } footer: {
                Text(app.accountIDs.isOwnRandom
                     ? "别人用它找到你，点进你的主页才看得到。现在这个是随机给的，可以改成好记的。登录用邮箱，不用它。"
                     : "别人用它找到你，点进你的主页才看得到。登录用邮箱，不用它。")
            }
        }
        .onAppear {
            guard original == nil else { return }
            original = currentName
            name = currentName
        }
        // 资料这时才下完、在另一台设备上改了：没动过的跟着换。
        .onChange(of: currentName) { _, new in
            guard original != nil else { return }
            if name == original { name = new }
            original = new
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { save() }
        }
        .onDisappear(perform: save)
        .task { try? await app.accountIDs.refreshOwn() }
    }

    /// 空着的不存，退回原来的。
    private func save() {
        guard let original, name != original, app.session != nil else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            name = currentName
            return
        }
        guard trimmed != currentName else { return }
        Task { await app.rename(trimmed) }
    }
}

/// “编辑资料 → 账户 ID”：看现在的、什么时候能改、改成新的（一年一次，docs/ACCOUNT_ID.md）。
struct AccountIDView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Load: Equatable {
        case loading, ready, unsupported, failed(String)
    }

    private enum Check: Equatable {
        case none, checking, available, rejected(String)
        /// 没问成（断网、限流），不是这个名字不行：能原样再试。
        case failed(String)
    }

    @State private var load: Load = .loading
    @State private var input = ""
    @State private var check: Check = .none
    @State private var retries = 0
    @State private var isConfirming = false
    @State private var isWorking = false
    @State private var copied = 0
    @State private var changes = 0
    @FocusState private var focused: Bool

    /// 输入框里打的，去掉 @ 和空白、转成小写。
    private var wanted: String { Username.clean(input) }
    private var own: OwnUsername? { app.accountIDs.own }

    private struct CheckKey: Equatable {
        let name: String
        let retries: Int
    }

    private var canRetry: Bool {
        if case .failed = check { return true }
        return false
    }

    /// 下次能改的日子；现在就能改是 nil。
    private var nextChange: Date? {
        guard let date = own?.nextChange, date > .now else { return nil }
        return date
    }

    var body: some View {
        MePage(String(localized: "账户 ID")) {
            MeSection {
                if let session = app.session {
                    let handle = app.handle(session.userID.description)
                    Button {
                        Clipboard.copy(app.accountIDs.address(session.userID.description))
                        copied += 1
                    } label: {
                        MeRow {
                            Text("现在的").foregroundStyle(Color.primary)
                        } trailing: {
                            Text(copied > 0 ? String(localized: "已拷贝") : handle)
                                .foregroundStyle(copied > 0 ? StatusTone.success.color : .beamSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .buttonStyle(MeRowButtonStyle())
                    .copiedFeedback($copied)
                    .accessibilityLabel(handle)
                    .accessibilityHint("拷贝账户 ID")
                }
            } footer: {
                currentFooter
            }
            if load == .ready, nextChange == nil {
                MeSection {
                    MeFieldRow { focused = true } field: {
                        HStack(spacing: 8) {
                            TextField("新的账户 ID", text: $input)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.asciiCapable)
                                #endif
                                .focused($focused)
                                .submitLabel(.done)
                                .onSubmit { if check == .available { isConfirming = true } }
                                .disabled(isWorking)
                                .accessibilityIdentifier("account-id-new")
                            switch check {
                            case .checking:
                                WaitingDots().foregroundStyle(.beamSecondary)
                            case .available:
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(StatusTone.success.color)
                                    .accessibilityLabel("可以用")
                            case .none, .rejected, .failed:
                                EmptyView()
                            }
                        }
                    }
                } footer: {
                    switch check {
                    case .rejected(let reason), .failed(let reason):
                        Text(reason).foregroundStyle(Color.beamDanger)
                    default:
                        Text("5 到 20 位，小写字母开头，可以有数字和下划线。一年只能改一次。")
                    }
                }
                MeSubmitButton(title: canRetry ? String(localized: "重试") : String(localized: "修改"), isWorking: isWorking) {
                    if canRetry { retries += 1 } else { isConfirming = true }
                }
                    .disabled(isWorking || !(canRetry || check == .available))
                    .accessibilityIdentifier("account-id-submit")
                    .confirmationDialog("改成 @\(wanted)？", isPresented: $isConfirming, titleVisibility: .visible) {
                        Button("确认修改") { change() }
                    } message: {
                        Text("改完要到 \(Self.dateText(Self.yearFromNow)) 才能再改。原来的账户 ID 和二维码马上失效，已经加的好友和聊天不受影响。")
                    }
            }
        }
        .animation(Motion.snappy(reduceMotion), value: load)
        .animation(Motion.snappy(reduceMotion), value: check)
        .sensoryFeedback(.success, trigger: changes)
        .task { await refresh() }
        .task(id: CheckKey(name: wanted, retries: retries)) { await checkWanted() }
    }

    @ViewBuilder private var currentFooter: some View {
        switch load {
        case .loading:
            Text("正在问服务器什么时候能改…")
        case .unsupported:
            Text("别人用它找到你。这台服务器不能改账户 ID。")
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 8) {
                Text(reason).foregroundStyle(Color.beamDanger)
                Button("重试") { Task { await refresh() } }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
            }
        case .ready:
            if let nextChange {
                Text("别人用它找到你。一年只能改一次，下次能改是 \(Self.dateText(nextChange))。")
            } else {
                Text("别人用它找到你，点进你的主页才看得到。登录用邮箱，不用它。")
            }
        }
    }

    private static var yearFromNow: Date { .now.addingTimeInterval(365 * 24 * 3600) }

    private static func dateText(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day())
    }

    private func refresh() async {
        if load != .ready { load = .loading }
        do {
            load = try await app.accountIDs.refreshOwn() == nil ? .unsupported : .ready
        } catch {
            guard !Task.isCancelled else { return }
            load = .failed(error.userMessage)
        }
    }

    /// 停下来半秒再问服务器有没有人用。
    private func checkWanted() async {
        let name = wanted
        check = .none
        guard !name.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled else { return }
        guard name != own?.name else { return check = .rejected(String(localized: "和现在的一样")) }
        guard app.accountIDs.isWellFormed(name) else { return check = .rejected(Self.formatProblem(name)) }
        check = .checking
        do {
            try await app.accountIDs.check(name)
            guard !Task.isCancelled else { return }
            check = .available
        } catch {
            guard !Task.isCancelled else { return }
            check = Self.problem(error)
        }
    }

    private func change() {
        let name = wanted
        guard !isWorking, check == .available else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                do {
                    try await app.accountIDs.change(to: name)
                } catch {
                    // 可能其实改成了，只是回应丢了：问一遍现在是什么。
                    guard case .failed = Self.problem(error),
                          let now = try? await app.accountIDs.refreshOwn(), now.name == name else { throw error }
                }
                changes += 1
                copied = 0
                input = ""
            } catch {
                check = Self.problem(error)
                // 可能刚在另一台设备上改过：把“下次能改”更新出来。
                if error as? MatrixAccountError == .usernameChangedRecently { await refresh() }
            }
        }
    }

    private static func formatProblem(_ name: String) -> String {
        if name.count < Username.lengths.lowerBound { return String(localized: "至少 5 位") }
        if name.count > Username.lengths.upperBound { return String(localized: "最多 20 位") }
        if name.wholeMatch(of: /b[0-9]{7}/) != nil { return String(localized: "b 加 7 位数字留给随机给的，换一个") }
        return String(localized: "小写字母开头，后面用小写字母、数字，下划线只能夹在中间、不能连着")
    }

    /// 服务器说了不行的换一个；没问成的能原样再试。
    private static func problem(_ error: any Error) -> Check {
        switch error as? MatrixAccountError {
        case .usernameTaken, .usernameReserved, .usernameChangedRecently: .rejected(message(error))
        default: .failed(message(error))
        }
    }

    /// 登录那边说的是“用户名”（自己搭的服务器），这里要说账户 ID。
    private static func message(_ error: any Error) -> String {
        switch error as? MatrixAccountError {
        case .usernameTaken: String(localized: "这个账户 ID 已经有人用了")
        case .usernameReserved: String(localized: "这个账户 ID 不能用，换一个")
        default: error.userMessage
        }
    }
}
