#!/bin/sh
# 使い方: run.sh docker|apple   （postgres:16-alpine を先に用意しておく）
cd "$(dirname "$0")" || exit 1
out=$(mktemp -d)
for mode in pass fail hang; do
  echo "== $1 $mode"
  ../../bin/ci-run --runtime "$1" --profiles profiles --profile "pg-$mode" --source source --out "$out/$mode"
  echo "exit=$?  stdout.log: $(cat "$out/$mode/stdout.log" 2>/dev/null)"
done
rm -r "$out"
