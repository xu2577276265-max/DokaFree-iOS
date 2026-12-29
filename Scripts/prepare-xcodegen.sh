#!/usr/bin/env bash
# CI only. Use the official universal binary so Intel does not spend the
# majority of a build compiling the generator and its dependencies.
set -euo pipefail
version='2.49.1'
sha256='ff0f326038509375ba0406181d6c3c395250c0a451e0a4cf4e7f918a6ee27529'
work="$(mktemp -d "${RUNNER_TEMP:?}/xcodegen.XXXXXX")"
cd "$work"
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --retry 3 --max-time 90 --output xcodegen.zip \
    "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.artifactbundle.zip"
printf '%s  xcodegen.zip\n' "$sha256" | shasum -a 256 -c -
ditto -x -k xcodegen.zip "$work"
bin="$work/xcodegen.artifactbundle/xcodegen-$version-macosx/bin"
chmod +x "$bin/xcodegen"
"$bin/xcodegen" --version
echo "$bin" >> "$GITHUB_PATH"
