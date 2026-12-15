#!/usr/bin/env bash
# デモ環境を一気通貫で構築する(ローカルPCで実行)。
#   1. terraform apply        VM 作成
#   2. .env を VM へ scp       (APPROVAL_BASE_URL を付与したコピーを送る。ローカル .env は変更しない)
#   3. VM 上で git clone + deploy/setup_vm.sh
#   4. Workflow を Kibana に登録(承認UIのアドレスとトークンを反映)
#   5. アラートルールを無効化(create_rule.sh RULE_ENABLED=false)
#   6. generate.py の履歴投入完了を待つ(= データ投入)
#   7. Redis の CPU 負荷を 80% に上げる(cpu_load.py)
#
# 使い方: deploy/e2e_demo.sh
# 環境変数:
#   REPO_URL       clone する URL(既定 https://github.com/legacyworld/otel-dummy.git)
#   REPO_REF       clone / pull するブランチ(既定: 現在のローカルブランチ。push 済みであること)
#   CPU_PERCENT    Redis の CPU 負荷(既定 80)
#   AUTO_APPROVE   1 なら terraform apply -auto-approve(既定 0)
#   SKIP_TERRAFORM 1 なら terraform apply を省略(VM 作成済みの再実行用。output だけ使う)
#   RESET_ALERTS   1 なら手順4で既存アラートも削除する(既定 1。v2 ルールのみ)
#   WAIT_DATA_SEC  データ投入完了待ちの上限秒(既定 600)
# 前提: terraform / gcloud / jq、gcp/terraform.tfvars、リポジトリ直下の .env
#       (ELASTIC_URL / KIBANA_URL / ELASTIC_API_KEY / APPROVAL_TOKEN)
set -Eeuo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_URL="${REPO_URL:-https://github.com/legacyworld/otel-dummy.git}"
REPO_REF="${REPO_REF:-$(git -C "${DIR}" rev-parse --abbrev-ref HEAD)}"
CPU_PERCENT="${CPU_PERCENT:-80}"
AUTO_APPROVE="${AUTO_APPROVE:-0}"
SKIP_TERRAFORM="${SKIP_TERRAFORM:-0}"
RESET_ALERTS="${RESET_ALERTS:-1}"
WAIT_DATA_SEC="${WAIT_DATA_SEC:-600}"
APP_DIR=/opt/otel-dummy

log() { echo "[e2e $(date '+%H:%M:%S')] $*"; }
die() { log "ERROR: $*" >&2; exit 1; }

for c in terraform gcloud; do command -v "$c" >/dev/null || die "$c がありません"; done
[ -f "${DIR}/.env" ] || die "${DIR}/.env がありません"
for k in ELASTIC_URL KIBANA_URL ELASTIC_API_KEY APPROVAL_TOKEN; do
  grep -q "^${k}=" "${DIR}/.env" || die ".env に ${k} がありません"
done
[ "${REPO_REF}" != HEAD ] || die "detached HEAD です。REPO_REF を指定してください"
git ls-remote --exit-code --heads "${REPO_URL}" "${REPO_REF}" >/dev/null 2>&1 \
  || die "ブランチ ${REPO_REF} が ${REPO_URL} にありません(push するか REPO_REF を指定)"

# ---------------- 1. terraform apply ----------------
cd "${DIR}/gcp"
if [ "${SKIP_TERRAFORM}" != 1 ]; then
  log "1/7 terraform apply"
  terraform init -input=false >/dev/null
  if [ "${AUTO_APPROVE}" = 1 ]; then terraform apply -input=false -auto-approve
  else terraform apply -input=false; fi
else
  log "1/7 terraform apply: skip"
fi
VM_NAME="$(terraform output -raw instance_name)"
APPROVAL_URL="$(terraform output -raw approval_ui_url)"
SSH_CMD="$(terraform output -raw ssh_command)"
SCP_CMD="$(terraform output -raw scp_env_command)"
cd "${DIR}"

# gcloud compute ssh でコマンドを実行: vm_ssh '<remote command>'
vm_ssh() { ${SSH_CMD} --quiet --command "$1"; }

