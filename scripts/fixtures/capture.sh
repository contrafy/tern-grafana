#!/bin/sh
# Records real responses from the running dev stack (scripts/stack.sh up) into
#
#   tests/fixtures/<backend>/<version>/<name>.<ext>      response body (ext from Content-Type)
#   tests/fixtures/<backend>/<version>/<name>.request.json   request body, for POST/PUT captures
#   tests/fixtures/<backend>/<version>/<name>.txt|.stderr    CLI stdout / stderr (stderr only if non-empty)
#   tests/fixtures/MANIFEST.tsv                           one row per response / CLI run
#
# <version> is what the server (or CLI) reports about itself, so captures from different pinned
# versions sit side by side.
#
# Existing fixtures are never overwritten by default: specs are written against their exact
# contents, and every capture yields new timestamps and values. A plain run only installs fixtures
# whose file does not exist yet (with their .request.* / .stderr companions) and adds their
# MANIFEST rows; every other file and MANIFEST row stays byte-for-byte as it was.
# `--refresh [PATTERN]` also overwrites existing fixtures whose path relative to tests/fixtures
# matches the shell glob PATTERN (default: all), e.g. --refresh 'prometheus/3.15.0/*'.
# Refreshing changes values that specs may assert on: re-run `make fixtures test` afterwards.
#
# Secrets: credentials reach curl on stdin only; bodies are scrubbed of Grafana tokens and the
# run aborts (writing nothing) if any token, Authorization or Bearer string survives.
#
#   sh scripts/fixtures/capture.sh [--refresh [PATTERN]]   (also: sh scripts/stack.sh capture ...)
#
# Env: CAPTURE_WAIT_SECS (default 240) bounds each readiness wait; CAPTURE_MIN_AGE (default 300)
# is how many seconds of Prometheus history to wait for (on top of CAPTURE_WAIT_SECS) so range
# queries are not mostly empty.
set -eu

REFRESH=
case ${1:-} in
"") ;;
--refresh)
	REFRESH=${2:-*}
	;;
*)
	printf 'usage: %s [--refresh [PATTERN]]\n' "$0" >&2
	exit 2
	;;
esac

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
OUT=$ROOT/tests/fixtures
MANIFEST=$OUT/MANIFEST.tsv
STACK=$ROOT/scripts/stack.sh
WAIT_SECS=${CAPTURE_WAIT_SECS:-240}
MIN_AGE=${CAPTURE_MIN_AGE:-300}

G12=http://127.0.0.1:3000
G11=http://127.0.0.1:3011
G13=http://127.0.0.1:3013
P3=http://127.0.0.1:9090
P2=http://127.0.0.1:9091
AM=http://127.0.0.1:9093
LOKI=http://127.0.0.1:3100
TEMPO=http://127.0.0.1:3200

die() {
	printf 'capture: %s\n' "$*" >&2
	exit 1
}

log() {
	printf '==> %s\n' "$*" >&2
}

dc() {
	docker compose -f "$ROOT/dev/compose.yml" --progress quiet "$@"
}

command -v jq >/dev/null 2>&1 || die "jq not found"
command -v curl >/dev/null 2>&1 || die "curl not found"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/tern-grafana-capture.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
ROWS=$TMP/rows.tsv
: >"$ROWS"

enc() {
	jq -rn --arg s "$1" '$s | @uri'
}

iso() {
	jq -rn --argjson t "$1" '$t | todate'
}

# ---------------------------------------------------------------------------------------------
# Request plumbing. `use` selects the target; `req` captures one HTTP exchange.

B=
V=
BASE=
TOKEN_FILE=
DIR=
LAST=

use() {
	B=$1
	V=${2#v}
	BASE=$3
	TOKEN_FILE=${4:-}
	DIR=$TMP/out/$B/$V
	mkdir -p "$DIR"
}

# EXTRA_HEADER (one "Name: value" line, empty by default) is sent with the next requests too.
EXTRA_HEADER=
auth_conf() {
	if [ -n "$TOKEN_FILE" ]; then
		printf 'header = "Authorization: Bearer %s"\n' "$(cat "$TOKEN_FILE")"
	fi
	if [ -n "$EXTRA_HEADER" ]; then
		printf 'header = "%s"\n' "$EXTRA_HEADER"
	fi
}

ext_for() {
	case $1 in
	*json*) printf json ;;
	*xml*) printf xml ;;
	image/png*) printf png ;;
	text/html*) printf html ;;
	*yaml*) printf yaml ;;
	*protobuf*) printf pb ;;
	text/plain* | '') printf txt ;;
	*) printf bin ;;
	esac
}

# Strip anything credential-shaped from a recorded URL (belt and braces; JSON API proxy URLs carry the
# datasource's appid from jsonData.queryParams).
redact_url() {
	printf '%s' "$1" | sed -E 's/([?&](token|api_key|apikey|access_token|auth|appid)=)[^&]*/\1REDACTED/g'
}

row() {
	# row PATH METHOD URL STATUS REQUEST
	printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$V" "$5" >>"$ROWS"
}

# req NAME METHOD PATH?QUERY [BODY [ACCEPT [BODY_CONTENT_TYPE]]]
# The body is saved next to the response as <name>.request.json (or .request.txt for form bodies).
req() {
	name=$1
	method=$2
	pathq=$3
	body=${4:-}
	accept=${5:-application/json}
	btype=${6:-application/json}
	resp=$DIR/$name.resp
	reqcol=-
	if [ -n "$body" ]; then
		case $btype in
		*json*) rf=$name.request.json ;;
		*) rf=$name.request.txt ;;
		esac
		printf '%s' "$body" >"$DIR/$rf"
		reqcol=$B/$V/$rf
		meta=$(auth_conf | curl -sS -K - -o "$resp" -w '%{http_code} %{content_type}' --max-time 60 \
			-X "$method" -H "Accept: $accept" -H "Content-Type: $btype" \
			--data-binary @"$DIR/$rf" "$BASE$pathq") || true
	else
		meta=$(auth_conf | curl -sS -K - -o "$resp" -w '%{http_code} %{content_type}' --max-time 60 \
			-X "$method" -H "Accept: $accept" "$BASE$pathq") || true
	fi
	[ -f "$resp" ] || : >"$resp"
	code=${meta%% *}
	[ -n "$code" ] || code=000
	case $meta in
	*' '*) ctype=${meta#* } ;;
	*) ctype= ;;
	esac
	ext=$(ext_for "$ctype")
	LAST=$DIR/$name.$ext
	mv "$resp" "$LAST"
	row "$B/$V/$name.$ext" "$method" "$(redact_url "$pathq")" "$code" "$reqcol"
	case $code in
	000) log "  $B/$V/$name: no response" ;;
	esac
}

get() {
	req "$1" GET "$2"
}

# cli NAME SERVICE ENTRYPOINT ARGS...: run a CLI inside its pinned image on the stack network.
cli() {
	name=$1
	svc=$2
	ep=$3
	shift 3
	set +e
	dc run --rm --no-deps -T --entrypoint "$ep" "$svc" "$@" >"$DIR/$name.txt" 2>"$DIR/$name.stderr"
	code=$?
	set -e
	[ -s "$DIR/$name.stderr" ] || rm -f "$DIR/$name.stderr"
	row "$B/$V/$name.txt" CLI "$ep $*" "$code" -
}

cli_version() {
	# cli_version SERVICE ENTRYPOINT: "promtool, version 3.15.0 (branch: ...)" -> 3.15.0.
	# Some builds (logcli 3.7.x) report an empty version; fall back to the pinned image tag.
	v=$(dc run --rm --no-deps -T --entrypoint "$2" "$1" --version 2>&1 |
		sed -n 's/.*version \([0-9][^ ]*\).*/\1/p' | head -n 1)
	if [ -z "$v" ]; then
		v=$(dc --profile tools config --format json | jq -r --arg s "$1" '.services[$s].image' | sed 's/.*://')
	fi
	printf '%s\n' "${v#v}"
}

# ---------------------------------------------------------------------------------------------
# Readiness: wait until the stack shows the states the fixtures are meant to record.

wait_for() {
	what=$1
	shift
	i=0
	until "$@" >/dev/null 2>&1; do
		i=$((i + 3))
		[ "$i" -lt "${WAIT_LIMIT:-$WAIT_SECS}" ] || die "timed out after ${WAIT_LIMIT:-$WAIT_SECS}s waiting for: $what"
		sleep 3
	done
}

