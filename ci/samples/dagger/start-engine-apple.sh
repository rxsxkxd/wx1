#!/bin/sh
# Apple Container の上で Dagger Engine を起動する（Dagger 0.21.12 / Apple Container 1.7.1 で動いた設定）。
# 起動後の接続先: export _EXPERIMENTAL_DAGGER_RUNNER_HOST=container+apple://dagger-engine-manual
set -eu
container system start --disable-kernel-install
container run --name dagger-engine-manual -d --cap-add ALL --read-only-path NONE \
  --cpus 4 --memory 4G registry.dagger.io/engine:v0.21.12 --debug
