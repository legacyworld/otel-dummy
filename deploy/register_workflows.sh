#!/usr/bin/env bash
# render_workflows.sh で変換した Workflow YAML を Kibana に登録(同名があれば更新)する。冪等。
#   使い方: deploy/register_workflows.sh [http://<外部IP>:3000]   (省略時は .env の APPROVAL_BASE_URL)
#   WORKFLOW_FILE  登録する YAML(既定 RCA_with_check_infra.yml。アクションポリシーの宛先と同じ名前のもの)
#   DRY_RUN=1      何も変更せず、実行内容だけ表示する
set -Eeuo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKFLOW_FILE="${WORKFLOW_FILE:-RCA_with_check_infra.yml}"
DRY_RUN="${DRY_RUN:-0}"
for c in curl jq; do command -v "$c" >/dev/null || { echo "$c がありません" >&2; exit 1; }; done

"${DIR}/deploy/render_workflows.sh" "$@" >/dev/null
RENDERED="${DIR}/deploy/rendered/${WORKFLOW_FILE}"
. "${DIR}/lib/env.sh"
NAME="$(sed -n 's/^name: *//p' "${DIR}/${WORKFLOW_FILE}" | head -1)"

RESP="$(mktemp)"; trap 'rm -f "${RESP}"' EXIT
api() {  # api METHOD PATH [body-file] -> HTTP status
  local extra=(); [ -n "${3:-}" ] && extra=(--data-binary "@$3")
  curl -sS -m 60 -X "$1" -H "Authorization: ${AUTH_HEADER}" -H "kbn-xsrf: true" \
    -H "x-elastic-internal-origin: kibana" -H "Content-Type: application/json" \
    ${extra[@]+"${extra[@]}"} -o "${RESP}" -w '%{http_code}' "${KIBANA_URL}$2"
}
ok() { [[ "$1" =~ ^2 ]]; }

st=$(api GET "/api/workflows")
ok "$st" || { echo "[ERROR] GET /api/workflows failed (HTTP $st): $(head -c 300 "${RESP}")" >&2; exit 1; }
ID="$(jq -r --arg n "${NAME}" '.results[]? | select(.name == $n) | .id' "${RESP}" | head -1)"

BODY="$(mktemp)"; jq -n --rawfile y "${RENDERED}" '{yaml: $y}' > "${BODY}"
if [ "${DRY_RUN}" = 1 ]; then echo "[DRY-RUN] would ${ID:+update ${ID}}${ID:-create} workflow '${NAME}' from ${RENDERED}"; exit 0; fi
if [ -n "${ID}" ]; then
  st=$(api PUT "/api/workflows/workflow/${ID}" "${BODY}"); what="updated ${ID}"
else
  st=$(api POST "/api/workflows/workflow" "${BODY}"); what="created"
fi
rm -f "${BODY}"
ok "$st" || { echo "[ERROR] workflow upsert failed (HTTP $st): $(head -c 500 "${RESP}")" >&2; exit 1; }
echo "[SUCCESS] workflow '${NAME}' ${what}"
