import CWhisper
import Foundation

/// whisper.cpp 를 라이브러리로 직접 쓴다. 컨텍스트는 전용 직렬 큐에서만 건드린다.
final class WhisperEngine {
    enum Failure: LocalizedError {
        case loadFailed(String)
        case decodeFailed

        var errorDescription: String? {
            switch self {
            case .loadFailed(let path): "모델을 올리지 못했습니다: \(path)"
            case .decodeFailed: "whisper_full 이 실패했습니다"
            }
        }
    }

    static let version: String = String(cString: whisper_version())
    static let threadCount = 4

    /// whisper.cpp 의 로그는 경고·오류 줄만 우리 로그로 남긴다.
    private static let installLogCallback: Void = {
        whisperLogSink = { level, message in
            guard level >= GGML_LOG_LEVEL_WARN.rawValue, !message.hasSuffix("\n") else { return }
            Log.error("whisper.cpp: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        whisper_log_set(whisperLogCallback, nil)
    }()

    private let queue = DispatchQueue(label: "com.bagjongyeon.malgeul.whisper")
    private let lock = NSLock()
    private var context: OpaquePointer?
    private var path: String?

    var isLoaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return path != nil
    }

    var loadedPath: String? {
        lock.lock()
        defer { lock.unlock() }
        return path
    }

    /// 모델을 올릴 때 돌린 예열 디코드에 걸린 시간.
    private(set) var warmupSeconds: TimeInterval = 0

    /// 컨텍스트를 놓치지 않고 내려야 프로세스 종료 때 Metal 이 깨끗하게 끝난다.
    deinit {
        queue.sync {
            releaseLocked()
        }
    }

    /// 끝날 때까지 호출한 스레드에서 기다린다(명령행 모드용).
    func load(path: String) throws {
        try queue.sync {
            try loadLocked(path)
        }
    }

    func unload() {
        queue.sync {
            releaseLocked()
        }
    }

    /// 앱은 메인 스레드에서 부르므로 큐에 맡기고 끝나면 completion 을 부른다. 큐 스레드에서 불린다.
    func load(path: String, completion: @escaping (Result<Void, Error>) -> Void) {
        queue.async {
            completion(Result(catching: { try self.loadLocked(path) }))
        }
    }

    func unload(completion: @escaping () -> Void) {
        queue.async {
            self.releaseLocked()
            completion()
        }
    }

    /// 큐 안에서만 부른다. 새 모델이 다 올라온 뒤에야 예전 컨텍스트를 내린다.
    private func loadLocked(_ newPath: String) throws {
        _ = WhisperEngine.installLogCallback
        let started = Date()
        var contextParams = whisper_context_default_params()
        contextParams.use_gpu = true
        contextParams.flash_attn = true
        let alignedCopy = Paths.alignedCopyPath(for: newPath)
        guard let loaded = whisper_init_from_file_with_params_mmap(newPath, alignedCopy, contextParams) else {
            throw Failure.loadFailed(newPath)
        }
        if let old = context {
            whisper_free(old)
        }
        context = loaded
        lock.lock()
        path = newPath
        lock.unlock()
        // 가중치는 정렬 복사본의 파일 매핑으로 올라와 앱 메모리 수치에서 빠진다. 패치된 whisper.cpp 가 못 하면 일반 방식으로 올린다.
        let mapping = whisper_get_mmap_info(loaded)
        Log.info(String(format: "모델 올림: %@ (%.2f초) · 가중치 파일 매핑 %@", newPath, Date().timeIntervalSince(started), mapping.used ? "사용" : "미사용"))
        if mapping.built {
            Log.info(String(format: "정렬 복사본 생성 %.0f ms · %.1f MB · %@", mapping.build_ms, Double(mapping.bytes) / 1_048_576, alignedCopy ?? "-"))
        } else if !mapping.used {
            Log.warn("가중치를 파일 매핑으로 올리지 못해 일반 방식으로 올렸다")
        }
        // 새 실행 파일의 첫 디코드에는 한 번만 드는 비용이 있어, 짧은 무음으로 여기서 미리 치른다.
        let warmed = Date()
        _ = try? decodeLocked([Float](repeating: 0, count: 8000), context: loaded)
        warmupSeconds = Date().timeIntervalSince(warmed)
        Log.info(String(format: "첫 디코드 예열 %.2f초", warmupSeconds))
    }

    private func releaseLocked() {
        if let old = context {
            whisper_free(old)
        }
        context = nil
        lock.lock()
        path = nil
        lock.unlock()
    }

    /// 16kHz mono float32 를 받아쓴다. 파라미터는 Python 판이 쓰던 whisper-server 요청과 같다.
    func transcribe(_ samples: [Float]) throws -> String {
        try queue.sync {
            guard let context else { throw Failure.decodeFailed }
            return try decodeLocked(samples, context: context)
        }
    }

    /// 큐 안에서만 부른다.
    private func decodeLocked(_ samples: [Float], context: OpaquePointer) throws -> String {
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.print_realtime = false
        params.print_progress = false
        params.print_timestamps = false
        params.print_special = false
        params.language = korean
        params.n_threads = Int32(WhisperEngine.threadCount)
        params.max_len = 60
        params.greedy.best_of = 1
        params.beam_search.beam_size = 1

        let result = samples.withUnsafeBufferPointer { buffer in
            whisper_full(context, params, buffer.baseAddress, Int32(buffer.count))
        }
        guard result == 0 else { throw Failure.decodeFailed }

        var text = ""
        for index in 0 ..< whisper_full_n_segments(context) {
            if let segment = whisper_full_get_segment_text(context, index) {
                text += String(cString: segment)
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// 프로세스가 끝날 때까지 살아 있어야 하는 C 문자열이라 한 번만 만든다.
private let korean: UnsafePointer<CChar> = UnsafePointer(strdup("ko"))

nonisolated(unsafe) private var whisperLogSink: (@Sendable (UInt32, String) -> Void)?

private let whisperLogCallback: ggml_log_callback = { level, text, _ in
    guard let text else { return }
    whisperLogSink?(level.rawValue, String(cString: text))
}
