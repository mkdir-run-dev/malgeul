import AppKit
import CryptoKit
import Foundation

/// 파일(~/Library/Logs/말글/malgeul.log)과 stderr 둘 다에 남기는 로그.
enum Log {
    static var fileLogging = true
    private static let queue = DispatchQueue(label: "com.bagjongyeon.malgeul.log")
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/말글/malgeul.log")
    }

    static func info(_ message: String) {
        write("INFO", message)
    }

    static func error(_ message: String) {
        write("ERROR", message)
    }

    static func warn(_ message: String) {
        write("WARN", message)
    }

    /// 앱을 --timing 으로 시작했을 때만 남기는 구간 로그.
    static var timingEnabled = false

    static func timing(_ message: String) {
        guard timingEnabled else { return }
        info("[timing] \(message)")
    }

    private static func write(_ level: String, _ message: String) {
        let data = Data(("[\(formatter.string(from: Date()))] [\(level)] \(message)\n").utf8)
        // stderr 가 터미널이거나 DICTATE_VERBOSE=1 이면 stderr 에도 찍는다(명령행 표 출력을 더럽히지 않으려고 기본은 끈다).
        if isatty(STDERR_FILENO) != 0 || ProcessInfo.processInfo.environment["DICTATE_VERBOSE"] != nil {
            FileHandle.standardError.write(data)
        }
        guard fileLogging else { return }
        queue.async {
            let url = fileURL
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }
}

/// 모델과 치환 파일의 위치. 사용자가 고른 경로 → Application Support/말글 → 레거시(이전 프로토타입 폴더) 순으로 찾는다.
enum Paths {
    static let defaultModelName = "ggml-batisay-ko-turbo-q5_0.bin"

