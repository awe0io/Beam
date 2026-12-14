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
    /// 给用户看的一句中文。Beam 自己的错误已经是人话；系统和第三方的错误不直接露出来
    /// （可能是英文、带错误码），按常见类型换成中文，其余统一兜底。
    public var userMessage: String {
        switch self {
        case let error as ChatServiceError: return error.errorDescription ?? Self.fallbackMessage
        case let error as MatrixAccountError: return error.message
        case let error as QRLoginError: return error.message
        case let error as any UserFacingError: return error.errorDescription ?? Self.fallbackMessage
        case is CancellationError: return "已取消"
        case let error as URLError:
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return "没有网络，连上网后再试"
            case .timedOut: return "等服务器太久了，稍后再试"
            case .cancelled: return "已取消"
            default: return "连不上服务器，稍后再试"
            }
        default:
            let error = self as NSError
            if error.domain == NSCocoaErrorDomain {
                switch error.code {
                case NSFileWriteOutOfSpaceError: return "手机存储空间不够了"
                case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return "没有权限读写这个文件"
                case NSFileReadNoSuchFileError, NSFileNoSuchFileError: return "找不到这个文件了"
                default: break
                }
            }
            return Self.fallbackMessage
        }
    }

    private static var fallbackMessage: String { "出了点问题，请稍后再试" }
}