jtest() {
	# jtest URL JQ_BOOL_FILTER [TOKEN_FILE]
	tf=${3:-}
	if [ -n "$tf" ]; then
		body=$(printf 'header = "Authorization: Bearer %s"\n' "$(cat "$tf")" | curl -fsS -K - --max-time 10 "$1")
	else
		body=$(curl -fsS --max-time 10 "$1")
	fi
	[ "$(printf '%s' "$body" | jq -r "$2")" = true ]
}

TOK12=$(sh "$STACK" token-path grafana12)
TOK11=$(sh "$STACK" token-path grafana11)
TOK13=$(sh "$STACK" token-path grafana13)
[ -s "$TOK12" ] && [ -s "$TOK11" ] && [ -s "$TOK13" ] || die "missing Grafana tokens; run 'sh scripts/stack.sh up'"

log "waiting for the stack to reach fixture state"
for p in $P3 $P2; do
	wait_for "$p ready" curl -fsS -o /dev/null "$p/-/ready"
	WAIT_LIMIT=$((MIN_AGE + WAIT_SECS))
	wait_for "$p history >= ${MIN_AGE}s" jtest "$p/api/v1/query?query=$(enc 'time() - min(process_start_time_seconds{job="prometheus"})')" \
		"(.data.result[0].value[1] | tonumber) >= $MIN_AGE"
	WAIT_LIMIT=
	wait_for "$p firing alerts" jtest "$p/api/v1/alerts" '[.data.alerts[] | select(.state == "firing")] | length >= 2'
	wait_for "$p pending alert" jtest "$p/api/v1/alerts" '[.data.alerts[] | select(.state == "pending")] | length >= 1'
	wait_for "$p failing rule" jtest "$p/api/v1/rules" '[.data.groups[].rules[] | select(.health == "err")] | length >= 1'
	wait_for "$p exemplars" jtest "$p/api/v1/query_exemplars?query=traces_spanmetrics_latency_bucket" '.data | length >= 1'
done
wait_for "alertmanager alerts" jtest "$AM/api/v2/alerts" 'length >= 3'
GRAFANA_RULES_READY='([.data.groups[].rules[] | select(.state == "firing")] | length >= 2) and ([.data.groups[].rules[] | select(.state == "pending")] | length >= 1)'
wait_for "$G12 firing + pending rules" jtest "$G12/api/prometheus/grafana/api/v1/rules" "$GRAFANA_RULES_READY" "$TOK12"
wait_for "$G11 firing + pending rules" jtest "$G11/api/prometheus/grafana/api/v1/rules" "$GRAFANA_RULES_READY" "$TOK11"
wait_for "$G13 firing + pending rules" jtest "$G13/api/prometheus/grafana/api/v1/rules" "$GRAFANA_RULES_READY" "$TOK13"
wait_for "loki streams" jtest "$LOKI/loki/api/v1/query?query=$(enc 'count(count_over_time({job="loggen"}[5m]))')" \
	'(.data.result[0].value[1] | tonumber) >= 5'
wait_for "tempo traces" jtest "$TEMPO/api/search?q=$(enc '{resource.service.name="payments"}')&limit=5" '.traces | length >= 1'

NOW=$(date +%s)
START=$((NOW - 900))
END=$NOW
NS_START=${START}000000000
NS_END=${END}000000000

# A trace that exists in Tempo, used both directly and through Grafana. Search results come from
# completed traces, so the id is fetchable by the time we ask for it.
TRACE_ID=$(curl -fsS "$TEMPO/api/search?q=$(enc '{resource.service.name="payments"}')&limit=1&start=$START&end=$END" | jq -r '.traces[0].traceID')
[ -n "$TRACE_ID" ] && [ "$TRACE_ID" != null ] || die "no trace id from Tempo search"

# ---------------------------------------------------------------------------------------------
# Prometheus (3.x and 2.53 LTS)

capture_prometheus() {
	base=$1
	ver=$(curl -fsS "$base/api/v1/status/buildinfo" | jq -r '.data.version')
	use prometheus "$ver" "$base"
	log "prometheus $ver ($base)"
	get buildinfo /api/v1/status/buildinfo
	get flags /api/v1/status/flags
	get runtimeinfo /api/v1/status/runtimeinfo
	get tsdb /api/v1/status/tsdb
	get tsdb_limit "/api/v1/status/tsdb?limit=5"
	get config /api/v1/status/config
	get walreplay /api/v1/status/walreplay
	get query_vector "/api/v1/query?query=up&time=$END"
	get query_scalar "/api/v1/query?query=$(enc 'scalar(sum(up))')&time=$END"
	# A fractional sample: Grafana's query_result() text carries it as Prometheus wrote it.
	get query_vector_fraction "/api/v1/query?query=$(enc 'vector(time())')&time=$END.125"
	get query_string "/api/v1/query?query=$(enc '"tern"')&time=$END"
	get query_matrix "/api/v1/query?query=$(enc 'up{job="node"}[1m]')&time=$END"
	get query_empty "/api/v1/query?query=tern_nonexistent_metric&time=$END"
	get query_error_parse "/api/v1/query?query=$(enc 'sum(rate(up[5m])')&time=$END"
	get query_error_exec "/api/v1/query?query=$(enc 'up * on () up')&time=$END"
	# PromQL annotations: Prometheus 3 returns `infos` and `warnings`, 2.53 only `warnings`.
	get query_info "/api/v1/query?query=$(enc 'rate(node_load1[5m])')&time=$END"
	get query_warning "/api/v1/query?query=$(enc 'histogram_quantile(0.9, rate(node_cpu_seconds_total[5m]))')&time=$END"
	# Form-encoded POST is what Grafana sends (datasource httpMethod: POST).
	req query_post POST /api/v1/query "query=$(enc 'sum by (job) (up)')&time=$END" application/json \
		application/x-www-form-urlencoded
	rng="start=$START&end=$END&step=15"
	get query_range_multi "/api/v1/query_range?query=$(enc 'rate(node_cpu_seconds_total{mode=~"user|system|idle"}[1m])')&$rng"
	get query_range_empty "/api/v1/query_range?query=tern_nonexistent_metric&$rng"
	get query_range_nan_inf "/api/v1/query_range?query=$(enc 'label_replace(vector(0/0), "kind", "nan", "", "") or label_replace(vector(1/0), "kind", "inf", "", "") or label_replace(vector(-1/0), "kind", "neginf", "", "")')&$rng"
	get query_range_gaps "/api/v1/query_range?query=$(enc 'vector(1) and on () (floor(vector(time()) / 60) % 2 == 0)')&$rng"
	get query_range_down_target "/api/v1/query_range?query=$(enc 'up{job=~"down|node"}')&$rng"
	get query_range_error_resolution "/api/v1/query_range?query=up&start=$((END - 7 * 86400))&end=$END&step=1"
	get labels "/api/v1/labels?start=$START&end=$END"
	get labels_match_http_requests "/api/v1/labels?match%5B%5D=prometheus_http_requests_total&start=$START&end=$END"
	get query_range_http_rate "/api/v1/query_range?query=$(enc 'sum(rate(prometheus_http_requests_total[5m]))')&start=$((END - 1800))&end=$END&step=15"
	get label_values_job "/api/v1/label/job/values?start=$START&end=$END"
	get label_values_name "/api/v1/label/__name__/values?start=$START&end=$END"
	get series "/api/v1/series?match%5B%5D=up&start=$START&end=$END"
	get metadata "/api/v1/metadata?limit=40"
	get metadata_metric "/api/v1/metadata?metric=prometheus_http_requests_total"
	get metadata_limit_per_metric "/api/v1/metadata?limit=5&limit_per_metric=1"
	get targets /api/v1/targets
	get targets_active "/api/v1/targets?state=active"
	get targets_dropped "/api/v1/targets?state=dropped"
	get rules /api/v1/rules
	get rules_alert "/api/v1/rules?type=alert"
	get alerts /api/v1/alerts
	get alertmanagers /api/v1/alertmanagers
	get format_query "/api/v1/format_query?query=$(enc 'sum(rate(prometheus_http_requests_total{handler="/api/v1/query"}[5m]))by(job)')"
	get parse_query "/api/v1/parse_query?query=$(enc 'sum by (job) (rate(up[5m]))')"
	get query_exemplars "/api/v1/query_exemplars?query=traces_spanmetrics_latency_bucket&start=$START&end=$END"
}

