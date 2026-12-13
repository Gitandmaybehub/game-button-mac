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
    return processInfo(pid)?.stopped == true && !pauseIfCurrent(target)
}
exit(checkPause() ? 0 : 1)
SWIFT
} | swift -swift-version 5 -
