#!/bin/bash
set -eu -o pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
{
  sed '/^\/\/ MARK: App$/,$d' "$root/main.swift"
  cat <<'SWIFT'
let kids: [pid_t: [pid_t]] = [10: [11, 12], 11: [13], 12: [14]]
let selected = pauseTree(root: 10, kids: kids) { $0 == 11 }
precondition(selected == [10, 12, 14])
precondition(pauseTree(root: 10, kids: kids) { $0 == 10 }.isEmpty)
SWIFT
} | swift -swift-version 5 -