capture_prometheus "$P3"
capture_prometheus "$P2"

# ---------------------------------------------------------------------------------------------
# Grafana (12 and 13 with image renderer, 11 without)

ds_query() {
	# ds_query NAME QUERIES_JSON [FROM [TO]]
	req "$1" POST /api/ds/query "{\"queries\":$2,\"from\":\"${3:-now-15m}\",\"to\":\"${4:-now}\"}"
}

capture_grafana() {
	base=$1
	tok=$2
	ver=$(curl -fsS "$base/api/health" | jq -r '.version')
	use grafana "$ver" "$base" "$tok"
	log "grafana $ver ($base)"
	TOKEN_FILE=
	get health /api/health
	get user_unauthorized /api/user
	# A syntactically plausible but unknown token (no glsa_ prefix, so the leak scan stays meaningful).
	TOKEN_FILE=$TMP/invalid.token
	printf 'invalid-token-for-fixtures' >"$TOKEN_FILE"
	get user_bad_token /api/user
	TOKEN_FILE=$tok
	get frontend_settings /api/frontend/settings
	# Grafana 13's OpenFeature flags as its frontend evaluates them (OFREP at the app root, context
	# targetingKey = namespace plus openFeatureContext); 11 and 12 have no such flags.
	if [ "${ver%%.*}" -ge 13 ]; then
		req ofrep_table_auto_column_widths POST /ofrep/v1/evaluate/flags/table.autoColumnWidths \
			"$(jq -c '{context: ({targetingKey: .namespace} + .openFeatureContext)}' "$LAST")"
	fi
	get user /api/user
	get org /api/org
	get search "/api/search?type=dash-db"
	get search_query "/api/search?query=$(enc 'Tern Pan')&type=dash-db"
	get search_folders "/api/search?type=dash-folder"
	get folders /api/folders
	for f in "$ROOT"/dev/grafana/dashboards/*.json; do
		uid=$(jq -r '.uid' "$f")
		get "dashboard_$(printf '%s' "$uid" | tr '-' '_')" "/api/dashboards/uid/$uid"
	done
	# Schema v2 dashboards (seeded on 13+ by scripts/stack.sh): the v1 view /api/dashboards/uid serves,
	# and the stored v2 resource.
	for f in "$ROOT"/dev/grafana/dashboards-v2/*.json; do
		name=$(jq -r '.metadata.name' "$f")
		v2path=/apis/dashboard.grafana.app/v2/namespaces/default/dashboards/$name
		auth_conf | curl -fsS -K - -o /dev/null --max-time 10 "$BASE$v2path" 2>/dev/null || continue
		id=$(printf '%s' "$name" | tr '-' '_')
		get "dashboard_$id" "/api/dashboards/uid/$name"
		get "dashboard_v2_$id" "$v2path"
	done
	get dashboard_missing /api/dashboards/uid/tern-no-such-dashboard
	get library_element /api/library-elements/tern-lib-up
	get datasources /api/datasources
	get datasource_prom3 /api/datasources/uid/prom3

	ds_query ds_query_prom_range '[{"refId":"A","datasource":{"type":"prometheus","uid":"prom3"},"expr":"sum by (mode) (rate(node_cpu_seconds_total[1m]))","legendFormat":"{{mode}}","range":true,"instant":false,"intervalMs":15000,"maxDataPoints":200},{"refId":"B","datasource":{"type":"prometheus","uid":"prom3"},"expr":"sum(up)","range":true,"instant":false,"intervalMs":15000,"maxDataPoints":200}]'
	ds_query ds_query_prom_instant '[{"refId":"A","datasource":{"type":"prometheus","uid":"prom3"},"expr":"up","range":false,"instant":true,"intervalMs":15000,"maxDataPoints":200}]'
	# query_result(1 - $flag) with flag = 1: a scalar answer (resultType "scalar").
	ds_query ds_query_prom_scalar '[{"refId":"A","datasource":{"type":"prometheus","uid":"prom3"},"expr":"1 - 1","range":false,"instant":true,"intervalMs":15000,"maxDataPoints":200}]'
	ds_query ds_query_prom_table '[{"refId":"A","datasource":{"type":"prometheus","uid":"prom3"},"expr":"up","format":"table","range":false,"instant":true,"intervalMs":15000,"maxDataPoints":200}]'
	ds_query ds_query_prom_exemplars '[{"refId":"A","datasource":{"type":"prometheus","uid":"prom3"},"expr":"histogram_quantile(0.95, sum by (le, service) (rate(traces_spanmetrics_latency_bucket[1m])))","legendFormat":"{{service}}","range":true,"instant":false,"exemplar":true,"intervalMs":15000,"maxDataPoints":200}]'
	ds_query ds_query_prom_heatmap '[{"refId":"A","datasource":{"type":"prometheus","uid":"prom3"},"expr":"sum by (le) (increase(traces_spanmetrics_latency_bucket[1m]))","format":"heatmap","legendFormat":"{{le}}","range":true,"instant":false,"intervalMs":15000,"maxDataPoints":200}]'
	ds_query ds_query_prom_error '[{"refId":"A","datasource":{"type":"prometheus","uid":"prom3"},"expr":"sum(rate(up[1m])","range":true,"instant":false,"intervalMs":15000,"maxDataPoints":200}]'
	# JSON has no NaN/Inf: Grafana sends null and lists the indices in data.entities.
	ds_query ds_query_prom_nan_inf '[{"refId":"A","datasource":{"type":"prometheus","uid":"prom3"},"expr":"label_replace(vector(0/0), \"kind\", \"nan\", \"\", \"\") or label_replace(vector(1/0), \"kind\", \"inf\", \"\", \"\") or label_replace(vector(-1/0), \"kind\", \"neginf\", \"\", \"\")","range":true,"instant":false,"intervalMs":60000,"maxDataPoints":20}]' now-5m
	ds_query ds_query_prom2_range '[{"refId":"A","datasource":{"type":"prometheus","uid":"prom2"},"expr":"sum by (job) (up)","legendFormat":"{{job}}","range":true,"instant":false,"intervalMs":15000,"maxDataPoints":200}]'
	ds_query ds_query_loki_logs '[{"refId":"A","datasource":{"type":"loki","uid":"loki"},"expr":"{job=\"loggen\"}","queryType":"range","maxLines":50,"direction":"backward"}]' now-5m
	ds_query ds_query_loki_metric '[{"refId":"A","datasource":{"type":"loki","uid":"loki"},"expr":"sum by (level) (count_over_time({job=\"loggen\"}[1m]))","legendFormat":"{{level}}","queryType":"range","intervalMs":60000,"maxDataPoints":200}]'
	# Trace by id is queryType "traceId"; a TraceQL query that is only an id fails as a search.
	ds_query ds_query_tempo_trace "[{\"refId\":\"A\",\"datasource\":{\"type\":\"tempo\",\"uid\":\"tempo\"},\"queryType\":\"traceId\",\"query\":\"$TRACE_ID\"}]"
	# Grafana 12 answers TraceQL search here; Grafana 11 fails (its UI searches via the datasource proxy).
	ds_query ds_query_tempo_search '[{"refId":"A","datasource":{"type":"tempo","uid":"tempo"},"queryType":"traceql","query":"{resource.service.name=\"payments\"}","limit":20,"tableType":"traces"}]'

	get ds_proxy_prom_targets /api/datasources/proxy/uid/prom3/api/v1/targets
	for s in tsdb buildinfo flags runtimeinfo config; do
		get "ds_proxy_prom_$s" "/api/datasources/proxy/uid/prom3/api/v1/status/$s"
	done
	get ds_proxy_prom_query "/api/datasources/proxy/uid/prom3/api/v1/query?query=up"
	get ds_resource_prom_labels "/api/datasources/uid/prom3/resources/api/v1/labels?start=$START&end=$END"
	get ds_resource_prom_label_values "/api/datasources/uid/prom3/resources/api/v1/label/job/values?start=$START&end=$END"
	get ds_proxy_prom_labels "/api/datasources/proxy/uid/prom3/api/v1/labels?start=$START&end=$END"
	get ds_proxy_prom_label_values "/api/datasources/proxy/uid/prom3/api/v1/label/job/values?start=$START&end=$END"
	# tern-pub-vars: the series query of a variable (Grafana's classic query fallback) and Loki's label
	# lists as its variables read them, all through the datasource proxy.
	get ds_proxy_prom_series "/api/datasources/proxy/uid/prom3/api/v1/series?match%5B%5D=$(enc 'up{job=~"node"}')&start=$START&end=$END"
	get ds_proxy_prom_series_error "/api/datasources/proxy/uid/prom3/api/v1/series?match%5B%5D=$(enc 'sum(up)')&start=$START&end=$END"
	get ds_proxy_loki_labels "/api/datasources/proxy/uid/loki/loki/api/v1/labels?start=$NS_START&end=$NS_END"
	get ds_proxy_loki_label_values_app "/api/datasources/proxy/uid/loki/loki/api/v1/label/app/values?start=$NS_START&end=$NS_END"
	get ds_proxy_loki_label_values_level "/api/datasources/proxy/uid/loki/loki/api/v1/label/level/values?start=$NS_START&end=$NS_END&query=$(enc '{app="checkout"}')"
	get ds_proxy_prom_metadata "/api/datasources/proxy/uid/prom3/api/v1/metadata?limit=5&limit_per_metric=1"
	get ds_proxy_prom_query_error "/api/datasources/proxy/uid/prom3/api/v1/query?query=$(enc 'sum(rate(up[5m])')"
	get ds_proxy_tempo_search "/api/datasources/proxy/uid/tempo/api/search?q=$(enc '{resource.service.name="payments"}')&limit=10&start=$START&end=$END"
	get ds_proxy_tempo_trace "/api/datasources/proxy/uid/tempo/api/traces/$TRACE_ID"

	req render_d_solo GET "/render/d-solo/tern-panels/tern-panels?orgId=1&panelId=2&width=1000&height=500&from=now-1h&to=now&tz=UTC" "" '*/*'

	get alerting_prom_rules /api/prometheus/grafana/api/v1/rules
	get alerting_prom_alerts /api/prometheus/grafana/api/v1/alerts
	get alerting_ds_prom_rules /api/prometheus/prom3/api/v1/rules
	get alerting_ruler_rules /api/ruler/grafana/api/v1/rules
	get alerting_provisioning_rules /api/v1/provisioning/alert-rules
	get alerting_am_alerts /api/alertmanager/grafana/api/v2/alerts
	get alerting_am_alert_groups /api/alertmanager/grafana/api/v2/alerts/groups
	get alerting_am_silences /api/alertmanager/grafana/api/v2/silences
	get alerting_ext_am_alerts /api/alertmanager/alertmanager/api/v2/alerts

	get annotations "/api/annotations?limit=50"
	get annotations_dashboard "/api/annotations?dashboardUID=tern-panels&limit=50"
	req annotation_create POST /api/annotations \
		"{\"dashboardUID\":\"tern-panels\",\"panelId\":2,\"time\":$((NOW * 1000)),\"tags\":[\"tern-capture\",\"deploy\"],\"text\":\"kubectl apply -f deploy.yaml\"}"
	aid=$(jq -r '.id // empty' "$LAST")
	[ -n "$aid" ] && req annotation_delete DELETE "/api/annotations/$aid"

	body="{\"matchers\":[{\"name\":\"alertname\",\"value\":\"TernGrafanaAlwaysFiring\",\"isRegex\":false,\"isEqual\":true}],\"startsAt\":\"$(iso "$NOW")\",\"endsAt\":\"$(iso $((NOW + 3600)))\",\"createdBy\":\"tern-grafana capture\",\"comment\":\"Fixture capture silence\"}"
	req alerting_am_silence_create POST /api/alertmanager/grafana/api/v2/silences "$body"
	sid=$(jq -r '.silenceID // .id // empty' "$LAST")
	if [ -n "$sid" ]; then
		sleep 2
		get alerting_am_silences_active /api/alertmanager/grafana/api/v2/silences
		get alerting_am_alerts_silenced "/api/alertmanager/grafana/api/v2/alerts?silenced=true"
		req alerting_am_silence_expire DELETE "/api/alertmanager/grafana/api/v2/silence/$sid"
	fi
}

