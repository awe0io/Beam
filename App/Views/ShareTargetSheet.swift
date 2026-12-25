#if os(iOS)
import BeamCore
import SwiftUI
import UniformTypeIdentifiers

/// 从别的 App 分享进来的东西发给谁：最上面“我的设备”，下面是聊天。选一个，点底部“发送”。
/// 往下拉是先放着，下次回到 Beam 再问。
struct ShareTargetSheet: View {
    let share: ShareInbox.Share
    let open: (ChatRoute) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var selection: ChatRoute?
    @State private var query = ""
    /// 已经发了或说了不发：关掉时不算“先放着”。
    @State private var isHandled = false

    private var rooms: [RoomSummary] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let joined = RoomSummary.pinnedFirst(app.rooms).filter { $0.membership == .joined && !$0.isServerConsole }
        return text.isEmpty ? joined : joined.filter { $0.name.localizedStandardContains(text) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if query.isEmpty {
                        row(.myDevices, title: String(localized: "我的设备")) {
                            Image(systemName: "laptopcomputer.and.iphone")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(Color.accentColor.gradient, in: Circle())
                        }
                    }
                    ForEach(rooms) { room in
                        row(.room(id: room.id, name: room.name, isDirect: room.isDirect), title: room.name) {
                            RoomAvatar(name: room.name, url: room.avatarURL, size: 36, colorSeed: room.id)
                        }
                    }
                } header: {
                    Text(verbatim: summary)
                }
                .listRowBackground(Color.beamSurface)
            }
            .scrollContentBackground(.hidden)
            .background(Color.beamBackground)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("搜索聊天"))
            .navigationTitle("发给谁")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("不发了") {
                        isHandled = true
                        SharedItems.shared.discard(share)
                        dismiss()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: send) { OnboardingButtonLabel(title: String(localized: "发送")) }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(selection == nil)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("share-send")
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
        .onDisappear {
            if !isHandled { SharedItems.shared.postpone(share) }
        }
    }

    private func row(_ route: ChatRoute, title: String, @ViewBuilder icon: () -> some View) -> some View {
        let selected = selection == route
        return Button {
            selection = selected ? nil : route
        } label: {
            HStack(spacing: 12) {
                icon()
                Text(verbatim: title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.45))
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// “3 张照片、1 个文件”。
    private var summary: String {
        var photos = 0, videos = 0, files = 0
        for file in share.files {
            switch OutgoingFiles.kind(of: UTType(filenameExtension: file.pathExtension)) {
            case .image: photos += 1
            case .video: videos += 1
            default: files += 1
            }
        }
        return ShareText.summary(photos: photos, videos: videos, files: files, hasText: share.text != nil)
    }

    private func send() {
        guard let selection else { return }
        SharedItems.shared.send(share, to: selection.draftKey)
        isHandled = true
        dismiss()
        open(selection)
    }
}
#endif
