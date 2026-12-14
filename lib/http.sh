# curl ヘルパ。`. lib/http.sh` で source する(env.sh も読み込む)。
#   es <curl args>   Elasticsearch 向け(URL は ${ES_URL}/... を渡す)
#   kb <curl args>   Kibana 向け(URL は ${KIBANA_URL}/... を渡す。kbn-xsrf 付き)
. "$(dirname "${BASH_SOURCE[0]}")/env.sh"

es() { curl -sS -H "Authorization: ${AUTH_HEADER}" -H "Content-Type: application/json" "$@"; }
kb() { curl -sS -H "Authorization: ${AUTH_HEADER}" -H "kbn-xsrf: true" -H "Content-Type: application/json" "$@"; }
