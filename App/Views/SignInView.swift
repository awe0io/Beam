import SwiftUI

/// 分步登录（硬规则 18）：一次一项，输入时当场校验（合格了框里出现绿勾），
/// 提交没过就晃一下、给警告触感，过了给成功触感、进下一步；做完的项收成顶部的小条，点了回去改。
/// 减弱动态效果时只淡入淡出，不晃。
struct SignInView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = SignInModel()
    @FocusState private var focusedStep: SignInModel.Step?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !model.completed.isEmpty {
                        completedSteps
                            .transition(.opacity)
                    }
                    question
                        .id(model.step)
                        .transition(stepTransition)
                }
                .padding(16)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
                .animation(Motion.standard(reduceMotion), value: model.step)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.beamBackground)
            .navigationTitle("登录")
            .beamLargeTitle()
            .safeAreaInset(edge: .bottom) {
                submitButton
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .frame(maxWidth: 560)
            }
        }
        .sensoryFeedback(.success, trigger: model.confirmations)
        .sensoryFeedback(.warning, trigger: model.rejections)
        .onAppear { focusedStep = model.step }
        .onChange(of: model.step) { _, step in focusedStep = step }
        .onChange(of: model.serverText) { model.inputChanged() }
        .onChange(of: model.usernameText) { model.inputChanged() }
        .onChange(of: model.password) { model.inputChanged() }
    }

    private var stepTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .opacity)
    }

    // MARK: 做完的步骤

    private var completedSteps: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.completed) { item in
                Button {
                    model.edit(item.step)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(item.step.label)
                            .foregroundStyle(.secondary)
                        Text(item.value)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Image(systemName: "pencil")
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(Color.beamSurface, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.isSigningIn)
                .accessibilityLabel("\(item.step.label)：\(item.value)")
                .accessibilityHint("回去修改")
            }
        }
    }

    // MARK: 当前这一步

    private var question: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.step.question)
                    .font(.system(size: 24, weight: .bold))
                Text(model.step.hint)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            field
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .transition(.opacity)
            }
        }
        .animation(Motion.snappy(reduceMotion), value: model.error)
    }

    private var field: some View {
        HStack(spacing: 12) {
            input
                .focused($focusedStep, equals: model.step)
                .onSubmit(submit)
                .submitLabel(model.step == .password ? .go : .next)
                .autocorrectionDisabled()
                .modifier(FieldTraits(step: model.step))
                .disabled(model.isSigningIn)
            if model.currentInputIsValid {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityLabel("格式正确")
            }
        }
        .font(.body)
        .padding(.horizontal, 20)
        .frame(minHeight: 53)
        .background(Color.beamSurface, in: RoundedRectangle(cornerRadius: 26))
        .overlay {
            RoundedRectangle(cornerRadius: 26)
                .strokeBorder(Color.red.opacity(model.error == nil ? 0 : 1), lineWidth: 1)
        }
        .animation(Motion.snappy(reduceMotion), value: model.currentInputIsValid)
        .keyframeAnimator(initialValue: CGFloat.zero, trigger: reduceMotion ? 0 : model.rejections) { content, offset in
            content.offset(x: offset)
        } keyframes: { _ in
            KeyframeTrack {
                LinearKeyframe(-10, duration: 0.06)
                LinearKeyframe(9, duration: 0.07)
                LinearKeyframe(-6, duration: 0.07)
                LinearKeyframe(3, duration: 0.06)
                LinearKeyframe(0, duration: 0.05)
            }
        }
    }

    @ViewBuilder private var input: some View {
        switch model.step {
        case .server:
            TextField("matrix.example.com", text: $model.serverText)
                .accessibilityIdentifier("signin-server")
        case .username:
            TextField("用户名", text: $model.usernameText)
                .accessibilityIdentifier("signin-username")
        case .password:
            SecureField("密码", text: $model.password)
                .accessibilityIdentifier("signin-password")
        }
    }

    // MARK: 提交

    /// 引导流程里唯一的提交按钮，可以整宽（硬规则 19）。
    private var submitButton: some View {
        Button(action: submit) {
            ZStack {
                Text(model.step == .password ? "登录" : "继续")
                    .opacity(model.isSigningIn ? 0 : 1)
                if model.isSigningIn {
                    ProgressView()
                }
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .disabled(model.isSigningIn)
        .accessibilityIdentifier("signin-submit")
    }

    private func submit() {
        Task { await model.submit(with: app) }
    }
}

/// 各步输入框的键盘和自动填充。macOS 没有这些。
private struct FieldTraits: ViewModifier {
    let step: SignInModel.Step

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        switch step {
        case .server:
            content
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
        case .username:
            content
                .textContentType(.username)
                .textInputAutocapitalization(.never)
        case .password:
            content
                .textContentType(.password)
        }
        #else
        content
        #endif
    }
}