    /// ~/Library/Application Support/말글
    static var support: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/말글", isDirectory: true)
    }

    /// 모델 폴더: ~/Library/Application Support/말글/models
    static var modelFolder: URL {
        support.appendingPathComponent("models", isDirectory: true)
    }

    /// 치환표 폴더: ~/Library/Application Support/말글/replace
    static var replaceFolder: URL {
        support.appendingPathComponent("replace", isDirectory: true)
    }

    /// 정렬 복사본 폴더: ~/Library/Application Support/말글/cache
    static var cacheFolder: URL {
        support.appendingPathComponent("cache", isDirectory: true)
    }

    /// 가중치 파일 매핑에 쓰는 정렬 복사본의 경로. 모델 하나당 하나이고 이름은 모델 파일 이름과 실제 절대 경로의 해시다.
    /// 크기와 수정 시각은 복사본 머리글에 있어 whisper.cpp 가 원본과 대조하므로 다른 모델의 복사본은 쓰이지 않는다.
    /// 폴더를 만들 수 없으면 nil 이고, 그때는 모델을 일반 방식으로 올린다.
    static func alignedCopyPath(for modelPath: String) -> String? {
        let url = URL(fileURLWithPath: modelPath)
        let digest = SHA256.hash(data: Data(url.resolvingSymlinksInPath().path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        do {
            try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        } catch {
            Log.error("정렬 복사본 폴더를 만들지 못해 모델을 일반 방식으로 올린다: \(error.localizedDescription)")
            return nil
        }
        return cacheFolder.appendingPathComponent("\(url.lastPathComponent).\(digest).aligned").path
    }

    /// 치환표의 옛 위치(폴더로 옮기기 전).
    private static var oldReplaceTable: URL {
        support.appendingPathComponent("replace.tsv")
    }

    /// 개발 편의용 옛 위치. 지우지 않고 폴백으로만 쓴다.
    static var legacyModels: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("이전 프로토타입 폴더/models", isDirectory: true)
    }

    private static var legacyReplaceTable: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("이전 프로토타입 폴더/replace.tsv")
    }

    private static func exists(_ url: URL) -> Bool {
        // 심볼릭 링크는 따라가서 본다.
        FileManager.default.fileExists(atPath: url.path)
    }

    private static func ggmlModels(in folder: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls
            .filter { $0.lastPathComponent.hasPrefix("ggml-") && $0.pathExtension == "bin" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// 메뉴에 보여 줄 모델 목록. 모델 폴더의 ggml-*.bin, 거기에 하나도 없으면 레거시 폴더의 것.
    static func modelFiles() -> [URL] {
        let own = ggmlModels(in: modelFolder)
        return own.isEmpty ? ggmlModels(in: legacyModels) : own
    }

    /// 모델 경로. 메뉴에서 고른 경로 → 모델 폴더(기본 이름 우선) → 레거시 폴더 순이다.
    /// 레거시 폴더 안의 경로는 옛 기본값일 뿐이므로 고른 경로로 보지 않는다.
    static func defaultModelPath() -> String? {
        if let chosen = UserDefaults.standard.string(forKey: "modelPath"), exists(URL(fileURLWithPath: chosen)), !chosen.hasPrefix(legacyModels.path + "/") {
            return chosen
        }
        for folder in [modelFolder, legacyModels] {
            let files = ggmlModels(in: folder)
            if let found = files.first(where: { $0.lastPathComponent == defaultModelName }) ?? files.first {
                return found.path
            }
        }
        return nil
    }

    /// 치환 파일. 고른 경로(replaceTablePath 설정) → 치환표 폴더(replace/replace.tsv) 순이다.
    /// 치환표 폴더에 없으면: 옛 위치의 파일을 폴더로 옮기고 → 레거시(없으면 번들 기본값)를 복사해 두고 그것을 쓴다.
    /// 레거시 원본은 건드리지 않는다. 어느 쪽도 없으면 nil(치환 없이 동작).
    static func replaceTable() -> URL? {
        if let chosen = UserDefaults.standard.string(forKey: "replaceTablePath"), exists(URL(fileURLWithPath: chosen)) {
            return URL(fileURLWithPath: chosen)
        }
        let own = replaceFolder.appendingPathComponent(ReplaceStore.fileName)
        if exists(own) {
            return own
        }
        if exists(oldReplaceTable) {
            return moveReplaceTable(from: oldReplaceTable, to: own) ? own : oldReplaceTable
        }
        let origin = exists(legacyReplaceTable) ? legacyReplaceTable : Bundle.main.url(forResource: "replace.default", withExtension: "tsv")
        if let origin {
            do {
                // 치환표 폴더까지 만들어야 그 안으로 복사된다.
                try FileManager.default.createDirectory(at: replaceFolder, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: origin, to: own)
                Log.info("치환표 복사: \(origin.path) → \(own.path)")
                return own
            } catch {
                // 복사하는 사이 다른 호출이 먼저 복사했을 수 있다. 그 파일이 있으면 그것을 쓴다.
                if exists(own) {
                    return own
                }
                Log.error("치환표 복사 실패: \(error.localizedDescription)")
            }
        }
        // 복사하지 못했으면 레거시를 읽기만 해서 쓴다.
        return exists(legacyReplaceTable) ? legacyReplaceTable : nil
    }

    /// 옛 위치의 치환표를 치환표 폴더로 옮긴다. 복사한 뒤 내용(sha1)이 같을 때만 원본을 지운다.
    /// 옮기지 못하면 false 를 돌려주고 원본은 그대로 둔다.
    private static func moveReplaceTable(from old: URL, to new: URL) -> Bool {
        do {
            let original = try Data(contentsOf: old)
            let digest = ReplaceStore.sha1(original)
            try ReplaceStore.writeAtomically(original, to: new)
            guard ReplaceStore.sha1(try Data(contentsOf: new)) == digest else {
                try? FileManager.default.removeItem(at: new)
                Log.error("치환표 이동 실패: 폴더에 복사한 내용이 원본과 다르다")
                return false
            }
            try FileManager.default.removeItem(at: old)
            Log.info("치환표 이동: \(old.path) → \(new.path) (내용 같음, sha1 \(digest))")
            return true
        } catch {
            Log.error("치환표 이동 실패: \(error.localizedDescription)")
            return false
        }
    }

    /// 모델 폴더가 없으면 만든다.
    static func ensureModelFolder() {
        try? FileManager.default.createDirectory(at: modelFolder, withIntermediateDirectories: true)
    }

    /// 모델 폴더를 Finder 에서 연다.
    static func openModelFolder() {
        ensureModelFolder()
        NSWorkspace.shared.open(modelFolder)
    }
}

/// 녹음 단축키. 가상 키 코드는 Python 판과 같다.
enum Hotkey: String, CaseIterable, Identifiable {
    case f1 = "F1", f2 = "F2", f3 = "F3", f4 = "F4", f5 = "F5", f6 = "F6"
    case f7 = "F7", f8 = "F8", f9 = "F9", f10 = "F10", f11 = "F11", f12 = "F12"

    static let `default` = Hotkey.f2

    var id: String { rawValue }

    var keyCode: Int {
        switch self {
        case .f1: 122
        case .f2: 120
        case .f3: 99
        case .f4: 118
        case .f5: 96
        case .f6: 97
        case .f7: 98
        case .f8: 100
        case .f9: 101
        case .f10: 109
        case .f11: 103
        case .f12: 111
        }
    }
}