# ---------------- 2. .env 送付 ----------------
log "2/7 VM(${VM_NAME})の SSH 待ち"
for i in $(seq 1 30); do
  vm_ssh 'true' >/dev/null 2>&1 && break
  [ "$i" = 30 ] && die "SSH できません(IAP / 起動待ちタイムアウト)"
  sleep 10
done

log "2/7 .env を VM へ送付(APPROVAL_BASE_URL=${APPROVAL_URL})"
TMP_ENV_DIR="$(mktemp -d)"; trap 'rm -rf "${TMP_ENV_DIR}"' EXIT
{ grep -v '^APPROVAL_BASE_URL=' "${DIR}/.env"; echo "APPROVAL_BASE_URL=${APPROVAL_URL}"; } > "${TMP_ENV_DIR}/.env"
chmod 600 "${TMP_ENV_DIR}/.env"
# scp_env_command は「.env」を相対パスで参照するので、一時ディレクトリで実行する
( cd "${TMP_ENV_DIR}" && ${SCP_CMD} --quiet )

# ---------------- 3. git clone + setup_vm.sh ----------------
log "3/7 git clone + setup_vm.sh (ref=${REPO_REF})"
vm_ssh "set -e
  if [ -d ${APP_DIR}/.git ]; then
    # 実行前に最新化する(古い setup_vm.sh が自分自身を pull で書き換えながら走るのを避ける)
    sudo git -c safe.directory=${APP_DIR} -C ${APP_DIR} fetch -q origin '${REPO_REF}'
    sudo git -c safe.directory=${APP_DIR} -C ${APP_DIR} checkout -q '${REPO_REF}'
    sudo git -c safe.directory=${APP_DIR} -C ${APP_DIR} reset -q --hard 'origin/${REPO_REF}'
  else
    sudo git clone --branch '${REPO_REF}' '${REPO_URL}' ${APP_DIR}
  fi
  sudo REPO_URL='${REPO_URL}' REPO_REF='${REPO_REF}' bash ${APP_DIR}/deploy/setup_vm.sh"

# ---------------- 4. Workflow 登録(承認UIのアドレス/トークンを反映) ----------------
log "4/7 Workflow を Kibana に登録(承認UI=${APPROVAL_URL})"
( set -a; . "${DIR}/.env"; set +a; "${DIR}/deploy/register_workflows.sh" "${APPROVAL_URL}" )

# ---------------- 5. ルール無効化 ----------------
log "5/7 アラートルールを無効化"
# 既存アラートの削除は generate.py の再投入と競合しないよう、データ投入前のここで行う
vm_ssh "sudo -u otel env RULE_ENABLED=false RESET_ALERTS=${RESET_ALERTS} bash ${APP_DIR}/create_rule.sh"

# ---------------- 5. データ投入完了待ち ----------------
# systemd(start.sh)が generate.py を起動済み。履歴投入後に 'live mode' が出力される
log "6/7 データ投入(履歴)の完了待ち(最大 ${WAIT_DATA_SEC}s)"
vm_ssh "for i in \$(seq 1 $((WAIT_DATA_SEC / 5))); do
    grep -q 'live mode' ${APP_DIR}/logs/generate.log 2>/dev/null && { echo ready; exit 0; }
    kill -0 \$(cat ${APP_DIR}/logs/generate.pid 2>/dev/null) 2>/dev/null || { echo 'generate.py is not running'; tail -n 30 ${APP_DIR}/logs/generate.log; exit 1; }
    sleep 5
  done
  echo timeout; tail -n 30 ${APP_DIR}/logs/generate.log; exit 1"

# ---------------- 6. Redis CPU 負荷 ----------------
log "7/7 Redis CPU 負荷 ${CPU_PERCENT}%"
vm_ssh "cd ${APP_DIR} && sudo -u otel ${APP_DIR}/.venv/bin/python3 cpu_load.py start redis ${CPU_PERCENT} && sudo -u otel ${APP_DIR}/.venv/bin/python3 cpu_load.py status"

log "完了"
cat <<EOF

  承認UI : ${APPROVAL_URL}/approval   (ブラウザはトークン不要)
  ルール : 無効化済み(Kibana で有効化すると発報します)
  負荷停止: ${SSH_CMD} --command "cd ${APP_DIR} && sudo -u otel .venv/bin/python3 cpu_load.py stop"
  片付け : (cd gcp && terraform destroy)
EOF