# capture_all_panels: fixtures for dashboard tern-all-panels (one panel per panel type). The dashboard
# itself is captured with the other provisioned dashboards above.
capture_all_panels() {
	dash=$ROOT/dev/grafana/dashboards/tern-all-panels.json
	# Grafana 12 enables the newGauge feature toggle here (dev/compose.yml); the older
	# frontend_settings fixture predates it, the TestData datasource and the clock panel.
	get frontend_settings_all_panels /api/frontend/settings
	get plugin_clock_panel /api/plugins/grafana-clock-panel/settings
	# Each panel's /api/ds/query exactly as the frontend builds it (scripts/fixtures/panel_query.jq):
	# panel time overrides applied, absolute epoch-ms range, intervalMs and maxDataPoints per target.
	# Panels the frontend sends no query for (no targets, empty expressions) get no fixture.
	for pid in $(jq -r '.panels[].id' "$dash"); do
		body=$(jq -c --argjson pid "$pid" --argjson now "$((NOW * 1000))" --arg trace_id "$TRACE_ID" \
			-f "$ROOT/scripts/fixtures/panel_query.jq" "$dash")
		[ -z "$body" ] || req "ds_query_all_panels_$pid" POST /api/ds/query "$body"
	done
	# dashlist: starred, recently viewed (the frontend resolves its impressions by uid), tag filter.
	get search_starred "/api/search?starred=true&limit=10"
	get search_recent "/api/search?dashboardUIDs=tern-all-panels&dashboardUIDs=tern-panels&limit=10"
	get search_tag "/api/search?tag=fixtures&type=dash-db&limit=10"
	get search_query_tag "/api/search?query=$(enc 'Tern')&tag=all-panels&type=dash-db&limit=10"
	# tern-pub-grid's "dashboards" dashboard link: every dashboard tagged tern.
	get search_tag_tern "/api/search?type=dash-db&tag=tern&limit=100"
	# annolist: by tag, only this dashboard, only in the time range.
	get annotations_annolist "/api/annotations?tags=tern-seed&limit=10&type=annotation"
	get annotations_annolist_dashboard "/api/annotations?dashboardUID=tern-all-panels&limit=10&type=annotation"
	get annotations_annolist_range "/api/annotations?tags=tern-seed&limit=10&type=annotation&from=$(((NOW - 3600) * 1000))&to=$((NOW * 1000))"
	# alertlist: Grafana-managed rules with their instances.
	get alertlist_rules "/api/prometheus/grafana/api/v1/rules?limit_alerts=20"
	# news: the static RSS feed Grafana serves same-origin (dev/grafana/news/feed.xml).
	req news_feed GET /public/tern-news/feed.xml "" 'application/rss+xml, application/xml, text/xml, */*'
}

