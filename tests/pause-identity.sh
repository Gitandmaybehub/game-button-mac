#!/bin/bash
# Test only a disposable child, never any running apps.
set -eu -o pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
{
  awk '$0 == "// MARK: App" { print source; found=1; exit }
       { source = source $0 "\n" }
       END { if (!found) exit 1 }' "$root/main.swift"
  cat <<'SWIFT'
func checkPause() -> Bool {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["60"]
    do { try child.run() } catch { return false }
    let pid = child.processIdentifier
    defer { kill(pid, SIGKILL); child.waitUntilExit() }
    guard let current = processInfo(pid),
          !pauseIfCurrent(PausedProc(pid: pid, start: current.start &+ 1)),
          processInfo(pid)?.stopped == false else { return false }
    let target = PausedProc(pid: pid, start: current.start)
    guard pauseIfCurrent(target) else { return false }
    for _ in 0..<100 where processInfo(pid)?.stopped != true { usleep(1000) }
    guard processInfo(pid)?.stopped == true, !pauseIfCurrent(target),
          resumeIfCurrent(PausedProc(pid: pid, start: current.start &+ 1)) == .gone,
          processInfo(pid)?.stopped == true, resumeIfCurrent(target) == .resumed else { return false }
    for _ in 0..<100 where processInfo(pid)?.stopped == true { usleep(1000) }
    return processInfo(pid)?.stopped == false
}
let sample = (10...13).map { PausedProc(pid: Int32($0), start: 1) }
let result = resume([PausedApp(name: "Partial", mb: 100, procs: Array(sample.prefix(2))),
                     PausedApp(name: "Gone", mb: 100, procs: [sample[2]]),
                     PausedApp(name: "Done", mb: 100, procs: [sample[3]])]) {
    $0.pid == 11 ? .retry : ($0.pid == 12 ? .gone : .resumed)
}
precondition(result.resumed == ["Done"] && result.pending.count == 1)
precondition(result.pending[0].procs.map(\.pid) == [11])
let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let file = folder.appendingPathComponent("paused.json")
precondition(saveState(result.pending, to: file))
let saved = try JSONDecoder().decode([PausedApp].self, from: Data(contentsOf: file))
precondition(saved.first?.procs.first?.pid == 11)
precondition(!saveState(result.pending, to: file.appendingPathComponent("invalid")))
precondition(saveState([], to: file) && !FileManager.default.fileExists(atPath: file.path))
try FileManager.default.removeItem(at: folder)
exit(checkPause() ? 0 : 1)
SWIFT
} | swift -swift-version 5 -
