#!/usr/bin/env bash
# ダミーデータ生成・承認UI・Elastic 側の設定を一括で起動する(Instruqt / 通常の Elastic Cloud 共通)。
#   1. generate.py をバックグラウンド起動(履歴投入 → リアルタイム投入を継続)
#   2. server.py(HITL 承認UI, uvicorn :3000)をバックグラウンド起動
#   3. アラートルール / 過去事例 / Agent Builder のエージェントを作成(いずれも冪等)
# 接続設定は lib/env.sh が環境に応じて自動で読み込む(Instruqt: /home/elastic/.k8s-vm-env、それ以外: .env)。
#
# 環境変数:
#   PYTHON        使う Python(既定 python3。Instruqt では /workspace/.venv/bin/python3)
#   INSTALL_DEPS  1 なら fastapi / uvicorn を pip install する(既定 0)
#   PORT          承認UIのポート(既定 3000)
set -Eeuo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${DIR}"
PYTHON="${PYTHON:-python3}"
PORT="${PORT:-3000}"
LOGS="${DIR}/logs"
mkdir -p "${LOGS}"

log() { echo "[start] $*"; }

# 接続設定を先に検証する(失敗したらここで止める)
. "${DIR}/lib/env.sh"
log "profile=${ENV_PROFILE} es=${ES_URL} kibana=${KIBANA_URL}"

if [ "${INSTALL_DEPS:-0}" = "1" ]; then
  "${PYTHON}" -m pip install --disable-pip-version-check fastapi uvicorn
fi
"${PYTHON}" -c 'import fastapi, uvicorn' 2>/dev/null \
  || { log "ERROR: fastapi / uvicorn がありません。INSTALL_DEPS=1 を付けるか、PYTHON で venv を指定してください"; exit 1; }

# 多重起動を防ぎつつバックグラウンドで起動する
# usage: launch <name> <command...>
launch() {
  local name="$1"; shift
  local pidfile="${LOGS}/${name}.pid"
  if [ -f "${pidfile}" ] && kill -0 "$(cat "${pidfile}")" 2>/dev/null; then
    log "${name} is already running (PID $(cat "${pidfile}"))"
    return
  fi
  nohup "$@" > "${LOGS}/${name}.log" 2>&1 < /dev/null &
  echo $! > "${pidfile}"
  log "${name} started (PID $!, log: logs/${name}.log)"
}

launch generate "${PYTHON}" -u generate.py
launch server   "${PYTHON}" -m uvicorn server:app --host 0.0.0.0 --port "${PORT}"

bash "${DIR}/create_rule.sh"
bash "${DIR}/create_past_incidents.sh"
bash "${DIR}/create_agents.sh"

log "done"
