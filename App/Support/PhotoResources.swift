import Foundation
import Photos
import Synchronization

/// 从相册读原文件，能取消。自己画的相册网格（`PhotoOriginals`）和系统选择器的实况照片（`LivePhotos`）共用。
enum PhotoResources {
    /// 把原文件一段一段写到 `destination`（iCloud 上的边下边写，不整个放进内存）。
    /// 用 `requestData` 而不是 `writeData`：后者没有取消口，点了“不发了”还会把几百 MB 的视频从 iCloud 下完（#118）。
    /// 所在的任务被取消时调 `cancelDataRequest`，抛 `CancellationError`。
    static func stream(_ resource: PHAssetResource, to destination: URL) async throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        nonisolated(unsafe) let manager = PHAssetResourceManager.default()
        let state = DataRequestState()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let id = manager.requestData(for: resource, options: options) { data in
                    do {
                        try handle.write(contentsOf: data)
                    } catch {
                        // 写不进去（空间不够）：停下来，结束时报这个错，不报“取消了”。
                        let id = state.mutex.withLock { current -> PHAssetResourceDataRequestID? in
                            if current.writeError == nil { current.writeError = error }
                            return current.id
                        }
                        if let id { manager.cancelDataRequest(id) }
                    }
                } completionHandler: { error in
                    let (cancelled, writeError) = state.mutex.withLock { ($0.cancelled, $0.writeError) }
                    if let writeError {
                        continuation.resume(throwing: writeError)
                    } else if cancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
                // 发请求之前任务已经被取消了：onCancel 那时还没有编号可取消，这里补上。
                let cancelNow = state.mutex.withLock { current -> Bool in
                    current.id = id
                    return current.cancelled
                }
                if cancelNow { manager.cancelDataRequest(id) }
            }
        } onCancel: {
            let id = state.mutex.withLock { current -> PHAssetResourceDataRequestID? in
                current.cancelled = true
                return current.id
            }
            if let id { manager.cancelDataRequest(id) }
        }
        try handle.synchronize()
    }
}

/// 一次 `requestData` 的请求编号、是否已取消、写文件出的错：PhotoKit 在自己的队列上回调，取消从别的线程来，用锁护着。
/// 包一层类：Mutex 不能被逃逸闭包直接捕获。
private final class DataRequestState: Sendable {
    let mutex = Mutex<(id: PHAssetResourceDataRequestID?, cancelled: Bool, writeError: (any Error)?)>(
        (id: nil, cancelled: false, writeError: nil))
}
