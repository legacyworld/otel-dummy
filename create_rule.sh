#!/bin/bash
# アラートルール「Service latency change detection」を作成する(冪等)。
#
#   RULE_MODE=auto(既定)  Kibana が新しい Rules API(/api/alerting/v2)を持っていれば v2、無ければ classic
#   RULE_MODE=v2          Universal Rule(v2)で作成: ルール + アクションポリシー(宛先=Workflow)
#   RULE_MODE=classic     従来の .es-query ルール(Workflow system connector 付き)で作成
#
# v2 で作成するときは、同名のクラシックルールとそのアラートを先に削除する(CLEANUP_CLASSIC=0 で抑止)。
#   DRY_RUN=1   何も変更せず、実行する内容だけ表示する
#   RESET_ALERTS=1  (v2 のみ)ルールを一旦無効化し、そのルールの既存アラート(.rule-events-*)を削除してから、元の有効/無効状態に戻す(既定 0 = 何もしない)
#   RULE_ENABLED=true|false  ルールの有効/無効を指定する。未指定なら、新規作成は false(Instruqt のチャレンジで有効化する運用に合わせている)、
#                            既存ルールの更新時は現在の状態を維持する
# 接続設定は lib/env.sh が環境(Instruqt / 通常の Elastic Cloud)に応じて自動で読み込む。
set -Eeuo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RULES_DIR="${DIR}/rules"
RULE_MODE="${RULE_MODE:-auto}"
CLEANUP_CLASSIC="${CLEANUP_CLASSIC:-1}"
DRY_RUN="${DRY_RUN:-0}"
RESET_ALERTS="${RESET_ALERTS:-0}"
RULE_ENABLED="${RULE_ENABLED:-}"   # 空: 新規は false、既存ルールは現在の有効状態を維持
RULE_V2_ID="${RULE_V2_ID:-service-latency-change-detection}"
POLICY_V2_ID="${POLICY_V2_ID:-service-latency-change-rca-workflow}"
MAX_RETRIES=5
RETRY_INTERVAL=5
LOG_FILE="${LOG_FILE:-${DIR}/create_rule.log}"

exec > >(tee -a "$LOG_FILE") 2>&1
log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }

for cmd in curl jq; do
    command -v "$cmd" >/dev/null 2>&1 || { log "[ERROR] Required command not found: $cmd"; exit 1; }
done

. "${DIR}/lib/env.sh"
log "[INFO] Kibana URL: $KIBANA_URL (profile: $ENV_PROFILE, dry-run: $DRY_RUN)"

RULE_NAME="$(jq -r '.name' "${RULES_DIR}/classic_rule.json")"
RESPONSE_FILE=$(mktemp)
trap 'rm -f "$RESPONSE_FILE"' EXIT

# HTTP ヘルパ: http <kibana|es> <METHOD> <URL> [JSON本文ファイル]  -> ステータスを echo、本文は $RESPONSE_FILE
http() {
    local kind="$1" method="$2" url="$3" body="${4:-}" extra=()
    [[ "$kind" == kibana ]] && extra=(-H "kbn-xsrf: true")
    [[ -n "$body" ]] && extra+=(--data-binary "@${body}")
    local code
    # curl 失敗時も -w が 000 を出力するので、二重にならないよう戻り値だけ握りつぶす
    code=$(curl -sS --connect-timeout 10 --max-time 60 -X "$method" \
        -H "Authorization: ${AUTH_HEADER}" -H "Content-Type: application/json" \
        "${extra[@]}" -o "$RESPONSE_FILE" -w '%{http_code}' "$url" || true)
    echo "${code:-000}"
}
is2xx() { [[ "$1" =~ ^2[0-9][0-9]$ ]]; }

# ------------------------------------------------------------
# モード判定
# ------------------------------------------------------------
if [[ "$RULE_MODE" == auto ]]; then
    st=$(http kibana GET "${KIBANA_URL}/api/alerting/v2/rules?per_page=1")
    if is2xx "$st"; then RULE_MODE=v2; else RULE_MODE=classic; fi
    log "[INFO] auto-detect: /api/alerting/v2/rules -> HTTP ${st}; mode=${RULE_MODE}"
fi

