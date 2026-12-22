#!/usr/bin/env bash
# setup.sh : downloads the Rattle compiler for Apple silicon and its standard library into toolchain/.
#
# It is not v0.1.4 of the compiler, whose programs can't use more than one framework of macOS. It was built from commit
# 25449b748 of https://github.com/xymoxy/rattle.
set -euo pipefail
cd "$(dirname "$0")"
URL="${URL:-https://github.com/xymoxy/rattled/releases/download/v1.0/rattle-toolchain-arm64-macos.tar.gz}"
SUM=77cd3da35c6de4424496c2640ffc8be06eb6fd37af82cc1681a37d13bcf72e11
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
curl -fL --progress-bar -o "$WORK/toolchain.tar.gz" "$URL"
echo "$SUM  $WORK/toolchain.tar.gz" | shasum -a 256 -c - >/dev/null
rm -rf toolchain; tar xzf "$WORK/toolchain.tar.gz"
echo "The compiler is ready. Now run ./app.sh"
