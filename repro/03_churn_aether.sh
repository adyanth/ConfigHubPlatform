#!/usr/bin/env bash
# End-to-end repro through the LOCAL Aether server (127.0.0.1:50505), the same path Hydra uses:
# N parallel "regressions" each set a value for their own instance, then delete it
# (the Nov 19/24 teardown pattern). Reports latency and failures for each call.
#
# Usage:
#   export CH_TOKEN='<ConfigHub push token for the repo>'
#   ./03_churn_aether.sh                       # defaults below
#   WORKERS=30 ITERATIONS=20 ./03_churn_aether.sh
#
# Settings (override with env vars):
AETHER=${AETHER:-http://127.0.0.1:50505}
REPO=${REPO:-ComponentRuntime}
KEY=${KEY:-TestingBelvedereTechnology.DatabaseName}   # existing key with many other values
ENVIRONMENT=${ENVIRONMENT:-DEV}
FIELD2=${FIELD2:-Component}       # 2nd context field name: Component (ComponentRuntime), Service (Producer)
COMPONENT=${COMPONENT:-Execution} # its value
SUFFIX=${SUFFIX:-}                # instance suffix, e.g. _behave
VALUE_BASE=${VALUE_BASE:-}        # numeric values base+worker (e.g. 40000 for Port); empty -> text
VALUE_KIND=${VALUE_KIND:-text}    # text | list | map  (List/Map keys such as ReservedIdentities)
MODE=${MODE:-churn}               # churn: per-worker create+delete (teardown pattern)
                                  # update: all workers rewrite ONE shared value (reservation pattern)
CONTEXT_JSON=${CONTEXT_JSON:-}    # full context as JSON; overrides ENVIRONMENT/FIELD2/COMPONENT/SUFFIX
WORKERS=${WORKERS:-20}
ITERATIONS=${ITERATIONS:-30}
TIMEOUT=${TIMEOUT:-30.5}          # AetherClient's read timeout, as seen in the Hydra errors
: "${CH_TOKEN:?set CH_TOKEN to a ConfigHub push token for $REPO}"

set -u
OUT=$(mktemp -d "${TMPDIR:-/tmp}/aether-churn.XXXXXX")
URL="$AETHER/configuration/withContext?repositoryName=$REPO&configKey=$KEY"

ctx() {
    if [[ -n $CONTEXT_JSON ]]; then printf '%s' "$CONTEXT_JSON"
    else printf '{"Environment":"%s","%s":"%s","Instance":"repro_w%s%s"}' "$ENVIRONMENT" "$FIELD2" "$COMPONENT" "$1" "$SUFFIX"; fi
}
val() {
    if [[ -n $VALUE_BASE ]]; then echo $((VALUE_BASE + $1)); return; fi
    case $VALUE_KIND in
        list) printf '["repro-w%s-%s"]' "$1" "$2" ;;
        map)  printf '{"repro":"w%s-%s"}' "$1" "$2" ;;
        *)    printf '"repro-%s-%s"' "$1" "$2" ;;
    esac
}

# call <PUT|DELETE> <worker> <iter> -> appends "op worker iter http_code seconds" to the worker's log
call() {
    local method=$1 w=$2 i=$3 body res
    if [[ $method == PUT ]]; then
        body=$(printf '{"Value":%s,"Context":%s,"securityToken":"%s"}' "$(val "$w" "$i")" "$(ctx "$w")" "$CH_TOKEN")
    else
        body=$(printf '{"Context":%s,"securityToken":"%s"}' "$(ctx "$w")" "$CH_TOKEN")
    fi
    res=$(curl -s -o "$OUT/last_$w.body" -w '%{http_code} %{time_total}' --max-time "$TIMEOUT" \
               -X "$method" -H 'Content-Type: application/json' -d "$body" "$URL")
    [[ -z $res || $res == 000* ]] && res="timeout $TIMEOUT"
    echo "$method $w $i $res" >> "$OUT/w$w.log"
    if [[ ${res%% *} != 200 ]]; then
        { echo "== $method w$w i$i -> $res"; head -c 300 "$OUT/last_$w.body"; echo; } >> "$OUT/errors.log"
    fi
}

echo "Aether: $AETHER  repo: $REPO  key: $KEY  mode: $MODE  context: $(ctx '<N>')"
[[ $MODE == update && -z $CONTEXT_JSON ]] && { echo "MODE=update needs CONTEXT_JSON (the one shared context)"; exit 1; }
curl -sf --max-time 5 "$AETHER/status" >/dev/null || { echo "Aether server not reachable at $AETHER"; exit 1; }

# Warm-up (not measured): creates the context levels once (and, in update mode, the shared value).
echo "warm-up..."
if [[ $MODE == update ]]; then call PUT 0 warm
else for ((w = 0; w < WORKERS; w++)); do call PUT "$w" warm; call DELETE "$w" warm; done; fi
rm -f "$OUT"/w*.log "$OUT/errors.log"

echo "running $WORKERS workers x $ITERATIONS iterations ($MODE)... logs in $OUT"
start=$(date +%s)
for ((w = 0; w < WORKERS; w++)); do
    ( for ((i = 0; i < ITERATIONS; i++)); do
          call PUT "$w" "$i"; [[ $MODE == churn ]] && call DELETE "$w" "$i"
      done ) &
done
wait
wall=$(( $(date +%s) - start ))

cat "$OUT"/w*.log > "$OUT/all.log"
echo
echo "wall: ${wall}s"
for op in PUT DELETE; do
    awk -v op="$op" '$1==op {print $5}' "$OUT/all.log" | sort -n | awk -v op="$op" '
        function q(p,  k) { k = int(NR * p); if (k < 1) k = 1; return a[k] }
        {a[NR]=$1; s+=$1}
        END {if (!NR) exit
             printf "%-6s n=%d mean=%.2fs p50=%.2fs p95=%.2fs p99=%.2fs max=%.2fs\n",
                    op, NR, s/NR, q(.50), q(.95), q(.99), a[NR]}'
done
echo "status codes:"; awk '{print $1, $4}' "$OUT/all.log" | sort | uniq -c
[[ -s $OUT/errors.log ]] && { echo; echo "first failures ($OUT/errors.log):"; head -20 "$OUT/errors.log"; }