# capture_sql: dashboard tern-sql (dev/postgres, a server-side expression, a -- Dashboard -- panel).
# Each panel's /api/ds/query as Grafana 12.4's frontend sends it, written out here rather than derived
# (they are what Tern's query builder is checked against):
# - SqlDatasource.applyTemplateVariables keeps refId, datasource, rawSql and format; rawSql has the
#   variables interpolated with the SQL quoting ($service and $team are multi-value: quoted lists;
#   $region is a textbox: quotes doubled) and $__interval with the request's interval; $__timeFilter and
#   the other macros are left to the backend. DataSourceWithBackend adds intervalMs and maxDataPoints
#   (and the deprecated datasourceId, not sent here).
# - With an expression the expression datasource sends every target, the hidden one too, each through
#   its datasource's interpolateVariablesInQueries (SQL: the whole target, rawQuery true); expression
#   targets go as written with Grafana's expression datasource reference.
# - Range now-1h; maxDataPoints gridPos.w * 80 as in panel_query.jq. intervalMs is calculateInterval's 5s
#   raised to the panel datasource's interval, SqlDatasource's default 1m (60000); panel 5 runs on
#   -- Mixed --, which has none: 5000 ("5s"). Checked against the requests Grafana 11.6, 12.4 and 13.3
#   frontends send for this dashboard.
# Panel 6 (-- Dashboard --) reuses panel 4's results: the frontend sends no query for it.
capture_sql() {
	get frontend_settings_sql /api/frontend/settings
	to=$((NOW * 1000))
	from=$((to - 3600000))
	pg='{"type":"grafana-postgresql-datasource","uid":"postgres"}'
	sql_req() {
		# sql_req PID QUERIES_JSON
		req "ds_query_sql_$1" POST /api/ds/query "$(jq -cn --argjson q "$2" --arg f "$from" --arg t "$to" \
			'{queries: $q, from: $f, to: $t}')"
	}
	sql_req 1 "$(jq -cn --argjson ds "$pg" '[{refId: "A", datasource: $ds,
		rawSql: "SELECT $__timeGroupAlias(time, 1m), service AS metric, avg(rps) AS rps\nFROM service_load\nWHERE $__timeFilter(time) AND service IN ('"'"'frontend'"'"','"'"'checkout'"'"')\nGROUP BY 1, 2\nORDER BY 1",
		format: "time_series", intervalMs: 60000, maxDataPoints: 960}]')"
	sql_req 2 "$(jq -cn --argjson ds "$pg" '[{refId: "A", datasource: $ds,
		rawSql: "SELECT $__timeGroupAlias(time, '"'"'5m'"'"'),\n  avg(rps) FILTER (WHERE service = '"'"'frontend'"'"') AS frontend,\n  avg(rps) FILTER (WHERE service = '"'"'checkout'"'"') AS checkout\nFROM service_load\nWHERE $__timeFilter(time)\nGROUP BY 1\nORDER BY 1",
		format: "table", intervalMs: 60000, maxDataPoints: 960}]')"
	sql_req 3 "$(jq -cn --argjson ds "$pg" '[{refId: "A", datasource: $ds,
		rawSql: "SELECT team, avg(error_rate) AS error_rate\nFROM services\nWHERE team IN ('"'"'web'"'"','"'"'payments'"'"') AND region <> '"'"'ap'"'"'\nGROUP BY team\nORDER BY team",
		format: "table", intervalMs: 60000, maxDataPoints: 640}]')"
	sql_req 4 "$(jq -cn --argjson ds "$pg" '[{refId: "A", datasource: $ds,
		rawSql: "SELECT name, team, region, replicas, error_rate\nFROM services\nORDER BY name",
		format: "table", intervalMs: 60000, maxDataPoints: 640}]')"
	sql_req 5 "$(jq -cn --argjson ds "$pg" '[{refId: "A", datasource: $ds, editorMode: "code", format: "table",
		hide: true, rawQuery: true, rawSql: "SELECT sum(replicas)::float8 AS replicas\nFROM services",
		intervalMs: 5000, maxDataPoints: 640},
		{refId: "B", datasource: {type: "__expr__", uid: "__expr__", name: "Expression"}, type: "math",
		expression: "$A * 2"}]')"
	sql_req 7 "$(jq -cn --argjson ds "$pg" '[{refId: "A", datasource: $ds,
		rawSql: "SELECT time, service, rps\nFROM service_load\nWHERE $__timeFilter(time) AND service IN ('"'"'frontend'"'"','"'"'checkout'"'"')\nORDER BY 1",
		format: "table", intervalMs: 60000, maxDataPoints: 960}]')"
}

# capture_cells: fixtures for dashboard tern-cells (table cell types over TestData CSV), each panel's
# /api/ds/query as the frontend builds it (scripts/fixtures/panel_query.jq).
capture_cells() {
	dash=$ROOT/dev/grafana/dashboards/tern-cells.json
	for pid in $(jq -r '.panels[].id' "$dash"); do
		body=$(jq -c --argjson pid "$pid" --argjson now "$((NOW * 1000))" --arg trace_id "$TRACE_ID" \
			-f "$ROOT/scripts/fixtures/panel_query.jq" "$dash")
		[ -z "$body" ] || req "ds_query_cells_$pid" POST /api/ds/query "$body"
	done
}

# capture_stat_fidelity: fixtures for dashboard tern-stat-fidelity (stat colors, untitled and
# multi-value stats, narrow values), each panel's /api/ds/query as the frontend builds it.
capture_stat_fidelity() {
	dash=$ROOT/dev/grafana/dashboards/tern-stat-fidelity.json
	for pid in $(jq -r '.panels[].id' "$dash"); do
		body=$(jq -c --argjson pid "$pid" --argjson now "$((NOW * 1000))" --arg trace_id "$TRACE_ID" \
			-f "$ROOT/scripts/fixtures/panel_query.jq" "$dash")
		[ -z "$body" ] || req "ds_query_stat_fidelity_$pid" POST /api/ds/query "$body"
	done
}

# capture_pub_gauges: fixtures for dashboard tern-pub-gauges (synthetic repro of public dashboards'
# small bar gauges, two-row stats and a 13.0 gauge), each panel's /api/ds/query as the frontend builds it.
capture_pub_gauges() {
	dash=$ROOT/dev/grafana/dashboards/tern-pub-gauges.json
	for pid in $(jq -r '.panels[].id' "$dash"); do
		body=$(jq -c --argjson pid "$pid" --argjson now "$((NOW * 1000))" --arg trace_id "$TRACE_ID" \
			-f "$ROOT/scripts/fixtures/panel_query.jq" "$dash")
		[ -z "$body" ] || req "ds_query_pub_gauges_$pid" POST /api/ds/query "$body"
	done
}

# capture_pub_ts: fixtures for dashboard tern-pub-ts (synthetic repro of public dashboards' time series
# and tables), each panel's /api/ds/query as the frontend builds it.
capture_pub_ts() {
	dash=$ROOT/dev/grafana/dashboards/tern-pub-ts.json
	for pid in $(jq -r '.panels[].id' "$dash"); do
		body=$(jq -c --argjson pid "$pid" --argjson now "$((NOW * 1000))" --arg trace_id "$TRACE_ID" \
			-f "$ROOT/scripts/fixtures/panel_query.jq" "$dash")
		[ -z "$body" ] || req "ds_query_pub_ts_$pid" POST /api/ds/query "$body"
	done
}

# capture_pub_frames: fixtures for dashboard tern-pub-frames (synthetic repro of public dashboards'
# transformations: calculateField defaults, an empty result, targets without refId), each panel's
# /api/ds/query as the frontend builds it.
capture_pub_frames() {
	dash=$ROOT/dev/grafana/dashboards/tern-pub-frames.json
	for pid in $(jq -r '.panels[].id' "$dash"); do
		body=$(jq -c --argjson pid "$pid" --argjson now "$((NOW * 1000))" --arg trace_id "$TRACE_ID" \
			-f "$ROOT/scripts/fixtures/panel_query.jq" "$dash")
		[ -z "$body" ] || req "ds_query_pub_frames_$pid" POST /api/ds/query "$body"
	done
}

# capture_legacy: dashboard tern-legacy (schemaVersion 14, top-level rows), as Grafana itself migrates it
# (12+: the app platform's v1beta1 API answers it at the latest schema; 11.6 has no such API), and each
# panel's /api/ds/query as the frontend builds it from that migrated model.
capture_legacy() {
	v1path=/apis/dashboard.grafana.app/v1beta1/namespaces/default/dashboards/tern-legacy
	auth_conf | curl -fsS -K - -o /dev/null --max-time 10 "$BASE$v1path" 2>/dev/null || return 0
	get dashboard_v1beta1_tern_legacy "$v1path"
	dash=$TMP/tern-legacy-migrated.json
	jq '.spec' "$LAST" >"$dash"
	for pid in $(jq -r '.panels[] | select(.type != "row") | .id' "$dash"); do
		body=$(jq -c --argjson pid "$pid" --argjson now "$((NOW * 1000))" --arg trace_id "$TRACE_ID" \
			-f "$ROOT/scripts/fixtures/panel_query.jq" "$dash")
		[ -z "$body" ] || req "ds_query_tern_legacy_$pid" POST /api/ds/query "$body"
	done
}

# capture_fid2_table: fixtures for dashboard tern-fid2-table (a custom `$__all` all value in titles,
# a newest-first time column, a paginated table with data links and a gradient gauge), each panel's
# /api/ds/query as the frontend builds it.
capture_fid2_table() {
	dash=$ROOT/dev/grafana/dashboards/tern-fid2-table.json
	for pid in $(jq -r '.panels[].id' "$dash"); do
		body=$(jq -c --argjson pid "$pid" --argjson now "$((NOW * 1000))" --arg trace_id "$TRACE_ID" \
			-f "$ROOT/scripts/fixtures/panel_query.jq" "$dash")
		[ -z "$body" ] || req "ds_query_fid2_table_$pid" POST /api/ds/query "$body"
	done
}

