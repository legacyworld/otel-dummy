# 接続設定の唯一のローダ。`. lib/env.sh` で source する(bash)。
# 環境ごとの違いはここで吸収し、以降は次の3変数だけを使う:
#   ES_URL       Elasticsearch の URL(末尾スラッシュなし)
#   KIBANA_URL   Kibana の URL(末尾スラッシュなし)
#   AUTH_HEADER  Authorization ヘッダの値そのもの("Basic xxx" / "ApiKey xxx")
#
# プロファイル(ENV_PROFILE で明示指定可。未指定なら自動判定):
#   instruqt  /home/elastic/.k8s-vm-env を読む
#               ELASTICSEARCH_URL / KIBANA_URL / ELASTICSEARCH_AUTH_BASE64 / ELASTICSEARCH_AUTH_SCHEME(任意, 既定 Basic)
#   cloud     リポジトリ直下の .env(または既存の環境変数)を読む
#               ELASTIC_URL / KIBANA_URL / ELASTIC_API_KEY  (認証は ApiKey)

_ENV_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
_INSTRUQT_ENV_FILE="${INSTRUQT_ENV_FILE:-/home/elastic/.k8s-vm-env}"

if [ -z "${ENV_PROFILE:-}" ]; then
  if [ -f "${_INSTRUQT_ENV_FILE}" ]; then ENV_PROFILE=instruqt; else ENV_PROFILE=cloud; fi
fi

case "${ENV_PROFILE}" in
  instruqt)
    # 呼び出し元の環境変数は参照しない(ラボ環境の値だけを使う)
    unset KIBANA_URL ELASTICSEARCH_URL ELASTICSEARCH_AUTH_BASE64 ELASTICSEARCH_AUTH_SCHEME
    set -a; . "${_INSTRUQT_ENV_FILE}"; set +a
    : "${ELASTICSEARCH_URL:?ELASTICSEARCH_URL is not set (${_INSTRUQT_ENV_FILE})}"
    : "${KIBANA_URL:?KIBANA_URL is not set (${_INSTRUQT_ENV_FILE})}"
    : "${ELASTICSEARCH_AUTH_BASE64:?ELASTICSEARCH_AUTH_BASE64 is not set (${_INSTRUQT_ENV_FILE})}"
    ES_URL="${ELASTICSEARCH_URL}"
    AUTH_HEADER="${ELASTICSEARCH_AUTH_SCHEME:-Basic} ${ELASTICSEARCH_AUTH_BASE64}"
    ;;
  cloud)
    if [ -z "${ELASTIC_URL:-}" ] && [ -f "${_ENV_ROOT}/.env" ]; then
      set -a; . "${_ENV_ROOT}/.env"; set +a
    fi
    : "${ELASTIC_URL:?ELASTIC_URL is not set (.env or environment)}"
    : "${KIBANA_URL:?KIBANA_URL is not set (.env or environment)}"
    : "${ELASTIC_API_KEY:?ELASTIC_API_KEY is not set (.env or environment)}"
    ES_URL="${ELASTIC_URL}"
    AUTH_HEADER="ApiKey ${ELASTIC_API_KEY}"
    ;;
  *)
    echo "unknown ENV_PROFILE: ${ENV_PROFILE} (instruqt|cloud)" >&2
    return 1 2>/dev/null || exit 1
    ;;
esac

ES_URL="$(printf '%s' "${ES_URL}" | tr -d '\r\n')"; ES_URL="${ES_URL%/}"
KIBANA_URL="$(printf '%s' "${KIBANA_URL}" | tr -d '\r\n')"; KIBANA_URL="${KIBANA_URL%/}"
AUTH_HEADER="$(printf '%s' "${AUTH_HEADER}" | tr -d '\r\n')"
export ENV_PROFILE ES_URL KIBANA_URL AUTH_HEADER
