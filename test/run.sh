#!/usr/bin/env bash
# Checks scaling, a good release and a bad release, each under load.
set -euo pipefail
cd "$(dirname "$0")/.."
SUMMARY=${GITHUB_STEP_SUMMARY:-/dev/null}
R="kubectl get rollout demo -n demo -o"
fail() { echo "FAILED: $1"; exit 1; }
phase() { $R jsonpath='{.status.phase}'; }
pods() { $R jsonpath='{.status.readyReplicas}'; }
settled() { # the wanted image is live everywhere
  [ "$(phase)" = Healthy ] && [ "$($R jsonpath='{.status.stableRS}')" = "$($R jsonpath='{.status.currentPodHash}')" ] &&
  [ "$($R jsonpath='{.spec.template.spec.containers[0].image}')" = "k8s-autoscaling-app:$1" ]
}
wait_for() { # seconds, description, command
  local end=$((SECONDS + $1)) what=$2; shift 2
  until "$@"; do [ $SECONDS -lt $end ] || fail "$what"; sleep 2; done
}
load() { # name, requests per second, duration, milliseconds of work, allowed failures
  kubectl apply -f - <<YAML
apiVersion: batch/v1
kind: Job
metadata: {name: $1, namespace: demo}
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: k6
          image: grafana/k6:2.4.0
          args: [run, --quiet, /test/load.js]
          env: [{name: RATE, value: "$2"}, {name: DURATION, value: $3}, {name: WORK_MS, value: "$4"}, {name: MAX_FAILED, value: "$5"}]
          volumeMounts: [{name: test, mountPath: /test}]
      volumes: [{name: test, configMap: {name: load}}]
YAML
}
finished() { [ -n "$(kubectl get job "$1" -n demo -o jsonpath='{.status.conditions[?(@.status=="True")].type}')" ]; }
result() { # waits for a load job, prints its result line, fails if the job failed
  wait_for 300 "load job $1 did not finish" finished "$1"
  kubectl logs -n demo "job/$1" | grep RESULT || true
  [ "$(kubectl get job "$1" -n demo -o jsonpath='{.status.succeeded}')" = 1 ] || { kubectl logs -n demo "job/$1" | tail -20 >&2; return 1; }
}

wait_for 180 "the app did not start" settled v1
wait_for 120 "the autoscaler has no CPU readings" sh -c "kubectl get hpa demo -n demo -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization}' | grep -q ."
two() { [ "$(pods)" = 2 ]; }
wait_for 60 "the minimum of 2 pods is not running" two

echo "== 1. Scale with traffic"
START=$(pods)
load scale 40 75s 20 0
PEAK=$START; T0=$SECONDS; UP=
until finished scale; do
  N=$(pods); [ "${N:-0}" -gt "$PEAK" ] && PEAK=$N
  [ -z "$UP" ] && [ "$PEAK" -ge 4 ] && UP=$((SECONDS - T0)); sleep 2
done
SCALE=$(result scale) || fail "requests failed while scaling"
[ "$PEAK" -ge 4 ] || fail "only reached $PEAK pods"
low() { [ "$(pods)" -le 2 ]; }
wait_for 240 "did not scale back down" low
echo "$START to $PEAK pods, $SCALE"

echo "== 2. A good release"
load good 20 150s 5 0; sleep 10
helm upgrade demo chart -n demo --reuse-values --set image.tag=v2 > /dev/null
wait_for 280 "v2 was not released" settled v2
GOODHASH=$($R jsonpath='{.status.currentPodHash}')
READ=$(kubectl get analysisrun -n demo -l "rollouts-pod-template-hash=$GOODHASH" -o jsonpath='{.items[0].status.metricResults[0].successful}')
[ "${READ:-0}" -ge 3 ] || fail "the release was not judged on real traffic"
GOOD=$(result good) || fail "requests failed during the release"
echo "$GOOD"

echo "== 3. A bad release"
load bad 20 100s 5 1; sleep 10
BADAT=$SECONDS
helm upgrade demo chart -n demo --reuse-values --set errorRate=50 > /dev/null
aborted() { [ "$($R jsonpath='{.status.abort}')" = true ]; }
wait_for 200 "the bad release was not stopped" aborted
STOPPED=$((SECONDS - BADAT))
HASH=$($R jsonpath='{.status.currentPodHash}')
gone() { [ -z "$(kubectl get pods -n demo -l "rollouts-pod-template-hash=$HASH" -o name)" ]; }
wait_for 120 "pods of the bad release are still running" gone
BAD=$(result bad)
echo "$BAD, stopped after $STOPPED seconds"

DASH=$(kubectl get --raw '/api/v1/namespaces/monitoring/services/monitoring-grafana:80/proxy/api/search?query=Demo%20app' | grep -c '"uid":"demo-app"') || fail "the dashboard is not in Grafana"

n() { sed -E "s/.*$2=([0-9]+).*/\1/" <<< "$1"; }
cat <<MD | tee -a "$SUMMARY"
## Test results

| Check | Result |
|---|---|
| Pods under load | $START to $PEAK, 4 pods ready after $UP seconds |
| Requests while scaling | $(n "$SCALE" requests), $(n "$SCALE" failed) failed |
| Good release | $(n "$GOOD" requests) requests, $(n "$GOOD" failed) failed. The error rate was checked $READ times |
| Bad release | Stopped by itself after $STOPPED seconds. $(n "$BAD" failed) of $(n "$BAD" requests) requests failed |
| Grafana dashboard | Loaded |
MD
