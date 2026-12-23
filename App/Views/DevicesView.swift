import BeamCore
import SwiftUI

/// “我 → 已登录的设备”（docs/M2.md §2.2）：这个账号登录着的手机和电脑。
/// - 本机在最上面，带验证状态（没验证点一下去验证）；FFI 查不到别的设备的验证状态，其他设备不显示。
/// - 点别的设备让它退出：服务器要确认是本人，要密码就弹 Sheet 输密码，不收密码就到账号管理网页上移除。
struct DevicesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var devices: [AccountDevice]?
    @State private var loadError: String?
    @State private var confirming: AccountDevice?
    @State private var renaming: AccountDevice?
    @State private var renamedText = ""
    @State private var isSavingName = false
    @State private var askingPassword: AccountDevice?
    @State private var removingID: String?
    @State private var error: String?
    @State private var isVerifying = false
    /// 每次读列表、删设备都加一：晚回来的旧列表（比如删之前发出的刷新）不再盖掉新的。
    @State private var loadGeneration = 0

    var body: some View {
        BeamForm {
            if let devices {
                list(devices)
            } else if let loadError {
                failed(loadError)
            } else {
                loading
            }
        }
        .formStyle(.grouped)
        .navigationTitle("已登录的设备")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .hidesTabBarWithTransition()
        .task { await load(explicit: false) }
        // 从浏览器的账号管理页回来：那边可能刚移除了设备。
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load(explicit: false) } }
        }
        .confirmationDialog(
            confirming.map(name(of:)) ?? "",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible,
            presenting: confirming
        ) { device in
            Button("修改设备名") { startRenaming(device) }
            Button("让它退出登录", role: .destructive) { remove(device) }
        } message: { _ in
            Text("退出后那台设备上的 Beam 不能再收发消息。看到不认识的设备或陌生 IP，让它退出后最好再改一下密码。")
        }
        .alert(
            String(localized: "修改设备名"),
            isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
            presenting: renaming
        ) { device in
            TextField("设备名", text: $renamedText)
                .onChange(of: renamedText) { _, new in
                    if new.count > Self.maxNameLength {
                        renamedText = String(new.prefix(Self.maxNameLength))
                    }
                }
            Button("取消", role: .cancel) {}
            Button("保存") { saveDeviceName(device) }
                .disabled(renamedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { _ in
            Text("方便在设备列表和互传里认出是哪一台。")
        }
        .sheet(item: $askingPassword) { device in
            RemoveDevicePasswordSheet(device: device, name: name(of: device)) { removed(device.id) }
        }
        .sheet(isPresented: $isVerifying) {
            VerifyDeviceSheet()
        }
        .topNotice(String(localized: "没成功"), message: $error)
    }

    // MARK: 各个状态

    private var loading: some View {
        Section {
            SkeletonRows(count: 3)
                .padding(.vertical, 6)
        }
    }

    @ViewBuilder private func failed(_ message: String) -> some View {
        Section {
            StatusCard(tone: .danger, title: String(localized: "没读到设备列表"), detail: message)
        }
        Section {
            Button("重试") {
                loadError = nil
                Task { await load(explicit: true) }
            }
        }
    }

    @ViewBuilder private func list(_ devices: [AccountDevice]) -> some View {
        let currentID = app.session?.deviceID
        let others = devices.filter { $0.id != currentID }
        Section {
            thisDevice(devices.first { $0.id == currentID })
        } header: {
            Text("这台设备")
        } footer: {
            // 别的设备发来验证请求时会写对方的设备 ID，在这里对得上是哪一台（同名设备也分得清）。
            if let currentID {
                Text("设备 ID：\(currentID)")
                    .textSelection(.enabled)
            }
        }
        Section {
            if others.isEmpty {
                Text("只有这台设备登录着你的账号。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(others) { device in
                    Button { confirming = device } label: { row(device) }
                        .buttonStyle(.plain)
                        .disabled(removingID != nil || isSavingName)
                        .contextMenu {
                            Button("修改设备名", systemImage: "pencil") { startRenaming(device) }
                            Button("让它退出登录", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                                remove(device)
                            }
                        }
                        .accessibilityHint("修改设备名或让这台设备退出登录")
                }
            }
        } header: {
            Text("其他设备")
        } footer: {
            if !others.isEmpty {
                Text("点一台设备可以改名或让它退出登录。看到不认识的设备或陌生 IP，马上让它退出。")
            }
        }
    }

    private static let maxNameLength = 64

    /// 本机：名字（点了可改名）+ 最后活跃 IP + 验证状态（没验证时点验证状态那一行去验证）。
    @ViewBuilder private func thisDevice(_ device: AccountDevice?) -> some View {
        let currentID = app.session?.deviceID ?? ""
        let target = device ?? AccountDevice(id: currentID, name: nil)
        let title = device.map(name(of:)) ?? (currentID.isEmpty ? String(localized: "这台设备") : currentID)
        Button {
            guard !currentID.isEmpty else { return }
            startRenaming(target)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: target.systemImage)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    if let ip = target.lastSeenIP, !ip.isEmpty {
                        Text("IP \(ip)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "pencil")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(currentID.isEmpty || isSavingName)
        .accessibilityHint("修改这台设备的名字")
        .accessibilityIdentifier("this-device-rename")

        if app.deviceVerification == .unverified {
            Button { isVerifying = true } label: {
                HStack {
                    Text("验证状态")
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text("未验证")
                        .foregroundStyle(Color.accentColor)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            StatusValueRow(
                title: String(localized: "验证状态"),
                value: app.deviceVerification == .verified ? String(localized: "已验证") : String(localized: "正在检查…"),
                tone: app.deviceVerification == .verified ? .success : .neutral
            )
        }
    }

    /// 列表里的名字：重名的带上设备 ID（#39）。
    private func name(of device: AccountDevice) -> String {
        AccountDevice.distinctNames(devices ?? [device])[device.id] ?? device.displayName
    }

    private func row(_ device: AccountDevice) -> some View {
        HStack(spacing: 12) {
            Image(systemName: device.systemImage)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name(of: device))
                    .foregroundStyle(.primary)
                Text(device.activityText())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            if removingID == device.id {
                WaitingDots()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    // MARK: 动作

    /// - Parameter explicit: 用户自己点的重试：失败要说。自动刷新失败就保留旧列表不打扰。
    private func load(explicit: Bool) async {
        loadGeneration += 1
        let generation = loadGeneration
        do {
            let fresh = try await app.devices()
            guard generation == loadGeneration else { return }
            withAnimation(Motion.standard(reduceMotion)) { devices = fresh }
            loadError = nil
        } catch is CancellationError {
        } catch {
            guard generation == loadGeneration else { return }
            let message = (error as? MatrixAccountError)?.message ?? String(localized: "稍后再试")
            if devices == nil {
                loadError = message
            } else if explicit {
                self.error = message
            }
        }
    }

    private func startRenaming(_ device: AccountDevice) {
        renamedText = device.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        renaming = device
    }

    private func saveDeviceName(_ device: AccountDevice) {
        let trimmed = renamedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != device.name else { return }
        isSavingName = true
        // 名字先换上，没改成再换回去。
        let listed = setName(trimmed, of: device.id)
        Task {
            defer { isSavingName = false }
            do {
                try await app.renameDevice(device.id, to: trimmed)
                // 改的时候刷新过列表（读到的还是旧名字）：再换一次。
                if !listed || !setName(trimmed, of: device.id) { await load(explicit: false) }
            } catch let failure as MatrixAccountError {
                setName(device.name, of: device.id)
                error = failure.message
            } catch {
                setName(device.name, of: device.id)
                self.error = String(localized: "没改成设备名，稍后再试")
            }
        }
    }

    /// - Returns: 列表里有这台设备。
    @discardableResult private func setName(_ name: String?, of deviceID: String) -> Bool {
        guard let index = devices?.firstIndex(where: { $0.id == deviceID }) else { return false }
        devices?[index].name = name
        return true
    }

    private func remove(_ device: AccountDevice) {
        removingID = device.id
        Task {
            defer { removingID = nil }
            do {
                try await app.removeDevice(device.id)
                removed(device.id)
            } catch DeviceRemovalError.needsPassword {
                askingPassword = device
            } catch DeviceRemovalError.needsBrowser {
                if let url = await app.deviceRemovalURL(device.id) {
                    openURL(url)
                } else {
                    error = String(localized: "这个服务器要在网页上确认，但没给出地址。到服务器的账号管理页面移除这台设备。")
                }
            } catch let failure as MatrixAccountError {
                error = failure.message
            } catch {
                self.error = String(localized: "没能让它退出，稍后再试")
            }
        }
    }

    private func removed(_ id: String) {
        // 删之前发出去的刷新作废，再按服务器现在的样子读一次。
        loadGeneration += 1
        withAnimation(Motion.standard(reduceMotion)) { devices?.removeAll { $0.id == id } }
        Task { await load(explicit: false) }
    }
}

/// 让别的设备退出前，服务器要输登录密码确认是本人。
private struct RemoveDevicePasswordSheet: View {
    let device: AccountDevice
    /// 列表里的名字（重名的带设备 ID）。
    let name: String
    let onRemoved: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var isWorking = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            BeamForm {
                Section {
                    LabeledContent("设备", value: name)
                    SecureField("登录密码", text: $password)
                        .textContentType(.password)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(submit)
                        .onChange(of: password) { error = nil }
                        .accessibilityIdentifier("remove-device-password")
                } footer: {
                    if let error {
                        Text(error).foregroundStyle(Color.beamDanger)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("服务器要确认是你本人在操作。")
                            if app.appleLinked == true { Text(AppleSignIn.passwordHint) }
                        }
                    }
                }
                Section {
                    Button(action: submit) {
                        OnboardingButtonLabel(title: String(localized: "让它退出登录"), isWorking: isWorking)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .tint(Color.beamDanger)
                    .disabled(isWorking || password.isEmpty)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .formStyle(.grouped)
            .navigationTitle("输入密码")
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
        }
        .onAppear { focused = true }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 400, minHeight: 260)
        #endif
        .interactiveDismissDisabled(isWorking)
    }

    private func submit() {
        guard !isWorking, !password.isEmpty else { return }
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await app.removeDevice(device.id, password: password)
                onRemoved()
                dismiss()
            } catch MatrixAccountError.wrongCredentials {
                error = String(localized: "密码不对，再试一次")
            } catch let failure as MatrixAccountError {
                error = failure.message
            } catch {
                self.error = String(localized: "没能让它退出，稍后再试")
            }
        }
    }
}
