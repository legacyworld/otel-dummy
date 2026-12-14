#!/usr/bin/env bash
# RCA*.yml(host-1:3000 固定)を GCP 用に変換して deploy/rendered/ に出力する。
# 元ファイルは変更しない。出力を Kibana の Workflows にインポート/貼り付ける。
#   host-1:3000 -> APPROVAL_HOST(既定は .env の APPROVAL_BASE_URL、なければ引数)
#   http ステップの headers に X-Auth-Token: <APPROVAL_TOKEN> を追加
# 使い方: ./deploy/render_workflows.sh [http://<外部IP>:3000]   (APPROVAL_TOKEN は .env か環境変数)
set -Eeuo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ -z "${APPROVAL_TOKEN:-}" ] && [ -f "${DIR}/.env" ] && { set -a; . "${DIR}/.env"; set +a; }
BASE="${1:-${APPROVAL_BASE_URL:-}}"
: "${BASE:?承認UIのベースURLを引数か APPROVAL_BASE_URL で指定(例 http://203.0.113.10:3000)}"
: "${APPROVAL_TOKEN:?APPROVAL_TOKEN is not set}"
BASE="${BASE%/}"
OUT="${DIR}/deploy/rendered"; mkdir -p "${OUT}"
for f in RCA.yml RCA_with_check_infra.yml; do
  BASE="${BASE}" TOKEN="${APPROVAL_TOKEN}" awk '
    { gsub(/http:\/\/host-1:3000/, ENVIRON["BASE"]) }
    { print }
    /^ *Content-Type: application\/json$/ { sub(/Content-Type.*/, "X-Auth-Token: " ENVIRON["TOKEN"]); print }
  ' "${DIR}/${f}" > "${OUT}/${f}"
  echo "rendered: deploy/rendered/${f}  (token を含むためコミット禁止・gitignore 済み)"
done
