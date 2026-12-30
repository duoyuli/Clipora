#!/bin/bash
set -eu
cd "$HOME"
source ./require-guest.sh
mkdir -p report
exec >"report/$1.log" 2>&1
trap 'echo "rc=$?"' EXIT
export CLIPORA_EVIDENCE_DIR="$HOME/report" CLIPORA_TEST_PASTEBOARD=paste.direct
case "$1" in
    focus-old|focus-new)
        echo '合成文本 · Clipora' > target.txt
        open -a TextEdit "$HOME/target.txt"
        sleep 2
        exe=pn/bin/UIRunner
        if [[ $1 == focus-old ]]; then exe=old3/UIRunner; fi
        HARNESS_MODE=focus CLIPORA_DATA_DIR="$(mktemp -d)" "$exe";;
    bench-old|bench-new)
        HARNESS_MODE=benchmark CLIPORA_DATA_DIR="$HOME/bench" "./Runner-${1#bench-}";;
    delivery)
        HARNESS_MODE=delivery CLIPORA_DATA_DIR="$HOME/keys" pn/bin/UIRunner;;
    *) exit 64;;
esac
