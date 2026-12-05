import SwiftUI

struct SettingsServerEntryRow: View {
    let settings: SettingsStore
    let api: any APIClient
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let defaultEndpoint = (api as? any BackendHealthChecking)?.defaultBackendEndpoint
            ?? BackendURLConfig.fallbackEndpoint
        let effective = BackendURLConfig.resolveEffectiveEndpoint(
            customURLString: settings.settings.backendBaseURL,
            defaultEndpoint: defaultEndpoint
        )
        HStack(spacing: 10) {
            SettingsRowBadge(
                systemName: "server.rack",
                color: HomeSurfaceTheme.accentColor(for: colorScheme)
            )
            Text("服务器地址")
            Spacer()
            Text(BackendURLConfig.settingsRowSummary(effective: effective))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

private enum HealthProbeState: Equatable {
    case idle
    case probing(URL)
    case succeeded(baseURL: URL, report: BackendHealthReport)
    case failed(baseURL: URL, diagnostic: BackendHealthFailureDiagnostic)

    var isProbing: Bool {
        if case .probing = self { return true }
        return false
    }
}

public struct SettingsServerView: View {
    private let settings: SettingsStore
    private let healthChecker: (any BackendHealthChecking)?
    private let onClose: (() -> Void)?

    @State private var urlInput = ""
    @State private var didInitialize = false
    @State private var isSubmitting = false
    @State private var actionErrorMessage = ""
    @State private var probeState: HealthProbeState = .idle
    @State private var healthCheckTask: Task<Void, Never>?
    @State private var toast = ToastState()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    public init(
        settings: SettingsStore,
        healthChecker: (any BackendHealthChecking)?,
        onClose: (() -> Void)? = nil
    ) {
        self.settings = settings
        self.healthChecker = healthChecker
        self.onClose = onClose
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                statusCard
                editorCard
                if probeState != .idle {
                    healthResultCard
                }
                helpCard
            }
            .padding(16)
        }
        .background(HomeSurfaceTheme.canvasBackground(for: colorScheme).ignoresSafeArea())
        .navigationTitle("服务器地址")
        #if canImport(UIKit)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") {
                    if let onClose { onClose() } else { dismiss() }
                }
            }
        }
        .toastOverlay(toast.message)
        .onAppear { initializeInputIfNeeded() }
        .onDisappear { healthCheckTask?.cancel() }
    }
}

private extension SettingsServerView {
    var defaultEndpoint: BackendResolvedEndpoint {
        healthChecker?.defaultBackendEndpoint ?? BackendURLConfig.fallbackEndpoint
    }

    var effectiveEndpoint: BackendResolvedEndpoint {
        BackendURLConfig.resolveEffectiveEndpoint(
            customURLString: settings.settings.backendBaseURL,
            defaultEndpoint: defaultEndpoint
        )
    }

    var validation: BackendURLValidation {
        BackendURLConfig.validate(urlInput)
    }

    var validatedDraftURL: URL? {
        if case .valid(let url, _) = validation { return url }
        return nil
    }

    var securityHint: BackendURLSecurityHint {
        if case .valid(_, let hint) = validation { return hint }
        return .none
    }

