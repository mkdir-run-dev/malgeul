import CryptoKit
import Foundation

/// 치환표 폴더(~/Library/Application Support/말글/replace)와 그 안의 백업을 다룬다.
/// 폴더를 바꿔 끼울 수 있어 명령행 시험(--replace-selftest)은 임시 폴더로 돌린다.
struct ReplaceStore {
    struct Backup: Identifiable, Equatable {
        // 파일 이름에서 읽은 백업 시각
        let url: URL
        let date: Date
        // 같은 초에 만들어진 순서(이름에 -2, -3 이 붙은 것).
        let sequence: Int
        let ruleCount: Int

        var id: URL { url }

        /// '11-29 00:25:56 · 규칙 62개'
        var title: String {
            "\(ReplaceStore.titleFormatter.string(from: date)) · 규칙 \(ruleCount)개"
        }
    }

    /// 남겨 둘 백업 수.
    static let keep = 30
    static let fileName = "replace.tsv"
    private static let backupPrefix = "replace-"
    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()
    private static let titleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    let folder: URL

    /// 지금 쓰는 치환표 파일.
    var file: URL {
        folder.appendingPathComponent(Self.fileName)
    }

    var backupFolder: URL {
        folder.appendingPathComponent("backups", isDirectory: true)
    }

    /// 바뀌기 전 내용을 백업한다. 가장 최근 백업과 내용이 같으면 저장하지 않는다. 만들었으면 파일 이름을 돌려준다.
    @discardableResult
    func backup(_ content: Data, now: Date = Date()) -> String? {
        if latestContent() == content {
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
            let name = availableName(for: now)
            try content.write(to: backupFolder.appendingPathComponent(name), options: .atomic)
            prune()
            return name
        } catch {
            Log.error("치환표 백업 실패: \(error.localizedDescription)")
            return nil
        }
    }

    /// 하루 한 번 스냅샷. 그날 백업이 이미 있거나 내용이 같으면 건너뛴다. 만들었으면 true.
    func snapshotIfNeeded(_ content: Data, now: Date = Date()) -> Bool {
        if let latest = backups(limit: 1).first, Calendar.current.isDate(latest.date, inSameDayAs: now) {
            return false
        }
        return backup(content, now: now) != nil
    }

    /// 최근 것부터 최대 limit 개. 시각은 파일 이름에서, 규칙 수는 내용에서 읽는다.
    func backups(limit: Int = 10) -> [Backup] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: backupFolder, includingPropertiesForKeys: nil)) ?? []
        return urls
            .compactMap { url -> Backup? in
                guard let stamp = Self.stamp(fromName: url.lastPathComponent) else { return nil }
                let content = (try? Data(contentsOf: url)) ?? Data()
                // 백업 목록을 읽을 때는 건너뛴 줄을 로그에 남기지 않는다.
                let count = Replacer(text: String(decoding: content, as: UTF8.self), report: false).rules.count
                return Backup(url: url, date: stamp.date, sequence: stamp.sequence, ruleCount: count)
            }
            .sorted { lhs, rhs in
                if lhs.date != rhs.date {
                    return lhs.date > rhs.date
                }
                // 같은 초에 만들어진 것은 나중에 만들어진(-2, -3) 쪽이 최신이다.
                return lhs.sequence > rhs.sequence
            }
            .prefix(limit)
            .map { $0 }
    }

    /// 오래된 것부터 지워 최근 keep 개만 남긴다. 이 백업 폴더 안의 백업 파일만 지운다.
    func prune() {
        let all = backups(limit: Int.max)
        guard all.count > Self.keep else { return }
        for stale in all.dropFirst(Self.keep) {
            do {
                try FileManager.default.removeItem(at: stale.url)
            } catch {
                Log.error("치환표 백업 정리 실패(\(stale.url.lastPathComponent)): \(error.localizedDescription)")
            }
        }
    }

    /// 지금 파일 내용(current)을 먼저 백업하고(백업하려는 내용과 같거나 최근 백업과 같으면 생략)
    /// 백업 내용으로 target 을 원자적으로 덮어쓴다. 돌려주는 것은 덮어쓴 뒤의 파일 내용이다.
    @discardableResult
    func restore(_ backup: Backup, to target: URL, current: Data?, now: Date = Date()) throws -> Data {
        let content = try Data(contentsOf: backup.url)
        if let current, current != content {
            self.backup(current, now: now)
        }
        try Self.writeAtomically(content, to: target)
        return content
    }

    /// 임시 파일에 쓴 뒤 이름을 바꿔 끼운다(원자적). 읽는 쪽과 경합하지 않는다.
    static func writeAtomically(_ content: Data, to target: URL) throws {
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".replace-\(UUID().uuidString).tmp")
        try content.write(to: temporary, options: .atomic)
        guard rename(temporary.path, target.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temporary)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "치환표를 덮어쓰지 못했습니다 (errno \(code))"])
        }
    }

    static func sha1(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func latestContent() -> Data? {
        guard let latest = backups(limit: 1).first else { return nil }
        return try? Data(contentsOf: latest.url)
    }

    /// 같은 초에 두 개가 생기면 -2, -3 으로 구분한다.
    private func availableName(for date: Date) -> String {
        let stamp = Self.stampFormatter.string(from: date)
        var name = "\(Self.backupPrefix)\(stamp).tsv"
        var suffix = 2
        while FileManager.default.fileExists(atPath: backupFolder.appendingPathComponent(name).path) {
            name = "\(Self.backupPrefix)\(stamp)-\(suffix).tsv"
            suffix += 1
        }
        return name
    }

    /// 'replace-yyyyMMdd-HHmmss.tsv' 또는 'replace-yyyyMMdd-HHmmss-2.tsv' 에서 시각과 같은 초 순서를 읽는다.
    /// 백업 이름이 아니면 nil.
    private static func stamp(fromName name: String) -> (date: Date, sequence: Int)? {
        guard name.hasPrefix(backupPrefix), name.hasSuffix(".tsv") else { return nil }
        var stamp = String(name.dropFirst(backupPrefix.count).dropLast(4))
        var sequence = 1
        if stamp.count > 15 {
            guard let separator = stamp.lastIndex(of: "-"), let number = Int(stamp[stamp.index(after: separator)...]), number >= 2 else { return nil }
            sequence = number
            stamp = String(stamp[..<separator])
        }
        guard stamp.count == 15, let date = stampFormatter.date(from: stamp) else { return nil }
        return (date, sequence)
    }
}
