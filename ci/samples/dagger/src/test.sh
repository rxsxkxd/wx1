#!/bin/sh
echo "running tests at $(date +%s%N)"
sleep 5
mkdir -p /results
if [ -f /src/FAIL ]; then echo '{"outcome":"failed"}' > /results/report.json; echo "1 failed" >&2; exit 3; fi
echo '{"outcome":"passed"}' > /results/report.json; echo ok