# capture_v08_tsbar: fixtures for dashboard tern-v08-tsbar (SQL rows long before the range, a newest-first
# time x bar chart, a stepped series whose first sample precedes the range, integer bars with decimals 0),
# each panel's /api/ds/query as the frontend builds it.
capture_v08_tsbar() {
	dash=$ROOT/dev/grafana/dashboards/tern-v08-tsbar.json
	for pid in $(jq -r '.panels[].id' "$dash"); do
		body=$(jq -c --argjson pid "$pid" --argjson now "$((NOW * 1000))" --arg trace_id "$TRACE_ID" \
			-f "$ROOT/scripts/fixtures/panel_query.jq" "$dash")
		[ -z "$body" ] || req "ds_query_v08_tsbar_$pid" POST /api/ds/query "$body"
	done
}

# capture_v08_pietable: fixtures for dashboard tern-v08-pietable (a Zabbix-like severity donut with fixed
# byName colors and no legend, a narrow table in a wide panel, a wide incident list with fixed-width and
# gauge columns), each panel's /api/ds/query as the frontend builds it.
capture_v08_pietable() {
	dash=$ROOT/dev/grafana/dashboards/tern-v08-pietable.json
	for pid in $(jq -r '.panels[].id' "$dash"); do
		body=$(jq -c --argjson pid "$pid" --argjson now "$((NOW * 1000))" --arg trace_id "$TRACE_ID" \
			-f "$ROOT/scripts/fixtures/panel_query.jq" "$dash")
		[ -z "$body" ] || req "ds_query_v08_pietable_$pid" POST /api/ds/query "$body"
	done
}

# capture_json_api: dashboard tern-s4-json's JSON API (marcusolsson-json-datasource) requests. The plugin
# has no backend: its frontend GETs the datasource proxy URL plus the target's urlPath, then the target's
# params and the datasource's jsonData.queryParams (each encodeURIComponent'ed; the dev values need no
# escaping, so queryParams go as provisioned). They carry a fake appid, scrubbed from every fixture below.
capture_json_api() {
	get s4_json_frontend_settings /api/frontend/settings
	qp() {
		auth_conf | curl -fsS -K - --max-time 10 "$BASE/api/datasources/uid/$1" | jq -r '.jsonData.queryParams // ""'
	}
	dallas=$(qp json-dallas)
	api=$(qp json-api)
	proxy=/api/datasources/proxy/uid
	get s4_json_dallas "$proxy/json-dallas?$dallas"
	get s4_json_cities "$proxy/json-api/cities.json?$api"
	get s4_json_city_chicago "$proxy/json-api/weather-chicago.json?$api"
	# Panel 6: params from/to ($__unixEpochFrom/To()) and start ($__isoFrom()) over the dashboard's range.
	get s4_json_forecast_params \
		"$proxy/json-api/forecast.json?from=1762678800&to=1762732800&start=2025-11-09T09%3A00%3A00.000Z&$api"
	get s4_json_forecast "$proxy/json-api/forecast.json?$api"
	get s4_json_missing "$proxy/json-api/missing.json?$api"
	req s4_json_post POST "$proxy/json-api/cities.json?$api" '{"query":"cities"}'
	get s4_json_unknown_datasource "$proxy/json-no-such-uid"
}

# capture_zabbix: dashboard tern-s4-zabbix on the opt-in Zabbix profile (skipped while it is down), as
# grafana/<version>/zabbix<major><minor>_<name> (zabbix80_ for Zabbix 8.0.x), so recordings of several
# Zabbix versions sit side by side (tests/lib/zabbix.luau runs every pair).
# Metrics panels 1, 3, 4: their /api/ds/query as the Zabbix plugin's frontend sends it (targets migrated
# to schema 13; the filters hold no variables). Triggers count (stat 5, piechart 6) and problems (7): the
# Zabbix API calls the plugin's browser chains make through resources/zabbix-api for Zabbix 7.0 and later
# (getParamsKeyByVersion: with_hosts, selectHostGroups, proxy `name`), each with the ids of the answers
# before it, as lib/datasources/zabbix_api.luau sends them.
capture_zabbix() {
	zpath=/api/datasources/uid/zabbix/resources/zabbix-api
	zver=$(auth_conf | curl -fsS -K - --max-time 10 -H 'Content-Type: application/json' \
		-d '{"method":"apiinfo.version","params":{}}' "$BASE$zpath" 2>/dev/null | jq -r '.result // empty') || zver=
	if [ -z "$zver" ]; then
		log "  zabbix profile not running (sh scripts/stack.sh zabbix): no Zabbix fixtures"
		return 0
	fi
	zp=zabbix$(printf '%s' "$zver" | sed -n 's/^\([0-9]\)\.\([0-9]\).*/\1\2/p')_
	[ "$zp" != zabbix_ ] || die "unexpected Zabbix version '$zver'"
	zcall() { # zcall NAME METHOD PARAMS_JSON
		req "$zp$1" POST "$zpath" "$(jq -cn --arg m "$2" --argjson p "$3" '{method: $m, params: $p}')"
	}
	dash=$ROOT/dev/grafana/dashboards/tern-s4-zabbix.json
	for pid in 1 3 4; do
		body=$(jq -c --argjson pid "$pid" --argjson now "$((NOW * 1000))" --arg trace_id "" \
			-f "$ROOT/scripts/fixtures/panel_query.jq" "$dash" |
			jq -c '.queries |= map(.datasource.uid = "zabbix" | .schema = 13)')
		req "${zp}ds_query_$pid" POST /api/ds/query "$body"
	done
	zcall version apiinfo.version '{}'
	zcall groups hostgroup.get '{"output":["name","groupid"],"sortfield":"name","with_hosts":true}'
	g_netbox=$(jq -c '[.result[] | select(.name == "Netbox Hosts") | .groupid]' "$LAST")
	g_all=$(jq -c '[.result[].groupid]' "$LAST")
	hosts='{"output":["hostid","name","host"],"sortfield":"name"}'
	zcall hosts_netbox host.get "$(jq -cn --argjson b "$hosts" --argjson g "$g_netbox" '$b + {groupids: $g}')"
	h_netbox=$(jq -c '[.result[].hostid]' "$LAST")
	zcall hosts_all host.get "$(jq -cn --argjson b "$hosts" --argjson g "$g_all" '$b + {groupids: $g}')"
	h_all=$(jq -c '[.result[].hostid]' "$LAST")
	zcall proxies proxy.get '{"output":["proxyid","name"]}'
	zcall users user.get '{"output":["userid","username","name","surname"]}'
	# 7.0 has no proxy `host` any more (the plugin asks for `name`): the API's error answer.
	zcall error_invalid_params proxy.get '{"output":["proxyid","host"]}'
	problems='{"output":"extend","selectAcknowledges":"extend","selectSuppressionData":"extend","selectTags":"extend",
		"source":"0","object":"0","sortfield":["eventid"],"sortorder":"DESC","evaltype":"0"}'
	by_ids='{"output":"extend","expandDescription":true,"expandData":true,"expandComment":true,"expandExpression":true,
		"monitored":true,"skipDependent":true,"selectHostGroups":["name","groupid"],
		"selectHosts":["hostid","name","host","maintenance_status","description","proxyid"],
		"selectItems":["itemid","name","key_","lastvalue","value_type"],"preservekeys":"1"}'
	pc='{"output":"extend","filter":{"value":1},"expandDescription":true,"expandData":true,"expandComment":true,
		"monitored":true,"skipDependent":true,"selectLastEvent":"extend","selectHostGroups":"extend",
		"selectHosts":["host","name"],"selectItems":["name","key_"]}'
	# chain NAME GROUPS HOSTS PROBLEM_EXTRA TRIGGER_FILTER PC_EXTRA: getCProblems (problem.get, the trigger
	# filter, trigger.get by ids, joined in problem order) then getHostPCAlerts.
	chain() {
		zcall "problems_$1" problem.get "$(jq -cn --argjson b "$problems" --argjson g "$2" --argjson x "$4" '$b + {groupids: $g} + $x')"
		ids=$(jq -c --arg f "$5" '[.result[] | select($f == "/.*/" or .name == $f) | .objectid]' "$LAST")
		zcall "triggers_$1" trigger.get "$(jq -cn --argjson b "$by_ids" --argjson ids "$ids" '$b + {triggerids: $ids}')"
		tids=$(jq -c --argjson ids "$ids" '.result as $t | [$ids[] | select(. as $id | $t | type == "object" and has($id))]' "$LAST")
		zcall "pc_$1" trigger.get "$(jq -cn --argjson b "$pc" --argjson h "$3" --argjson t "$tids" --argjson x "$6" \
			'$b + {hostids: $h, triggerids: $t} + $x')"
	}
	# Stat 5: Netbox Hosts, severities 2..5, unacknowledged (no countOutput: counted after the ack filter).
	chain unacked "$g_netbox" "$h_netbox" '{"severities":[2,3,4,5],"acknowledged":false,"limit":1001}' '/.*/' \
		'{"min_severity":2}'
	# Piechart 6: one count per severity over every group; target "Information" has an empty trigger filter,
	# which matches no problem name.
	for s in 0 1 2 3 4 5; do
		sev=$([ "$s" = 0 ] && echo '{}' || echo "{\"severities\":[$s]}")
		filter=$([ "$s" = 1 ] && echo '' || echo '/.*/')
		chain "severity_$s" "$g_all" "$h_all" "$(printf '%s' "$sev" | jq -c '. + {limit: 1001}')" "$filter" \
			"{\"min_severity\":$s,\"countOutput\":true}"
	done
	# Problems 7: target B (legacy tags filter Priority:1, migrated to an Equals problem tag) and A (severities,
	# limit 5), then their triggers by id.
	for t in 'priority|{"recent":false,"tags":[{"tag":"Priority","value":"1","operator":1}],"limit":1001}' \
		'severities|{"recent":false,"severities":[0,2,3,4,5],"limit":5}'; do
		list=${t%%|*}
		zcall "problems_list_$list" problem.get "$(jq -cn --argjson b "$problems" --argjson g "$g_all" --argjson x "${t#*|}" '$b + {groupids: $g} + $x')"
		ids=$(jq -c '[.result[].objectid]' "$LAST")
		zcall "triggers_list_$list" trigger.get "$(jq -cn --argjson b "$by_ids" --argjson ids "$ids" '$b + {triggerids: $ids}')"
	done
}

