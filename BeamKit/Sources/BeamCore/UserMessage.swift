import Foundation

/// Beam 自己写的、已经是人话的错误：`userMessage` 原样显示它的 `errorDescription`。
/// App 里新加的错误类型遵守它就行，不会被兜底成“出了点问题”。
public protocol UserFacingError: LocalizedError {}

extension MatrixAccountError: LocalizedError {
    public var errorDescription: String? { message }
}

extension QRLoginError: LocalizedError {
    public var errorDescription: String? { message }
}

extension Error {
    /// 给用户看的一句话（按系统语言，中文或英文）。Beam 自己的错误已经是人话；系统和第三方的错误
    /// 不直接露出来（可能带错误码），按常见类型换成人话，其余统一兜底。
    public var userMessage: String {
        switch self {
        case let error as ChatServiceError: return error.errorDescription ?? Self.fallbackMessage
        case let error as MatrixAccountError: return error.message
        case let error as QRLoginError: return error.message
        case let error as any UserFacingError: return error.errorDescription ?? Self.fallbackMessage
        case is CancellationError: return String(localized: "已取消", bundle: .module)
        case let error as URLError:
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return String(localized: "没有网络，连上网后再试", bundle: .module)
            case .timedOut: return String(localized: "等服务器太久了，稍后再试", bundle: .module)
            case .cancelled: return String(localized: "已取消", bundle: .module)
            default: return String(localized: "连不上服务器，稍后再试", bundle: .module)
            }
        default:
            let error = self as NSError
            if error.domain == NSCocoaErrorDomain {
                switch error.code {
                case NSFileWriteOutOfSpaceError: return String(localized: "手机存储空间不够了", bundle: .module)
                case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return String(localized: "没有权限读写这个文件", bundle: .module)
                case NSFileReadNoSuchFileError, NSFileNoSuchFileError: return String(localized: "找不到这个文件了", bundle: .module)
                default: break
                }
            }
            return Self.fallbackMessage
        }
    }

    private static var fallbackMessage: String { String(localized: "出了点问题，请稍后再试", bundle: .module) }
}
