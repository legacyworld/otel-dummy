#!/usr/bin/env bash
# GCP VM 上で一度だけ実行する(sudo)。専用ユーザー・venv・systemd ユニットを用意する。
#   前提: .env を /tmp/otel-dummy.env に scp 済み(docs/GCP_DEPLOY.md 参照)
#   使い方: sudo REPO_URL=https://github.com/legacyworld/otel-dummy.git [REPO_REF=<branch>] bash deploy/setup_vm.sh
set -Eeuo pipefail

APP_DIR=/opt/otel-dummy
REPO_URL="${REPO_URL:-https://github.com/legacyworld/otel-dummy.git}"
REPO_REF="${REPO_REF:-}"
ENV_SRC="${ENV_SRC:-/tmp/otel-dummy.env}"
[ "$(id -u)" = 0 ] || { echo "run with sudo" >&2; exit 1; }
[ -f "${ENV_SRC}" ] || { echo "ERROR: ${ENV_SRC} がありません(.env を scp してください)" >&2; exit 1; }
for k in ELASTIC_URL KIBANA_URL ELASTIC_API_KEY APPROVAL_TOKEN; do
  grep -q "^${k}=" "${ENV_SRC}" || { echo "ERROR: ${ENV_SRC} に ${k} がありません" >&2; exit 1; }
done

# 必要パッケージ(Ubuntu 標準イメージには python3-venv / jq が無い)
need=()
python3 -c 'import ensurepip' 2>/dev/null || need+=(python3-venv)
for c in jq curl git; do command -v "$c" >/dev/null || need+=("$c"); done
if [ "${#need[@]}" -gt 0 ]; then
  export DEBIAN_FRONTEND=noninteractive
  # 起動直後は unattended-upgrades 等が apt のロックを持っているので、解放を待つ(最大10分)
  for _ in $(seq 1 120); do
    pgrep -x 'apt|apt-get|dpkg|unattended-upgr' >/dev/null || break
    echo "waiting for other apt/dpkg process ..."; sleep 5
  done
  apt-get -o DPkg::Lock::Timeout=300 update -qq
  apt-get -o DPkg::Lock::Timeout=300 install -y -qq "${need[@]}"
fi

id otel >/dev/null 2>&1 || useradd --system --create-home --shell /usr/sbin/nologin otel
if [ -d "${APP_DIR}/.git" ]; then
  git -c safe.directory="${APP_DIR}" -C "${APP_DIR}" pull --ff-only
else
  git clone ${REPO_REF:+--branch "${REPO_REF}"} "${REPO_URL}" "${APP_DIR}"
fi
install -m 600 -o otel -g otel "${ENV_SRC}" "${APP_DIR}/.env" && rm -f "${ENV_SRC}"

# 前回失敗して pip の無い venv が残っていたら作り直す
python3 -c 'import ensurepip' || { echo "ERROR: python3-venv のインストールに失敗しました" >&2; exit 1; }
[ -x "${APP_DIR}/.venv/bin/pip" ] || { rm -rf "${APP_DIR}/.venv"; python3 -m venv "${APP_DIR}/.venv"; }
"${APP_DIR}/.venv/bin/pip" install --disable-pip-version-check -q fastapi uvicorn
chown -R otel:otel "${APP_DIR}"

install -m 644 "${APP_DIR}/deploy/otel-dummy.service" /etc/systemd/system/otel-dummy.service
systemctl daemon-reload
systemctl enable --now otel-dummy.service
systemctl --no-pager status otel-dummy.service || true
echo "health: curl -s http://localhost:3000/health"
