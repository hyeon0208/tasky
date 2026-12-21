import AppKit

// 여러 파일이 쓰는 경로·옮기기·작은 부품. AI 작업 알림(F4)을 지울 때 Agents.swift·AgentPanel.swift에서 옮겼다(F34).

enum Paths {
    static let support: URL = {
        let dir = (ProcessInfo.processInfo.environment["TASKY_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
            .appendingPathComponent("Tasky")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    /// 옛 이름(콩깍지) 때의 폴더
    static let legacySupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Kongpod")
}

/// F34: AI 작업 알림을 지운 뒤 사용자의 도구 설정에 남은 Tasky 훅만 뺀다. 바꾸기 전에 백업하고, 다른 훅은 건드리지 않는다.
enum HookCleanup {
    enum Tool: String, CaseIterable { case claude, codex
        var file: URL {
            // TASKY_HOME: 검증할 때 실제 설정 파일 대신 임시 폴더를 쓰기 위함
            let home = ProcessInfo.processInfo.environment["TASKY_HOME"].map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.homeDirectoryForCurrentUser
            return self == .claude ? home.appendingPathComponent(".claude/settings.json") : home.appendingPathComponent(".codex/hooks.json")
        }
    }

    /// 옛 이름(Kongpod) 실행 파일을 가리키는 훅도 우리 것
    private static func isOurs(_ hook: Any) -> Bool {
        guard let c = (hook as? [String: Any])?["command"] as? String else { return false }
        return c.contains("Tasky\" --hook") || c.contains("Kongpod\" --hook")
    }

    private static func read(_ tool: Tool) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: tool.file.path) else { return [:] }
        let data = try Data(contentsOf: tool.file)
        if data.isEmpty { return [:] }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ConvertError("\(tool.file.lastPathComponent)을 읽을 수 없어요")
        }
        return obj
    }

    static func count(_ tool: Tool) -> Int {
        guard let hooks = (try? read(tool))?["hooks"] as? [String: Any] else { return 0 }
        return hooks.values.reduce(0) { n, v in
            n + ((v as? [[String: Any]]) ?? []).reduce(0) { $0 + (($1["hooks"] as? [Any]) ?? []).filter(isOurs).count }
        }
    }

    /// 우리 훅만 뺀다. 우리 훅이 없으면 파일을 건드리지 않는다.
    static func remove(_ tool: Tool) throws {
        guard count(tool) > 0 else { return }
        var root = try read(tool)
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for (event, value) in hooks {
            let groups = ((value as? [[String: Any]]) ?? []).compactMap { g -> [String: Any]? in
                var g = g
                let rest = ((g["hooks"] as? [Any]) ?? []).filter { !isOurs($0) }
                if rest.isEmpty { return nil }
                g["hooks"] = rest
                return g
            }
            hooks[event] = groups.isEmpty ? nil : groups
        }
        root["hooks"] = hooks.isEmpty ? nil : hooks

        let fm = FileManager.default
        // 설정 파일이 링크(dotfiles)면 링크는 두고 가리키는 파일을 고친다. 백업도 링크가 아니라 내용을 복사한다
        let file = tool.file.resolvingSymlinksInPath()
        let permissions = (try? fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0o600
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let backup = tool.file.appendingPathExtension("tasky-backup-\(stamp)-\(UUID().uuidString.prefix(4))")
        try fm.copyItem(at: file, to: backup)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: file, options: .atomic)
        // 원래 권한 유지 (설정 파일에 토큰 등이 있을 수 있다)
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
    }

    /// 실행할 때마다: 남은 훅이 있으면 뺀다(없으면 아무것도 안 함)
    static func run() { for t in Tool.allCases { try? remove(t) } }
}

/// 이름 바꾸기(콩깍지 Kongpod → Tasky) 뒤 처음 실행할 때 한 번: 설정·폴더·로그인 항목을 새 이름으로 옮긴다.
/// 옛 설정·폴더는 지우지 않는다(되돌리기 쉽게). 옛 훅은 HookCleanup이 뺀다.
enum RenameMigration {
    static func run() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "migratedFromKongpod") else { return }
        // 키마다 없는 것만 옮긴다(Tasky에 이미 값이 있어도 나머지는 옮겨지게)
        if let old = d.persistentDomain(forName: "Kongpod") {
            var now = d.persistentDomain(forName: "Tasky") ?? [:]
            for (k, v) in old where now[k] == nil { now[k] = v }
            d.setPersistentDomain(now, forName: "Tasky")
        }
        let fm = FileManager.default
        if ProcessInfo.processInfo.environment["TASKY_HOME"] == nil, fm.fileExists(atPath: Paths.legacySupport.path) {
            for name in (try? fm.contentsOfDirectory(atPath: Paths.legacySupport.path)) ?? [] where name != "hook.sock" {
                let to = Paths.support.appendingPathComponent(name)
                if !fm.fileExists(atPath: to.path) { try? fm.copyItem(at: Paths.legacySupport.appendingPathComponent(name), to: to) }
            }
        }
        let oldAgent = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/com.kongpod.pet.plist")
        if fm.fileExists(atPath: oldAgent.path) {
            LoginItem.set(true)
            try? fm.removeItem(at: oldAgent)
        }
        d.set(true, forKey: "migratedFromKongpod")
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

final class ClosureButton: NSButton {
    var handler: () -> Void = {}
    convenience init(_ title: String, _ handler: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        self.handler = handler
        bezelStyle = .rounded
        controlSize = .small
        target = self
        action = #selector(run)
    }
    @objc private func run() { handler() }
}