# ------------------------------------------------------------
# クラシックルールとそのアラートの削除(v2 へ移行する前の掃除)
# ------------------------------------------------------------
cleanup_classic() {
    local st ids id
    st=$(http kibana GET "${KIBANA_URL}/api/alerting/rules/_find?per_page=100&search_fields=name&search=$(jq -rn --arg n "$RULE_NAME" '$n|@uri')")
    is2xx "$st" || { log "[WARN] classic rule search failed (HTTP $st); skip cleanup"; return 0; }
    ids=$(jq -r --arg n "$RULE_NAME" '.data[]? | select(.name == $n) | .id' "$RESPONSE_FILE")
    [[ -z "$ids" ]] && { log "[INFO] no classic rule named '${RULE_NAME}'"; return 0; }
    for id in $ids; do
        local cnt
        st=$(http es POST "${ES_URL}/.alerts-*/_count" <(jq -n --arg id "$id" '{query:{term:{"kibana.alert.rule.uuid":$id}}}'))
        cnt=$(jq -r '.count // "?"' "$RESPONSE_FILE")
        log "[INFO] classic rule ${id}: ${cnt} alert(s)"
        if [[ "$DRY_RUN" == 1 ]]; then log "[DRY-RUN] would delete classic rule ${id} and its alerts"; continue; fi
        st=$(http kibana DELETE "${KIBANA_URL}/api/alerting/rule/${id}")
        is2xx "$st" && log "[INFO] deleted classic rule ${id}" || { log "[ERROR] delete classic rule failed (HTTP $st)"; cat "$RESPONSE_FILE"; echo; return 1; }
        st=$(http es POST "${ES_URL}/.alerts-*/_delete_by_query?conflicts=proceed&refresh=true" <(jq -n --arg id "$id" '{query:{term:{"kibana.alert.rule.uuid":$id}}}'))
        if is2xx "$st"; then log "[INFO] deleted $(jq -r '.deleted' "$RESPONSE_FILE") alert doc(s)"
        else log "[WARN] alert deletion failed (HTTP $st): $(head -c 300 "$RESPONSE_FILE")"; fi
    done
}

# ------------------------------------------------------------
# v2: アクションポリシー + ルール(GET で存在確認 → あれば PUT、無ければ POST)
#
# 「POST して 409 なら PUT」にはしない。APIキー認証で POST /api/alerting/v2/action_policies が
# 失敗(409 を含む)すると、Kibana が呼び出し元の APIキー自体を約1時間後に失効させるため
# (repro/README.md)。同じキーを generate.py / server.py も使っているので、全体が 401 で止まる。
# ------------------------------------------------------------
warn_key_invalidation() {  # warn_key_invalidation <path> <method> <status>
    [[ "$1" == */action_policies ]] || return 0
    [[ "$AUTH_HEADER" == ApiKey* ]] || return 0
    log "[WARN] $2 $1 が失敗しました (HTTP $3)。Kibana の不具合により、この APIキーは約60〜65分後に失効する可能性があります (repro/README.md)。"
    log "[WARN] 1時間後以降に 401 が出たら、APIキーを再発行して .env を更新し、再起動してください。"
}

upsert_v2() {  # upsert_v2 <path> <id> <body-file>
    local path="$1" id="$2" body="$3" st method put_body
    st=$(http kibana GET "${KIBANA_URL}${path}/${id}")
    if is2xx "$st"; then method=PUT
    elif [[ "$st" == 404 ]]; then method=POST
    else log "[ERROR] GET ${path}/${id} failed (HTTP $st); 存在を確認できないので作成/更新は行いません"; cat "$RESPONSE_FILE"; echo; return 1; fi
    if [[ "$DRY_RUN" == 1 ]]; then log "[DRY-RUN] would ${method} ${path} (id=${id})"; return 0; fi

    if [[ "$method" == POST ]]; then
        log "[INFO] ${path}/${id} does not exist; creating (POST)"
        st=$(http kibana POST "${KIBANA_URL}${path}" "$body")
        if [[ "$st" == 409 ]]; then
            # GET と POST の間に他者が作成した場合のみここに来る
            warn_key_invalidation "$path" POST "$st"
            log "[INFO] ${path}/${id} was created concurrently; replacing (PUT)"
            method=PUT
        fi
    else
        log "[INFO] ${path}/${id} exists; replacing (PUT)"
    fi
    if [[ "$method" == PUT ]]; then
        put_body=$(mktemp)
        jq 'del(.id)' "$body" > "$put_body"   # PUT は id をパスで指定する(本文に id があると 400)
        st=$(http kibana PUT "${KIBANA_URL}${path}/${id}" "$put_body")
        rm -f "$put_body"
    fi
    if ! is2xx "$st"; then
        log "[ERROR] ${method} ${path} failed (HTTP $st)"; cat "$RESPONSE_FILE"; echo
        warn_key_invalidation "$path" "$method" "$st"
        return 1
    fi
    log "[SUCCESS] ${path}/${id} (${method})"
}

