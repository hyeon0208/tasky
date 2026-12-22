import AppKit
import EventKit

if CommandLine.arguments.contains("--selftest") { exit(SelfTest.run()) }

// 권한 상태 보기(앱 번들로 실행해야 정확함): open -n dist/Tasky.app --args --permissions
if CommandLine.arguments.contains("--permissions") {
    let text = """
    손쉬운 사용: \(AXIsProcessTrusted())  화면 기록: \(CGPreflightScreenCaptureAccess())  입력 모니터링: \(CGPreflightListenEventAccess())
    미리 알림: \(EKEventStore.authorizationStatus(for: .reminder).rawValue)  캘린더: \(EKEventStore.authorizationStatus(for: .event).rawValue)  (3 = 전체 허용)
    번들: \(Bundle.main.bundleIdentifier ?? "없음")  경로: \(Bundle.main.bundlePath)
    """
    try? text.write(toFile: NSTemporaryDirectory() + "tasky-permissions.txt", atomically: true, encoding: .utf8)
    print(text); exit(0)
}

// F34: AI 작업 알림을 지웠다. 지우지 못한 옛 훅이 남아도 도구가 깨지지 않게 아무것도 안 하고 끝낸다.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--hook" { exit(0) }

// 변환 확인용: Tasky --convert <작업 이름> <파일...>
if CommandLine.arguments.count > 3, CommandLine.arguments[1] == "--convert" {
    guard let op = ConvertOp(rawValue: CommandLine.arguments[2]) else { print("모르는 작업"); exit(2) }
    let urls = CommandLine.arguments.dropFirst(3).map { URL(fileURLWithPath: $0) }
    do { for url in try Converter.convert(op, urls, note: { print("NOTE:", $0) }) { print(url.path) } } catch { print("ERROR:", error.localizedDescription); exit(1) }
    exit(0)
}

RenameMigration.run()   // 옛 이름(Kongpod) 설정·폴더를 처음 한 번 옮긴다
// 고른 화면 색이 없으면 App()이 값을 쓰기 전에 한 번 정해 저장한다(쓰던 사람 = 어두운, 새 사용자 = 시스템 따라가기)
if let t = Theme.initial(saved: UserDefaults.standard.string(forKey: Theme.key),
                         usedBefore: ["pets", "petCounter"].contains { UserDefaults.standard.object(forKey: $0) != nil }) {
    UserDefaults.standard.set(t.rawValue, forKey: Theme.key)
}
HookCleanup.run()       // F34: ~/.claude·~/.codex에 남은 Tasky 훅만 뺀다(백업 후)
// .app으로 실행할 때만: 로그인 항목이 다른 실행 파일을 가리키면 이 앱으로 고친다(디버그 빌드와 번갈아 바뀌지 않게)
if Bundle.main.bundlePath.hasSuffix(".app"), LoginItem.isOn { LoginItem.set(true) }
let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // Dock 아이콘 없이 메뉴 막대에만
Theme.start()
let controller = App()
_ = Updater.controller   // F29: 자동 업데이트 시작(.app일 때만)
app.run()
