#!/bin/bash
# Instruqt の setup(起動)スクリプト。リポジトリを clone して start.sh を実行するだけ。
# 実際の処理はすべてリポジトリ内(start.sh と lib/env.sh)にあり、このスクリプトを変更せずに更新できる。
# 接続設定は /home/elastic/.k8s-vm-env(Instruqt が用意)から lib/env.sh が自動で読み込む。
set -Eeuo pipefail

REPO_URL="${REPO_URL:-https://github.com/legacyworld/otel-dummy.git}"
REPO_REF="${REPO_REF:-}"          # ブランチ/タグ(空なら既定ブランチ)
CLONE_DIR="/home/elastic/workshop-scripts"
ENV_FILE="/home/elastic/.k8s-vm-env"
PYTHON="/workspace/.venv/bin/python3"

log() { echo "[Workshop] $*"; }

[[ "$REPO_URL" == https://github.com/* ]] || { log "ERROR: only HTTPS GitHub repositories are allowed"; exit 1; }
[[ ! -e "$CLONE_DIR" ]] || { log "ERROR: clone destination already exists: $CLONE_DIR"; exit 1; }

# --- clone(リトライ付き)
TMP="$(mktemp -d /home/elastic/workshop-clone.XXXXXX)"
trap 'rm -rf -- "$TMP"' EXIT
for attempt in 1 2 3; do
  log "clone attempt ${attempt}/3"
  if git clone --depth 1 ${REPO_REF:+--branch "$REPO_REF"} "$REPO_URL" "$TMP/repo"; then break; fi
  rm -rf -- "$TMP/repo"
  [[ "$attempt" -lt 3 ]] && sleep 5
done
[[ -d "$TMP/repo" ]] || { log "ERROR: all clone attempts failed"; exit 1; }
mv -- "$TMP/repo" "$CLONE_DIR"
chown -R elastic:elastic "$CLONE_DIR"

# --- Instruqt が接続情報ファイルを作るまで待つ(最大300秒)
log "waiting for $ENV_FILE ..."
for _ in $(seq 1 60); do [[ -f "$ENV_FILE" ]] && break; sleep 5; done
[[ -f "$ENV_FILE" ]] || { log "ERROR: timeout waiting for $ENV_FILE"; exit 1; }

# --- 起動(generate.py / 承認UI / ルール / 過去事例 / エージェント)
log "starting start.sh"
# Instruqt の Kibana は古く Universal Rule(v2)が使えないため、クラシックルールに固定する
runuser -u elastic -- env PYTHON="$PYTHON" INSTALL_DEPS=1 RULE_MODE=classic bash "$CLONE_DIR/start.sh"
log "done (logs: $CLONE_DIR/logs/)"