capture_grafana "$G12" "$TOK12"
capture_all_panels
capture_sql
capture_cells
capture_stat_fidelity
capture_pub_gauges
capture_pub_ts
capture_pub_frames
capture_legacy
capture_fid2_table
capture_v08_tsbar
capture_v08_pietable
capture_json_api
capture_zabbix
capture_grafana "$G11" "$TOK11"
capture_all_panels
capture_sql
capture_cells
capture_stat_fidelity
capture_pub_gauges
capture_pub_ts
capture_pub_frames
capture_legacy
capture_fid2_table
capture_v08_tsbar
capture_v08_pietable
capture_json_api
capture_zabbix
capture_grafana "$G13" "$TOK13"
capture_all_panels
capture_sql
capture_cells
capture_stat_fidelity
capture_pub_gauges
capture_pub_ts
capture_pub_frames
capture_legacy
capture_fid2_table
capture_v08_tsbar
capture_v08_pietable
capture_json_api
capture_zabbix

# ---------------------------------------------------------------------------------------------
# Alertmanager (+ amtool from the same image)

ver=$(curl -fsS "$AM/api/v2/status" | jq -r '.versionInfo.version')
use alertmanager "$ver" "$AM"
log "alertmanager $ver"
get status /api/v2/status
get receivers /api/v2/receivers
get alerts /api/v2/alerts
get alerts_filtered "/api/v2/alerts?filter=$(enc 'severity="critical"')&active=true"
get alert_groups /api/v2/alerts/groups
get silences /api/v2/silences
body="{\"matchers\":[{\"name\":\"alertname\",\"value\":\"TernAlwaysFiring\",\"isRegex\":false,\"isEqual\":true}],\"startsAt\":\"$(iso "$NOW")\",\"endsAt\":\"$(iso $((NOW + 3600)))\",\"createdBy\":\"tern-grafana capture\",\"comment\":\"Fixture capture silence\"}"
req silence_create POST /api/v2/silences "$body"
AM_SID=$(jq -r '.silenceID // empty' "$LAST")
sleep 2
get silences_active /api/v2/silences
[ -n "$AM_SID" ] && get silence "/api/v2/silence/$AM_SID"
get alerts_with_silenced "/api/v2/alerts?silenced=true"
get silence_invalid_id /api/v2/silence/not-a-uuid

ver=$(cli_version alertmanager amtool)
use amtool "$ver" "$AM"
log "amtool $ver"
AMURL=--alertmanager.url=http://alertmanager:9093
cli alert_query alertmanager amtool "$AMURL" alert query
cli alert_query_silenced alertmanager amtool "$AMURL" alert query --silenced
cli alert_query_extended alertmanager amtool "$AMURL" -o extended alert query
cli alert_query_json alertmanager amtool "$AMURL" -o json alert query
cli silence_query alertmanager amtool "$AMURL" silence query
cli silence_query_json alertmanager amtool "$AMURL" -o json silence query
cli silence_query_extended alertmanager amtool "$AMURL" -o extended silence query
cli silence_query_quiet alertmanager amtool "$AMURL" silence query -q
cli alert_query_matcher alertmanager amtool "$AMURL" alert query 'severity=warning'
cli alert_query_bad_matcher alertmanager amtool "$AMURL" alert query 'foo=~('
cli amtool_refused alertmanager amtool --alertmanager.url=http://127.0.0.1:1 alert query
cli check_config alertmanager amtool check-config /etc/alertmanager/alertmanager.yml

use alertmanager "$(curl -fsS "$AM/api/v2/status" | jq -r '.versionInfo.version')" "$AM"
[ -n "$AM_SID" ] && req silence_expire DELETE "/api/v2/silence/$AM_SID"
get silences_after_expire /api/v2/silences

# ---------------------------------------------------------------------------------------------
# promtool (from both Prometheus images, against their own server)

capture_promtool() {
	svc=$1
	ver=$(cli_version "$svc" promtool)
	use promtool "$ver" ""
	log "promtool $ver"
	url=http://$svc:9090
	cli query_instant "$svc" promtool query instant "$url" 'sum by (job) (up)'
	cli query_instant_json "$svc" promtool query instant -o json "$url" 'sum by (job) (up)'
	cli query_range "$svc" promtool query range --start="$((END - 300))" --end="$END" --step=60s "$url" 'sum by (job) (up)'
	cli query_range_json "$svc" promtool query range -o json --start="$((END - 300))" --end="$END" --step=60s "$url" 'sum by (job) (up)'
	cli query_error "$svc" promtool query instant "$url" 'sum(up'
	cli query_refused "$svc" promtool query instant http://127.0.0.1:1 up
	cli query_instant_vector_metric "$svc" promtool query instant "$url" up
	cli query_scalar "$svc" promtool query instant "$url" 'scalar(sum(up))'
	cli query_series "$svc" promtool query series --match=up "$url"
	cli query_series_json "$svc" promtool query series -o json --match=up "$url"
	cli query_labels "$svc" promtool query labels "$url" job
	cli query_labels_json "$svc" promtool query labels -o json "$url" job
	cli check_rules_good "$svc" promtool check rules /etc/prometheus/rules/recording.yml /etc/prometheus/rules/alerts.yml
	cli check_rules_bad "$svc" promtool check rules /etc/prometheus/promtool/rules-bad.yml
	cli check_config "$svc" promtool check config /etc/prometheus/prometheus.yml
	cli test_rules_pass "$svc" promtool test rules /etc/prometheus/promtool/rules-test-pass.yml
	cli test_rules_fail "$svc" promtool test rules /etc/prometheus/promtool/rules-test-fail.yml
}

capture_promtool prometheus3
capture_promtool prometheus2

# ---------------------------------------------------------------------------------------------
# curl (the loggen image, curlimages/curl) against Prometheus 3, as a curl lens sees it.

ver=$(cli_version loggen curl)
use curl "$ver" ""
log "curl $ver"
cli prom_include_error loggen curl -si 'http://prometheus3:9090/api/v1/query?query=sum(rate(up%5B5m%5D)'
cli prom_verbose loggen curl -sv 'http://prometheus3:9090/api/v1/query?query=up'
cli prom_writeout loggen curl -s -w '%{http_code}' 'http://prometheus3:9090/api/v1/query?query=up'

# ---------------------------------------------------------------------------------------------
# Loki (+ logcli)

