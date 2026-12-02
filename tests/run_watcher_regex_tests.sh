#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
swiftc "$root/src/ApolloWatcherRegex.swift" "$root/tests/watcher_regex_tests.swift" -o "$build/test"
"$build/test"
