#!/bin/bash
set -eu -o pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
{
  awk '$0 == "// MARK: App" { print source; found=1; exit }
       { source = source $0 "\n" }
       END { if (!found) exit 1 }' "$root/main.swift"
  cat <<'SWIFT'
precondition(isAppleApp("com.apple.dt.Xcode"))
precondition(!isAppleApp("com.applepie.Editor") && !isAppleApp(nil))
let kids: [pid_t: [pid_t]] = [10: [11, 12], 11: [13], 12: [14]]
let gamePaths: [pid_t: String] = [12: "/Games/SteamApps/common/Example/player"]
let nonGames = pauseTree(root: 10, kids: kids) { isGame(nil, path: gamePaths[$0] ?? "") }
precondition(nonGames == [10, 11, 13])
let selected = pauseTree(root: 10, kids: kids) { $0 == 11 }
precondition(selected == [10, 12, 14])
precondition(pauseTree(root: 10, kids: kids) { $0 == 10 }.isEmpty)
SWIFT
} | swift -swift-version 5 -