ver=$(curl -fsS "$LOKI/loki/api/v1/status/buildinfo" | jq -r '.version')
use loki "$ver" "$LOKI"
log "loki $ver"
lr="start=$NS_START&end=$NS_END"
get buildinfo /loki/api/v1/status/buildinfo
get labels "/loki/api/v1/labels?$lr"
get label_values_level "/loki/api/v1/label/level/values?$lr"
get label_values_app "/loki/api/v1/label/app/values?$lr"
get series "/loki/api/v1/series?match%5B%5D=$(enc '{job="loggen"}')&$lr"
get query_range_streams "/loki/api/v1/query_range?query=$(enc '{job="loggen"}')&limit=50&$lr"
get query_range_streams_forward "/loki/api/v1/query_range?query=$(enc '{app="payments"}')&limit=20&direction=forward&$lr"
get query_range_streams_json "/loki/api/v1/query_range?query=$(enc '{app="payments", level="warn"} | json')&limit=20&$lr"
get query_range_streams_logfmt "/loki/api/v1/query_range?query=$(enc '{app="checkout"} | logfmt | duration_ms > 400')&limit=20&$lr"
# Categorized labels: data.encodingFlags plus a third element {structuredMetadata, parsed} per entry.
EXTRA_HEADER='X-Loki-Response-Encoding-Flags: categorize-labels'
get query_range_streams_categorized "/loki/api/v1/query_range?query=$(enc '{app="checkout"} | logfmt')&limit=20&$lr"
EXTRA_HEADER=
get query_range_matrix "/loki/api/v1/query_range?query=$(enc 'sum by (level) (count_over_time({job="loggen"}[1m]))')&step=60&$lr"
get query_vector "/loki/api/v1/query?query=$(enc 'sum by (app) (count_over_time({job="loggen"}[5m]))')&time=$NS_END"
get query_error "/loki/api/v1/query_range?query=$(enc '{job="loggen"')&$lr"
get index_volume "/loki/api/v1/index/volume?query=$(enc '{job="loggen"}')&$lr"
get index_volume_range "/loki/api/v1/index/volume_range?query=$(enc '{job="loggen"}')&step=60&$lr"
get index_stats "/loki/api/v1/index/stats?query=$(enc '{job="loggen"}')&$lr"
# Prometheus-only endpoints asked of Loki: the "unsupported endpoint" shape.
get targets_404 /api/v1/targets
get status_tsdb_404 /api/v1/status/tsdb

ver=$(cli_version logcli logcli)
use logcli "$ver" ""
log "logcli $ver"
cli query logcli logcli query --quiet --limit=20 --since=10m '{job="loggen"}'
cli query_jsonl logcli logcli query --quiet --limit=20 --since=10m --output=jsonl '{job="loggen"}'
cli query_raw logcli logcli query --quiet --limit=20 --since=10m --output=raw '{app="payments"}'
cli query_metric logcli logcli query --quiet --since=10m 'sum by (level) (count_over_time({job="loggen"}[5m]))'
cli labels logcli logcli labels --quiet --since=10m
cli series logcli logcli series --quiet --since=10m '{job="loggen"}'
# Without --quiet, stderr carries the request URL and "Common labels:".
cli query_meta logcli logcli query --limit=5 --since=10m '{job="loggen"}'
cli query_parse_error logcli logcli query --quiet --since=10m '{job="loggen"'
cli query_refused logcli logcli --addr=http://127.0.0.1:1 query --quiet --since=10m '{job="loggen"}'
cli query_no_labels logcli logcli query --quiet --limit=5 --since=10m --no-labels '{job="loggen"}'

# ---------------------------------------------------------------------------------------------
# Tempo

ver=$(curl -fsS "$TEMPO/api/status/buildinfo" | jq -r '.version')
use tempo "$ver" "$TEMPO"
log "tempo $ver"
get buildinfo /api/status/buildinfo
get echo /api/echo
get search "/api/search?q=$(enc '{resource.service.name="frontend"}')&limit=10&start=$START&end=$END"
get search_errors "/api/search?q=$(enc '{status=error}')&limit=10&start=$START&end=$END"
get search_error "/api/search?q=$(enc '{ resource.service.name = ')&start=$START&end=$END"
get search_tags /api/search/tags
get search_tags_v2 /api/v2/search/tags
get search_tag_values_v2 /api/v2/search/tag/resource.service.name/values
get trace "/api/traces/$TRACE_ID"
get trace_v2 "/api/v2/traces/$TRACE_ID"
get trace_not_found /api/traces/0000000000000000000000000000beef
get metrics_query_range "/api/metrics/query_range?q=$(enc '{} | rate() by (resource.service.name)')&start=$START&end=$END&step=60s"

# ---------------------------------------------------------------------------------------------
# Scrub, verify, install.

log "scrubbing"
find "$TMP/out" -type f ! -name '*.png' | while IFS= read -r f; do
	sed -E -e 's/glsa_[A-Za-z0-9_]+/<redacted>/g' -e 's/tern-fake-appid[A-Za-z0-9-]*/redacted-appid/g' "$f" >"$f.scrub" &&
		mv "$f.scrub" "$f"
done
leaks=$(grep -rIil -e 'glsa_' -e 'authorization' -e 'bearer ' -e 'set-cookie' -e 'grafana_session' -e 'tern-fake-appid' \
	"$TMP/out" "$ROWS" || true)
for tf in "$TOK12" "$TOK11" "$TOK13"; do
	more=$(grep -rlF -f "$tf" "$TMP/out" || true)
	leaks="$leaks $more"
done
leaks=$(printf '%s' "$leaks" | tr -s ' \n' '  ' | sed 's/^ *//; s/ *$//')
[ -z "$leaks" ] || die "refusing to install: credential-like content in: $leaks"

# Install. A row's primary file (response body or CLI stdout) decides for its companions
# (<name>.request.json|txt and <name>.stderr), so a request never pairs with another run's response.
wants() {
	[ ! -e "$OUT/$1" ] && return 0
	[ -n "$REFRESH" ] || return 1
	# shellcheck disable=SC2254 # PATTERN is a glob on purpose
	case $1 in
	$REFRESH) return 0 ;;
	esac
	return 1
}
# Dashboards imported by scripts/public-dashboards.py (folder uid "public") are not ours to commit; they
# show up in the search and folder answers.
public=
while IFS="$(printf '\t')" read -r path _; do
	wants "$path" || continue
	case $path in *.json) ;; *) continue ;; esac
	if grep -qE '"(folderUid|uid)": ?"public"' "$TMP/out/$path"; then
		public="$public $path"
	fi
done <"$ROWS"
[ -z "$public" ] || die "refusing to install: public dashboards in:$public; run 'python3 scripts/public-dashboards.py remove' and capture again"
mkdir -p "$OUT"
WRITTEN=$TMP/written
: >"$WRITTEN"
while IFS="$(printf '\t')" read -r path _ _ _ _ _ request; do
	wants "$path" || continue
	mkdir -p "$(dirname "$OUT/$path")"
	cp "$TMP/out/$path" "$OUT/$path"
	if [ "$request" != - ]; then
		cp "$TMP/out/$request" "$OUT/$request"
	fi
	stderr=${path%.*}.stderr
	if [ -f "$TMP/out/$stderr" ]; then
		cp "$TMP/out/$stderr" "$OUT/$stderr"
	else
		rm -f "$OUT/$stderr"
	fi
	printf '%s\n' "$path" >>"$WRITTEN"
done <"$ROWS"

if [ -s "$WRITTEN" ]; then
	{
		printf 'path\tmethod\turl\tstatus\tcaptured_at\tserver_version\trequest\n'
		{
			if [ -f "$MANIFEST" ]; then
				# Keep every row whose file this run did not write.
				awk -F '\t' -v written="$WRITTEN" '
					BEGIN { while ((getline p < written) > 0) w[p] = 1 }
					NR == 1 { next }
					!($1 in w) { print }
				' "$MANIFEST"
			fi
			awk -F '\t' -v written="$WRITTEN" '
				BEGIN { while ((getline p < written) > 0) w[p] = 1 }
				$1 in w { print }
			' "$ROWS"
		} | LC_ALL=C sort -t "$(printf '\t')" -k1,1
	} >"$MANIFEST.tmp"
	mv "$MANIFEST.tmp" "$MANIFEST"
fi

log "captured $(wc -l <"$ROWS" | tr -d ' ') responses; installed $(wc -l <"$WRITTEN" | tr -d ' ') (new or --refresh matches):"
if [ -s "$WRITTEN" ]; then
	awk -F / '{ print $1 "/" $2 }' "$WRITTEN" | sort | uniq -c | sed 's/^/    /' >&2
fi
awk -F '\t' '$4 == "000" { print "    no response: " $1 }' "$ROWS" >&2