# v2 ルールの既存アラート(.rule-events-* の type=alert)を削除する
reset_v2_alerts() {
    local st q
    q=$(mktemp); jq -n --arg id "$RULE_V2_ID" '{query:{term:{"rule.id":$id}}}' > "$q"
    if [[ "$DRY_RUN" == 1 ]]; then log "[DRY-RUN] would delete alert events of rule ${RULE_V2_ID} from .rule-events-*"; rm -f "$q"; return 0; fi
    st=$(http es POST "${ES_URL}/.rule-events*/_delete_by_query?conflicts=proceed&refresh=true" "$q")
    rm -f "$q"
    if is2xx "$st"; then log "[INFO] deleted $(jq -r '.deleted' "$RESPONSE_FILE") alert event(s) of rule ${RULE_V2_ID}"
    else log "[WARN] alert event deletion failed (HTTP $st): $(head -c 300 "$RESPONSE_FILE")"; fi
}

create_v2() {
    [[ "$CLEANUP_CLASSIC" == 1 ]] && cleanup_classic
    local pol rule en="$RULE_ENABLED" st
    if [[ -z "$en" ]]; then
        st=$(http kibana GET "${KIBANA_URL}/api/alerting/v2/rules/${RULE_V2_ID}")
        if is2xx "$st"; then en=$(jq -r '.enabled' "$RESPONSE_FILE"); else en=false; fi
    fi
    pol=$(mktemp); rule=$(mktemp)
    jq --arg id "$POLICY_V2_ID" '. + {id: $id}' "${RULES_DIR}/v2_action_policy.json" > "$pol"
    jq --arg id "$RULE_V2_ID" --argjson en "$en" '. + {id: $id, enabled: $en}' "${RULES_DIR}/v2_rule.json" > "$rule"
    upsert_v2 /api/alerting/v2/action_policies "$POLICY_V2_ID" "$pol"
    if [[ "$RESET_ALERTS" == 1 ]]; then
        # 無効のルールで置換 → 既存アラートを削除 → 本来の状態(en)で置換、の順にする(削除中に新しいアラートを出さないため)
        local rule_off; rule_off=$(mktemp)
        jq '.enabled = false' "$rule" > "$rule_off"
        upsert_v2 /api/alerting/v2/rules "$RULE_V2_ID" "$rule_off"
        rm -f "$rule_off"
        reset_v2_alerts
    fi
    upsert_v2 /api/alerting/v2/rules "$RULE_V2_ID" "$rule"
    rm -f "$pol" "$rule"
}

# ------------------------------------------------------------
# classic: 従来の .es-query ルール(同名があればスキップ)
# ------------------------------------------------------------
create_classic() {
    local st attempt payload
    payload=$(jq --argjson en "${RULE_ENABLED:-false}" '.enabled = $en' "${RULES_DIR}/classic_rule.json")
    for attempt in $(seq 1 "$MAX_RETRIES"); do
        log "[INFO] classic: attempt ${attempt}/${MAX_RETRIES}"
        st=$(http kibana GET "${KIBANA_URL}/api/alerting/rules/_find?per_page=100&search_fields=name&search=$(jq -rn --arg n "$RULE_NAME" '$n|@uri')")
        if is2xx "$st" && jq -e --arg n "$RULE_NAME" '.data[]? | select(.name == $n)' "$RESPONSE_FILE" >/dev/null; then
            log "[SUCCESS] classic rule '${RULE_NAME}' already exists; skip"
            return 0
        fi
        if [[ "$DRY_RUN" == 1 ]]; then log "[DRY-RUN] would create classic rule"; return 0; fi
        st=$(http kibana POST "${KIBANA_URL}/api/alerting/rule" <(printf '%s' "$payload"))
        if is2xx "$st"; then log "[SUCCESS] classic rule created"; jq '{id, name, enabled, rule_type_id, schedule}' "$RESPONSE_FILE"; return 0; fi
        log "[WARN] creation failed (HTTP $st)"; cat "$RESPONSE_FILE"; echo
        [[ "$st" =~ ^4[0-9][0-9]$ && "$st" != 429 ]] && { log "[ERROR] permanent HTTP error"; return 1; }
        [[ "$attempt" -lt "$MAX_RETRIES" ]] && sleep $((RETRY_INTERVAL * attempt))
    done
    log "[ERROR] failed after ${MAX_RETRIES} attempts"; return 1
}

case "$RULE_MODE" in
    v2) create_v2 ;;
    classic) create_classic ;;
    *) log "[ERROR] unknown RULE_MODE: ${RULE_MODE}"; exit 1 ;;
esac
