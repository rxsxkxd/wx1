#!/bin/sh
# 模擬テスト。PostgreSQL に書き込んで読み直し、RSpec の JSON と同じ形のレポートを書く。
# 引数: pass = 成功、fail = 1 件失敗、hang = 終わらない
set -eu
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -c "CREATE TABLE items (name text); INSERT INTO items VALUES ('apple');"
got=$(psql "$DATABASE_URL" -At -c "SELECT name FROM items")
echo "read from db: $got"
[ "$got" = "apple" ]
case "$1" in
  pass) failures=0 ;;
  fail) failures=1 ;;
  hang) sleep 600 ;;
esac
echo "{\"summary\": {\"example_count\": 2, \"failure_count\": $failures}}" > /results/report.json
exit "$failures"