    var probeTargetURL: URL? {
        if urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return effectiveEndpoint.url
        }
        return validatedDraftURL
    }

    var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("当前生效服务器")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer()
                sourceBadge(for: effectiveEndpoint.source)
            }

            Text(effectiveEndpoint.url.absoluteString)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                .textSelection(.enabled)

            Text("保存后立即生效，无需重启 App")
                .font(.system(size: 12))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            HomeSurfaceTheme.cardBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
        )
    }

    var editorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("配置地址")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))

            TextField("例如 https://fnos.tail9dc815.ts.net", text: $urlInput)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled(true)
                #if canImport(UIKit)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .textContentType(.URL)
                #endif
                .onChange(of: urlInput) { _, _ in
                    actionErrorMessage = ""
                    healthCheckTask?.cancel()
                    healthCheckTask = nil
                    probeState = .idle
                }

            validationNoticeView
            actionButtons
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            HomeSurfaceTheme.cardBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
        )
    }

    @ViewBuilder
    var validationNoticeView: some View {
        if case .invalid(let error) = validation,
           let message = BackendURLConfig.validationErrorMessage(error) {
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
        } else if let hintMessage = BackendURLConfig.securityHintMessage(securityHint) {
            Text(hintMessage)
                .font(.system(size: 12))
                .foregroundStyle(HomeSurfaceTheme.warningColor(for: colorScheme))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    HomeSurfaceTheme.warningSoftBackground(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
        }

        if !actionErrorMessage.isEmpty {
            Text(actionErrorMessage)
                .font(.system(size: 12))
                .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
        }
    }

    var actionButtons: some View {
        VStack(spacing: 8) {
            Button {
                runHealthCheck()
            } label: {
                HStack(spacing: 8) {
                    if probeState.isProbing {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(probeState.isProbing ? "测试中…" : "测试连接")
                        .font(.system(size: 14, weight: .bold))
                }
                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(
                    HomeSurfaceTheme.mutedBackground(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(probeTargetURL == nil || probeState.isProbing || isSubmitting)

            Button {
                saveAddress()
            } label: {
                Text("保存地址")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        HomeSurfaceTheme.accentGradient(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(validatedDraftURL == nil || isSubmitting)

            Button(role: .destructive) {
                restoreDefault()
            } label: {
                Text("恢复默认")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        HomeSurfaceTheme.profitSoftBackground(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(settings.settings.backendBaseURL == nil || isSubmitting)
        }
    }

    @ViewBuilder
    var healthResultCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch probeState {
            case .idle:
                EmptyView()
            case .probing(let target):
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在探测 \(target.absoluteString)…")
                        .font(.system(size: 13))
                        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                }
            case .succeeded(let target, let report):
                HStack {
                    Text("连接成功")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.healthyGreen)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            HomeSurfaceTheme.healthyGreen.opacity(0.14),
                            in: Capsule()
                        )
                    Spacer()
                }
                Text(BackendHealthDiagnostics.successSummary(for: report))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Text(report.checkedURL.absoluteString)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                if target != effectiveEndpoint.url {
                    Text("当前测试的是尚未保存的输入地址，请点击保存生效")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(HomeSurfaceTheme.warningColor(for: colorScheme))
                }
            case .failed(let target, let diagnostic):
                Text("连接失败")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        HomeSurfaceTheme.profitSoftBackground(for: colorScheme),
                        in: Capsule()
                    )
                Text(diagnostic.reason)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Text(diagnostic.hint)
                    .font(.system(size: 12))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                Text(target.absoluteString)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(HomeSurfaceTheme.tertiaryText(for: colorScheme))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            HomeSurfaceTheme.cardBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
        )
    }

    var helpCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("• 推荐在飞牛 NAS 开启 Tailscale Serve 后填入 https:// 域名（如 https://fnos.tail9dc815.ts.net）。")
            Text("• 点击「恢复默认」将清空自定义配置，回落到调试环境变量或默认占位地址。")
            Text("• 服务器地址仅保存在本机数据库，不会影响历史训练记录与资金统计。")
        }
        .font(.system(size: 12))
        .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            HomeSurfaceTheme.mutedBackground(for: colorScheme).opacity(0.65),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    func sourceBadge(for source: BackendBaseURLSource) -> some View {
        let style: (fg: Color, bg: Color) = switch source {
        case .custom:
            (HomeSurfaceTheme.accentColor(for: colorScheme), HomeSurfaceTheme.accentSoftBackground(for: colorScheme))
        case .debugEnvironment:
            (HomeSurfaceTheme.warningColor(for: colorScheme), HomeSurfaceTheme.warningSoftBackground(for: colorScheme))
        case .fallback:
            (HomeSurfaceTheme.secondaryText(for: colorScheme), HomeSurfaceTheme.mutedBackground(for: colorScheme))
        }
        return Text(BackendURLConfig.sourceBadgeText(source))
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(style.fg)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(style.bg, in: Capsule())
    }

    func initializeInputIfNeeded() {
        guard !didInitialize else { return }
        didInitialize = true
        if let custom = settings.settings.backendBaseURL {
            urlInput = custom
        } else if defaultEndpoint.source != .fallback {
            urlInput = defaultEndpoint.url.absoluteString
        }
    }

    func runHealthCheck() {
        guard let target = probeTargetURL else { return }
        guard let checker = healthChecker else {
            let diagnostic = BackendHealthDiagnostics.describeFailure(
                .internalError(module: "P1", detail: "health_checker_missing")
            )
            probeState = .failed(baseURL: target, diagnostic: diagnostic)
            return
        }
        healthCheckTask?.cancel()
        probeState = .probing(target)
        healthCheckTask = Task {
            do {
                let report = try await checker.checkHealth(at: target)
                guard !Task.isCancelled else { return }
                probeState = .succeeded(baseURL: target, report: report)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let appError = (error as? AppError) ?? .internalError(module: "P1", detail: "unexpected_error")
                probeState = .failed(baseURL: target, diagnostic: BackendHealthDiagnostics.describeFailure(appError))
            }
        }
    }

    func saveAddress() {
        guard let normalized = validatedDraftURL else { return }
        isSubmitting = true
        actionErrorMessage = ""
        Task {
            defer { isSubmitting = false }
            do {
                try await settings.update { $0.backendBaseURL = normalized.absoluteString }
                urlInput = normalized.absoluteString
                presentToast("已保存服务器地址，立即生效")
            } catch {
                let message = (error as? AppError)?.userMessage ?? "保存失败，请先恢复本地设置"
                actionErrorMessage = message
                presentToast(message)
            }
        }
    }

    func restoreDefault() {
        isSubmitting = true
        actionErrorMessage = ""
        Task {
            defer { isSubmitting = false }
            do {
                try await settings.update { $0.backendBaseURL = nil }
                urlInput = defaultEndpoint.source == .fallback ? "" : defaultEndpoint.url.absoluteString
                presentToast("已恢复默认服务器地址")
            } catch {
                let message = (error as? AppError)?.userMessage ?? "恢复失败，请先恢复本地设置"
                actionErrorMessage = message
                presentToast(message)
            }
        }
    }

    func presentToast(_ message: String) {
        let token = toast.present(message)
        Task {
            try? await Task.sleep(for: .seconds(2))
            toast.expire(token: token)
        }
    }
}
