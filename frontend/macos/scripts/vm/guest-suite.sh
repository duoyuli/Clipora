#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
source scripts/vm/require-guest.sh
export PATH="/usr/local/bin:/opt/homebrew/bin:$PATH"
export CLIPORA_E2E_HELPER_BIN="$PWD/bin/pbhelper" CLIPORA_E2E_WBHELPER_BIN="$PWD/bin/wbhelper"
out="$HOME/report"
mkdir -p "$out"
failed=0
for suite in "$@"; do
  rc=0
  bash "scripts/$suite.sh" > "$out/$suite.log" 2>&1 || rc=$?
  if [[ "$rc" != 0 ]]; then failed=1; fi
  echo "$suite $rc" | tee -a "$out/status.log"
done
if [[ -d .build/evidence/native ]]; then cp -R .build/evidence/native "$out/"; fi
exit "$failed"
