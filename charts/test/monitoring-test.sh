#!/usr/bin/env bash
#
# Checks the sample monitoring files that sit beside the chart in charts/bridgelink/examples/: the
# Grafana dashboard, the Prometheus alert rules and the /metrics sample they are built against. The
# chart does not install any of them; customers load them into their own Grafana and Prometheus, so
# nothing else in CI reads them. This checks that:
#   - the dashboard has every panel it promises, each with a query, imports into any Grafana (no
#     fixed datasource), and shows channel and connector names with a fallback to their ids;
#   - every dashboard panel names servers by hostname, so a server keeps its one line when a new pod
#     gives it a new address, and by address when the plugin sends no hostname. Each panel's own query
#     is run by `promtool test rules` against made-up servers;
#   - the Channel state table tells a channel on standby, stopped here because another server leads
#     it, apart from one that is stopped, and the panel says what standby means;
#   - the rules file passes `promtool check rules` and defines exactly the six alerts;
#   - `promtool test rules` on charts/test/monitoring/prometheus-rules.test.yaml shows each alert
#     firing and not firing;
#   - the stopped-channel rule says how long it keeps firing, which metric leaves out the channels
#     Channel Coordinator keeps stopped on purpose, how long a channel taken out of the Coordinator
#     can stay quiet, and which alert covers a channel no server leads;
#   - every threshold, window and `for` in the rules is marked as an example value;
#   - every metric the dashboard and rules name is in the sample, which `promtool check metrics`
#     accepts, and the sample carries only placeholder ids and names;
#   - the chart README's Metrics section links all three files with absolute links;
#   - its scrape configuration for a Prometheus without the Operator loads in Prometheus, and keeps
#     only the metrics Service's metrics port, so no scrape reaches a channel's listener port;
#   - no file here carries an internal tracker key.
#
# Lives under charts/ rather than test/ on purpose: build-images.yml runs the full multi-arch image
# build for any change under test/**, and a chart-only change should not pay for that. It also
# stays out of the published chart package.
#
# promtool comes from the Prometheus image, pinned by version and digest, so nothing is downloaded
# unpinned. Run from anywhere in the checkout:
#   bash charts/test/monitoring-test.sh
#
# Requires: docker, python3 with PyYAML.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$REPO_ROOT"

PROMTOOL_IMAGE="quay.io/prometheus/prometheus:v3.5.0@sha256:63805ebb8d2b3920190daf1cb14a60871b16fd38bed42b857a3182bc621f4996"
EXAMPLES="charts/bridgelink/examples"
DASHBOARD="$EXAMPLES/grafana-dashboard.json"
RULES="$EXAMPLES/prometheus-rules.yaml"
SAMPLE="$EXAMPLES/metrics-sample.txt"
RULE_TESTS="charts/test/monitoring/prometheus-rules.test.yaml"
README_TMPL="charts/bridgelink/README.md.gotmpl"
WORK="$(mktemp -d)"
PASS=0 FAIL=0

# ---- helpers ----------------------------------------------------------------------------------
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad()  { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }
info() { echo "== $1"; }
trap 'rm -rf "${WORK:?}"' EXIT

# The repo is mounted read-only at /w, so promtool sees the same relative paths as this script.
promtool() {
  docker run --rm -i -v "$REPO_ROOT:/w:ro" -w /w --entrypoint promtool "$PROMTOOL_IMAGE" "$@"
}

# present FILE... : PASS-free guard. Prints a FAIL naming each missing file and returns 1 if any is.
present() {
  local f missing=0
  for f in "$@"; do
    if [ ! -f "$f" ]; then bad "$f does not exist"; missing=1; fi
  done
  return "$missing"
}

# Runs a Python check. Each line it prints starting "PASS: " or "FAIL: " is counted.
py_check() {
  local out line
  out="$(python3 - "$@" 2>&1)" || true
  while IFS= read -r line; do
    case "$line" in
      PASS:\ *) ok "${line#PASS: }" ;;
      FAIL:\ *) bad "${line#FAIL: }" ;;
      "") ;;
      *) bad "unexpected output from a check: $line" ;;
    esac
  done <<< "$out"
}

python3 -c "import yaml" 2>/dev/null || python3 -m pip install --quiet pyyaml

# ---- the dashboard ----------------------------------------------------------------------------
info "Grafana dashboard"
if present "$DASHBOARD"; then
  py_check "$DASHBOARD" <<'PY'
import json, sys

path = sys.argv[1]
try:
    with open(path, encoding="utf-8") as f:
        dash = json.load(f)
except ValueError as e:
    print(f"FAIL: {path} is not valid JSON: {e}")
    sys.exit(0)
print(f"PASS: {path} parses as JSON")

TITLES = [
    "Server status",
    "Channel state",
    "Messages received per second",
    "Messages sent per second",
    "Messages errored per second",
    "Messages filtered per second",
    "Queue depth by connector",
    "Database pool connections in use",
    "JVM heap used",
]
CHANNEL_PANELS = TITLES[1:6]

def panels(items):
    for p in items or []:
        yield p
        yield from panels(p.get("panels"))

all_panels = list(panels(dash.get("panels")))
by_title = {p.get("title"): p for p in all_panels}
missing = [t for t in TITLES if t not in by_title]
if missing:
    print(f"FAIL: dashboard has no panel titled: {', '.join(missing)}")
else:
    print("PASS: dashboard has all nine panels")

empty = []
for p in all_panels:
    if p.get("type") == "row":
        continue
    targets = p.get("targets") or []
    if not targets or any(not str(t.get("expr", "")).strip() for t in targets):
        empty.append(p.get("title") or "(untitled)")
if empty:
    print(f"FAIL: panels with no query, or a target with an empty expr: {', '.join(empty)}")
else:
    print("PASS: every panel's targets have a query")

# A datasource is either the import input or a template variable, never a fixed uid, so the
# dashboard imports into any Grafana. Grafana's own built-in annotation source is not a fixed uid.
def datasources(node):
    if isinstance(node, dict):
        for k, v in node.items():
            if k == "datasource":
                yield v
            yield from datasources(v)
    elif isinstance(node, list):
        for v in node:
            yield from datasources(v)

fixed = []
for ds in datasources(dash):
    uid = ds.get("uid") if isinstance(ds, dict) else ds
    if uid is None or uid == "-- Grafana --":
        continue
    if not (isinstance(uid, str) and uid.startswith("$")):
        fixed.append(repr(uid))
if fixed:
    print(f"FAIL: datasources with a fixed uid instead of ${{DS_PROMETHEUS}}: {', '.join(sorted(set(fixed)))}")
else:
    print("PASS: no datasource is a fixed uid")

inputs = [i.get("name") for i in dash.get("__inputs") or []]
if "DS_PROMETHEUS" in inputs:
    print("PASS: __inputs declares DS_PROMETHEUS")
else:
    print(f"FAIL: __inputs does not declare DS_PROMETHEUS (has: {inputs})")

def exprs(p):
    return "\n".join(str(t.get("expr", "")) for t in p.get("targets") or [])

for title, info_metric in [(t, "bridgelink_channel_info") for t in CHANNEL_PANELS] + [
    ("Queue depth by connector", "bridgelink_connector_info")
]:
    p = by_title.get(title)
    if p is None:
        continue
    e = exprs(p)
    if info_metric in e and "or on" in e:
        print(f"PASS: '{title}' takes names from {info_metric}, falling back to ids")
    else:
        print(f"FAIL: '{title}' does not join {info_metric} with an 'or on' fallback to ids")
PY
fi

# ---- the dashboard's queries -------------------------------------------------------------------
info "Dashboard queries: one line per server"
if present "$DASHBOARD"; then
  # promtool runs as the container's own user, so the folder and files it reads are open to it.
  mkdir "$WORK/queries"
  py_check "$DASHBOARD" "$WORK/queries" <<'PY'
import json, re, sys, yaml

dash, out = json.load(open(sys.argv[1], encoding="utf-8")), sys.argv[2]

def panels(items):
    for p in items or []:
        yield p
        yield from panels(p.get("panels"))

panel = {p.get("title"): p for p in panels(dash.get("panels"))}

# ---- legends and the table's columns ----
by_address, no_server = [], []
for title, p in panel.items():
    for t in p.get("targets") or []:
        if t.get("format") == "table":
            continue
        legend = t.get("legendFormat") or ""
        if "{{instance}}" in legend:
            by_address.append(title)
        if "{{server}}" not in legend:
            no_server.append(title)
if by_address or no_server:
    print(f"FAIL: legends that give the address: {', '.join(sorted(set(by_address))) or 'none'}; "
          f"that do not give the server: {', '.join(sorted(set(no_server))) or 'none'}")
else:
    print("PASS: every legend names the server, and none its address")
columns = {}
for t in (panel.get("Channel state") or {}).get("transformations") or []:
    if t.get("id") == "organize":
        columns = (t.get("options") or {}).get("indexByName") or {}
        hidden = [c for c, off in ((t.get("options") or {}).get("excludeByName") or {}).items() if off]
        columns = {c: i for c, i in columns.items() if c not in hidden}
if columns.get("state", 99) < columns.get("server", -1) and "instance" in columns:
    print("PASS: the Channel state table has a server column after the state, and keeps the address")
else:
    print(f"FAIL: the Channel state table's columns are {sorted(columns, key=columns.get)}, expected a server column after state, and instance")

# ---- how the table shows standby ----
table = panel.get("Channel state") or {}
colors = {}
for o in (table.get("fieldConfig") or {}).get("overrides") or []:
    if (o.get("matcher") or {}).get("options") != "state":
        continue
    for prop in o.get("properties") or []:
        for m in (prop.get("value") or []) if prop.get("id") == "mappings" else []:
            colors.update({value: shown.get("color") for value, shown in (m.get("options") or {}).items()})
if colors.get("standby") == "gray":
    print("PASS: the Channel state table shows standby in gray")
else:
    print(f"FAIL: the Channel state table's color for standby is {colors.get('standby')}, expected gray (it has: {colors})")
about = str(table.get("description", ""))
if "standby" in about.lower() and "Channel Coordinator" in about:
    print("PASS: the Channel state panel's description says what standby means")
else:
    print(f"FAIL: the Channel state panel's description does not explain standby and name Channel Coordinator: {about}")

# ---- made-up servers ----
JOB, CHANNEL, CONNECTOR = "bl-bridgelink-metrics", "00000000-0000-0000-0000-000000000001", "1"
def series(address, info, values, rate, level, state="started", leader=None, names=True):
    """Everything one server reports. rate is messages a minute, level a value to tell servers apart.
    leader is what Channel Coordinator reports for the channel, None when it reports nothing; names
    is whether the plugin sends channel names."""
    base = f'instance="{address}",job="{JOB}"'
    ch = f'{base},channel_id="{CHANNEL}"'
    start, last = values
    def line(value, step=0):  # nothing until start, then a value a minute until last
        gap = f"_x{start} " if start else ""
        return f"{gap}{value}+{step}x{last - start}"
    yield f"bridgelink_server_info{{{base},server_id=\"00000000-0000-0000-0000-000000000000\",version=\"27.3.0\"{info}}}", line(1)
    yield f"bridgelink_server_status{{{base}}}", line(1)
    if names:
        yield f'bridgelink_channel_info{{{ch},channel_name="Example ADT"}}', line(1)
    yield f'bridgelink_connector_info{{{ch},connector_id="{CONNECTOR}",connector_name="Example out"}}', line(1)
    yield f'bridgelink_channel_state{{{ch},state="started"}}', line(int(state == "started"))
    yield f'bridgelink_channel_state{{{ch},state="stopped"}}', line(int(state == "stopped"))
    if leader is not None:
        yield f"bridgelink_coordinator_channel_leader{{{ch}}}", line(leader)
    for kind in ("received", "sent", "errored", "filtered"):
        yield f"bridgelink_channel_messages_{kind}_total{{{ch}}}", line(0, rate)
    yield f'bridgelink_connector_queue_messages{{{ch},connector_id="{CONNECTOR}"}}', line(level)
    yield f'bridgelink_database_pool_connections_in_use{{{base},pool="main"}}', line(level)
    yield f'bridgelink_database_pool_connections_max{{{base},pool="main"}}', line(level)
    yield f'jvm_memory_used_bytes{{{base},area="heap"}}', line(level)
    yield f'jvm_memory_max_bytes{{{base},area="heap"}}', line(level)

def host(name):
    return f',hostname="{name}"'

# For each case: its servers, how many minutes it runs, and, at its end, each server's address, rate
# and level. The first pod of a cluster is replaced at minute 30 and gets a new address; Prometheus
# still has the old address for the minutes until it notices, so for a while both report.
CASES = {
    "a server keeps its line when its address changes": (
        [("10.0.0.1:9140", host("bl-0"), (0, 33), 60, 3), ("10.0.0.9:9140", host("bl-0"), (30, 60), 60, 3),
         ("10.0.0.2:9140", host("bl-1"), (0, 60), 120, 7)],
        {"bl-0": ("10.0.0.9:9140", 60, 3), "bl-1": ("10.0.0.2:9140", 120, 7)}),
    "a server whose hostname is empty is named by its address": (
        [("10.0.0.1:9140", host(""), (0, 60), 60, 3), ("10.0.0.2:9140", host("bl-1"), (0, 60), 120, 7)],
        {"10.0.0.1:9140": ("10.0.0.1:9140", 60, 3), "bl-1": ("10.0.0.2:9140", 120, 7)}),
    "servers whose plugin sends no hostname are named by address": (
        [("10.0.0.1:9140", "", (0, 60), 60, 3), ("10.0.0.2:9140", "", (0, 60), 120, 7)],
        {"10.0.0.1:9140": ("10.0.0.1:9140", 60, 3), "10.0.0.2:9140": ("10.0.0.2:9140", 120, 7)}),
}
NAMES = {"channel_name": "Example ADT", "connector_name": "Example out", "pool": "main", "version": "27.3.0", "state": "started"}
RATE = lambda rate, level: rate / 60
LEVEL = lambda rate, level: level
ONE = lambda rate, level: 1
# The labels each panel's lines are told apart by beside the server, and what their value should be.
WANT = {
    "Server status": (["version"], ONE),
    "Channel state": (["instance", "channel_name", "state"], ONE),
    "Messages received per second": (["channel_name"], RATE),
    "Messages sent per second": (["channel_name"], RATE),
    "Messages errored per second": (["channel_name"], RATE),
    "Messages filtered per second": (["channel_name"], RATE),
    "Queue depth by connector": (["channel_name", "connector_name"], LEVEL),
    "Database pool connections in use": (["pool"], LEVEL),
    "JVM heap used": ([], LEVEL),
}

written = 0
for title, (labels, value) in WANT.items():
    for t in (panel.get(title) or {}).get("targets") or []:
        # Grafana's variables as it fills them in with every instance selected.
        expr = str(t.get("expr", "")).replace("$__rate_interval", "5m").replace("$instance", ".*")
        tests = []
        for case, (servers, ends) in CASES.items():
            samples = []
            for server, (address, rate, level) in ends.items():
                shown = {"server": server, **{l: address if l == "instance" else NAMES[l] for l in labels}}
                samples.append({"labels": "{" + ", ".join(f'{k}="{v}"' for k, v in shown.items()) + "}", "value": value(rate, level)})
            checks = [{"expr": f"sum by ({', '.join(['server'] + labels)}) (\n{expr}\n)", "eval_time": "60m", "exp_samples": samples}]
            if t.get("format") != "table":
                # Each different set of labels over the hour is a line of its own on the graph.
                checks.append({"expr": f"count(count_over_time((\n{expr}\n)[60m:1m]))", "eval_time": "60m",
                               "exp_samples": [{"labels": "{}", "value": len(ends)}]})
            tests.append({"name": case, "interval": "1m", "promql_expr_test": checks, "input_series": [
                {"series": s, "values": v} for a, info, minutes, rate, level in servers for s, v in series(a, info, minutes, rate, level)]})
        # One release name in two namespaces gives two servers the same job and hostname.
        tests.append({"name": "servers of the same name in two namespaces keep their own lines", "interval": "1m",
            "promql_expr_test": [{"expr": f"count(\n{expr}\n)", "eval_time": "60m", "exp_samples": [{"labels": "{}", "value": 2}]}],
            "input_series": [{"series": s.replace("{", f'{{namespace="{ns}",', 1), "values": v}
                             for ns, a in (("dev", "10.0.0.1:9140"), ("prod", "10.0.0.2:9140"))
                             for s, v in series(a, host("bl-0"), (0, 60), 60, 3)]})
        written += 1
        with open(f"{out}/{written:02d} {title} {t.get('refId', '')}.yaml", "w", encoding="utf-8") as f:
            yaml.safe_dump({"rule_files": [], "fuzzy_compare": True, "evaluation_interval": "1m", "tests": tests}, f, sort_keys=False)

# ---- a channel on standby, and one that is stopped ----
A, A_NEW, B = "10.0.0.1:9140", "10.0.0.9:9140", "10.0.0.2:9140"
def server(address, name, state, leader=None, minutes=(0, 60), names=True):
    return list(series(address, host(name), minutes, 60, 3, state, leader, names))
def within(namespace, reported):
    return [(s.replace("{", f'{{namespace="{namespace}",', 1), v) for s, v in reported]
def led_until(address, value, minute):  # then no longer reported, as when a channel is set to Stopped
    return [(f'bridgelink_coordinator_channel_leader{{instance="{address}",job="{JOB}",channel_id="{CHANNEL}"}}', f"{value}x{minute} stale")]
def row(address, name, state, channel_name="Example ADT"):
    return {"instance": address, "job": JOB, "channel_id": CHANNEL, "channel_name": channel_name, "state": state, "server": name}

LED_BY_THE_OTHER = server(A, "bl-0", "started", 1) + server(B, "bl-1", "stopped", 0)
# For each case: what the servers report, the server picked in the dashboard's filter, the minute the
# table is read, and every row it then has, with all its labels.
STANDBY_CASES = {
    "standby where another server leads the channel": (
        LED_BY_THE_OTHER, ".*", 60, [row(A, "bl-0", "started"), row(B, "bl-1", "standby")]),
    "standby on a drained server, which reports no leader value": (
        server(A, "bl-0", "started", 1) + server(B, "bl-1", "stopped"), ".*", 60,
        [row(A, "bl-0", "started"), row(B, "bl-1", "standby")]),
    "one standby row while the leader's old and new address both report": (
        server(A, "bl-0", "started", 1, (0, 33)) + server(A_NEW, "bl-0", "started", 1, (30, 60)) + server(B, "bl-1", "stopped", 0),
        ".*", 32, [row(A, "bl-0", "started"), row(A_NEW, "bl-0", "started"), row(B, "bl-1", "standby")]),
    "stopped on the server that leads the channel": (
        server(A, "bl-0", "stopped", 1) + server(B, "bl-1", "stopped", 0), ".*", 60,
        [row(A, "bl-0", "stopped"), row(B, "bl-1", "standby")]),
    "stopped when no server leads the channel": (
        server(A, "bl-0", "stopped", 0) + server(B, "bl-1", "stopped", 0), ".*", 60,
        [row(A, "bl-0", "stopped"), row(B, "bl-1", "stopped")]),
    "stopped when a person set the channel to Stopped": (
        server(A, "bl-0", "stopped") + led_until(A, 1, 30) + server(B, "bl-1", "stopped") + led_until(B, 0, 30), ".*", 60,
        [row(A, "bl-0", "stopped"), row(B, "bl-1", "stopped")]),
    "a leader in another namespace does not count": (
        within("dev", LED_BY_THE_OTHER) + within("prod", server("10.0.1.2:9140", "bl-1", "stopped", 0)), ".*", 60,
        [row(A, "bl-0", "started"), row(B, "bl-1", "standby"), row("10.0.1.2:9140", "bl-1", "stopped")]),
    "a leader in another job does not count": (
        LED_BY_THE_OTHER + [(s.replace(f'job="{JOB}"', 'job="other"'), v) for s, v in server("10.0.1.2:9140", "bl-1", "stopped", 0)], ".*", 60,
        [row(A, "bl-0", "started"), row(B, "bl-1", "standby"), dict(row("10.0.1.2:9140", "bl-1", "stopped"), job="other")]),
    "standby when the filter shows the standby server alone": (
        LED_BY_THE_OTHER, B, 60, [row(B, "bl-1", "standby")]),
    "started and stopped without Channel Coordinator": (
        server(A, "bl-0", "started") + server(B, "bl-1", "stopped"), ".*", 60,
        [row(A, "bl-0", "started"), row(B, "bl-1", "stopped")]),
    "one row each when the plugin sends no channel names": (
        server(A, "bl-0", "started", 1, names=False) + server(B, "bl-1", "stopped", 0, names=False), ".*", 60,
        [row(A, "bl-0", "started", CHANNEL), row(B, "bl-1", "standby", CHANNEL)]),
}
# A file for each case, so a failure names the case.
for t in table.get("targets") or []:
    for n, (case, (reported, picked, minute, rows)) in enumerate(STANDBY_CASES.items(), written + 1):
        samples = [{"labels": "{" + ", ".join(f'{k}="{v}"' for k, v in shown.items()) + "}", "value": 1} for shown in rows]
        test = {"name": case, "interval": "1m", "input_series": [{"series": s, "values": v} for s, v in reported], "promql_expr_test": [
            {"expr": str(t.get("expr", "")).replace("$instance", picked), "eval_time": f"{minute}m", "exp_samples": samples}]}
        with open(f"{out}/{n:02d} Channel state, {case}.yaml", "w", encoding="utf-8") as f:
            yaml.safe_dump({"rule_files": [], "evaluation_interval": "1m", "tests": [test]}, f, sort_keys=False)

if written >= len(WANT):
    print(f"PASS: read {written} queries from the dashboard's nine panels")
else:
    print(f"FAIL: read only {written} queries from the dashboard, expected one or more for each of {len(WANT)} panels")
PY
  chmod -R a+rX "$WORK"
  for q in "$WORK/queries"/*.yaml; do
    [ -e "$q" ] || continue
    name="$(basename "$q" .yaml)"
    want="one line per server, by hostname or else by address, with its own values"
    case "$name" in *"Channel state, "*) want="exactly the expected rows" ;; esac
    if out="$(docker run --rm -v "$WORK/queries:/q:ro" --entrypoint promtool "$PROMTOOL_IMAGE" test rules "/q/$name.yaml" 2>&1)"; then
      ok "${name#* }: $want"
    else
      bad "${name#* }: its query does not give $want:"
      grep -vE '^ *$|^ *[*|)(]|^Unit Testing' <<< "$out" | head -12 | cut -c1-600 | sed 's/^/      /'
    fi
  done
fi

# ---- the rules --------------------------------------------------------------------------------
info "Prometheus rules"
ALERTS="BridgeLinkChannelStopped BridgeLinkQueueGrowing BridgeLinkChannelErrorRate BridgeLinkDatabasePoolFull BridgeLinkServerNotOK BridgeLinkTargetDown"
if present "$RULES"; then
  if out="$(promtool check rules "$RULES" 2>&1)"; then
    ok "promtool check rules passes"
  else
    bad "promtool check rules fails: $out"
  fi

  py_check "$RULES" "$ALERTS" <<'PY'
import sys, yaml

path, want = sys.argv[1], sorted(sys.argv[2].split())
try:
    with open(path, encoding="utf-8") as f:
        doc = yaml.safe_load(f) or {}
except yaml.YAMLError as e:
    print(f"FAIL: {path} is not valid YAML: {e}")
    sys.exit(0)
got = sorted(r["alert"] for g in doc.get("groups") or [] for r in g.get("rules") or [] if "alert" in r)
if got == want:
    print("PASS: the rules define exactly the six alerts")
else:
    print(f"FAIL: the rules define {got}, expected {want}")
PY

  if present "$RULE_TESTS"; then
    if out="$(promtool test rules "$RULE_TESTS" 2>&1)"; then
      ok "promtool test rules: every alert fires and stays quiet where it should"
    else
      bad "promtool test rules fails:"
      while IFS= read -r line; do echo "      $line"; done <<< "$out"
    fi
  fi

  info "Rule comments and example values"
  py_check "$RULES" <<'PY'
import re, sys

path = sys.argv[1]
lines = open(path, encoding="utf-8").read().splitlines()

# The stopped-channel rule's comments: the comment block directly above its "- alert:" line,
# and every comment inside the rule, up to the next rule.
start = next((i for i, l in enumerate(lines) if re.match(r"\s*-\s*alert:\s*BridgeLinkChannelStopped\s*$", l)), None)
if start is None:
    print("FAIL: no BridgeLinkChannelStopped rule to read the comment of")
else:
    above = []
    i = start - 1
    while i >= 0 and lines[i].strip().startswith("#"):
        above.insert(0, lines[i])
        i -= 1
    inside = []
    for l in lines[start + 1:]:
        if re.match(r"\s*-\s*(alert|record):", l):
            break
        if "#" in l:
            inside.append(l[l.index("#"):])
    # Joined into one line without the comment marks, so where the comment wraps does not matter.
    text = " ".join(l.strip().lstrip("#").strip() for l in above + inside)
    needs = {
        "how long it keeps firing (one day)": r"(?i)\b(one day|1 day|24 hours)\b",
        "Channel Coordinator": r"(?i)channel coordinator",
        "failover": r"(?i)failover",
        "the metric that leaves coordinated channels out": r"bridgelink_coordinator_channel_leader",
        "the alert for a channel no server leads": r"CoordinatedChannelHasNoLeader",
        "that alert's expression": r"max by \(channel_id\) \(bridgelink_coordinator_channel_leader\) == 0",
    }
    missing = [k for k, rx in needs.items() if not re.search(rx, text)]
    # One sentence, so the day the rule keeps firing for does not count as this one.
    if not any(
        re.search(r"(?i)\b(tak\w+\b.*\bout|remov\w+)\b", s) and re.search(r"(?i)\b((one|a|1) day|24 hours)\b", s)
        for s in re.split(r"(?<=[.:;])\s+", text)
    ):
        missing.append("that a channel taken out of the Coordinator can stay quiet for up to a day")
    if missing:
        print(f"FAIL: the BridgeLinkChannelStopped comment does not mention: {', '.join(missing)}")
    else:
        print("PASS: the BridgeLinkChannelStopped comment says how long it fires and how coordinated channels are left out")
    outdated = [k for k, rx in {
        "a by-hand list of channel ids (channel_id!~)": r"channel_id!~",
        "that the Coordinator has no metric": r"(?i)no metric of its own",
    }.items() if re.search(rx, text)]
    if outdated:
        print(f"FAIL: the BridgeLinkChannelStopped comment still gives: {', '.join(outdated)}")
    else:
        print("PASS: the BridgeLinkChannelStopped comment no longer asks for a list of coordinated channels")

# The first comment block in the file names the example values.
first = []
for l in lines:
    if l.strip().startswith("#"):
        first.append(l)
    elif first or l.strip():
        break
if re.search(r"(?i)example values", "\n".join(first)):
    print("PASS: the rules file opens with a comment block of example values")
else:
    print("FAIL: the rules file's first comment block does not contain 'Example values'")

# Every for: line, every window, and every comparison with a number other than 0 or 1 (a
# threshold, not a boolean test) carries "# example value".
unmarked = []
for n, l in enumerate(lines, 1):
    code = l.split("#", 1)[0]
    is_for = re.match(r"\s*(keep_firing_)?for:\s*\S", code)
    window = re.search(r"\[\s*\d+[smhdwy]", code)
    threshold = any(
        float(m.group(1)) not in (0.0, 1.0)
        for m in re.finditer(r"(?:[<>]=?|==|!=)\s*(?:bool\s+)?(\d+(?:\.\d+)?)", code)
    )
    if (is_for or window or threshold) and not re.search(r"#.*example value", l, re.I):
        unmarked.append(f"L{n}: {l.strip()}")
if unmarked:
    print("FAIL: values without '# example value': " + " | ".join(unmarked))
else:
    print("PASS: every threshold, window and for is marked '# example value'")
PY
fi

# ---- the sample, and the metrics the dashboard and rules name ---------------------------------
info "Metrics sample"
# metric_check SAMPLE RULES DASHBOARD: fails naming each metric the rules or the dashboard use
# that the sample lacks. Prometheus's own `up` is exempt: Prometheus makes it for every target,
# so a scrape never contains it. Only BridgeLink's, the JVM's and the process's metrics are checked.
metric_check() {
  python3 - "$@" <<'PY'
import json, re, sys, yaml

sample, rules, dashboard = sys.argv[1:4]
have = set()
for l in open(sample, encoding="utf-8"):
    l = l.strip()
    if l and not l.startswith("#"):
        # maxsplit by keyword: Python 3.13 warns on a positional one, and the warning reaches
        # the output this check reads.
        have.add(re.split(r"[{\s]", l, maxsplit=1)[0])

exprs = []
doc = yaml.safe_load(open(rules, encoding="utf-8")) or {}
for g in doc.get("groups") or []:
    for r in g.get("rules") or []:
        exprs.append(str(r.get("expr", "")))

def strings(node, key=None):
    if isinstance(node, dict):
        for k, v in node.items():
            yield from strings(v, k)
    elif isinstance(node, list):
        for v in node:
            yield from strings(v, key)
    elif isinstance(node, str) and key in ("expr", "query", "definition"):
        yield node

exprs += list(strings(json.load(open(dashboard, encoding="utf-8"))))

used = set()
for e in exprs:
    e = re.sub(r"#[^\n]*", "", e)                         # PromQL comments
    e = re.sub(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|`[^`]*`', "", e)  # quoted strings
    e = re.sub(r"\{[^}]*\}", "", e)                       # label matchers
    e = re.sub(r"\[[^\]]*\]", "", e)                      # ranges
    e = re.sub(r"\b(by|without|on|ignoring|group_left|group_right)\s*\([^)]*\)", "", e)
    used |= set(re.findall(r"(?<![\w:$])((?:bridgelink|jvm|process)_[A-Za-z0-9_:]*)", e))

lacking = sorted(used - have)
if lacking:
    print(f"FAIL: the dashboard or rules use metrics the sample lacks: {', '.join(lacking)}")
    sys.exit(1)
print(f"PASS: all {len(used)} metrics the dashboard and rules use are in the sample")
PY
}

if present "$SAMPLE" "$RULES" "$DASHBOARD"; then
  py_check_out="$(metric_check "$SAMPLE" "$RULES" "$DASHBOARD" 2>&1)" || true
  case "$py_check_out" in
    PASS:\ *) ok "${py_check_out#PASS: }" ;;
    *) bad "${py_check_out#FAIL: }" ;;
  esac

  # Negative control: the check must fail when the dashboard names a metric the sample lacks.
  python3 - "$DASHBOARD" "$WORK/dashboard.json" <<'PY'
import json, sys
dash = json.load(open(sys.argv[1], encoding="utf-8"))
def first_target(items):
    for p in items or []:
        for t in p.get("targets") or []:
            if "expr" in t:
                return t
        t = first_target(p.get("panels"))
        if t:
            return t
t = first_target(dash.get("panels"))
if t is not None:
    t["expr"] = "rate(bridgelink_no_such_metric_total[5m])"
json.dump(dash, open(sys.argv[2], "w", encoding="utf-8"))
PY
  if metric_check "$SAMPLE" "$RULES" "$WORK/dashboard.json" >/dev/null 2>&1; then
    bad "the metric check passed a dashboard using bridgelink_no_such_metric_total"
  else
    ok "the metric check fails a dashboard using a metric the sample lacks"
  fi
fi

if present "$SAMPLE"; then
  if out="$(promtool check metrics < "$SAMPLE" 2>&1)"; then
    ok "promtool check metrics accepts the sample"
  else
    bad "promtool check metrics rejects the sample: $out"
  fi

  py_check "$SAMPLE" <<'PY'
import re, sys
bad = []
for n, l in enumerate(open(sys.argv[1], encoding="utf-8"), 1):
    if l.startswith("#"):
        continue
    for name, value in re.findall(r'(\w+)="((?:\\.|[^"\\])*)"', l):
        if name in ("server_id", "channel_id") and not re.fullmatch(r"00000000-0000-0000-0000-[0-9]{12}", value):
            bad.append(f"L{n} {name}={value}")
        if name in ("channel_name", "connector_name") and not value.startswith("Example "):
            bad.append(f"L{n} {name}={value}")
        if name == "hostname" and not value.startswith("example-"):
            bad.append(f"L{n} {name}={value}")
if bad:
    print("FAIL: the sample has ids or names that are not placeholders: " + ", ".join(bad))
else:
    print("PASS: the sample's server and channel ids, names and hostnames are placeholders")
text = open(sys.argv[1], encoding="utf-8").read()
if re.search(r'^bridgelink_server_info\{[^}]*\bhostname="[^"]+"', text, re.M) and re.search(r"^# HELP bridgelink_server_info .*\bhostname\b", text, re.M):
    print("PASS: the sample's bridgelink_server_info has the hostname the dashboard shows, and its help text says so")
else:
    print("FAIL: the sample's bridgelink_server_info has no hostname label, or its help text does not mention it")
PY
fi

# ---- the README --------------------------------------------------------------------------------
info "Chart README"
if present "$README_TMPL"; then
  py_check "$README_TMPL" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"^## Metrics\n(.*?)^## Pod Security", text, re.S | re.M)
if not m:
    print("FAIL: no '## Metrics' section ending at '## Pod Security'")
    sys.exit(0)
section = m.group(1)
base = "https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/charts/bridgelink/examples/"
missing = [f for f in ("grafana-dashboard.json", "prometheus-rules.yaml", "metrics-sample.txt") if base + f not in section]
if missing:
    print(f"FAIL: the Metrics section has no absolute link to: {', '.join(missing)}")
else:
    print("PASS: the Metrics section links all three examples with absolute links")
if "Prometheus Metrics plugin" in section:
    print("PASS: the Metrics section names the Prometheus Metrics plugin")
else:
    print("FAIL: the Metrics section does not name the Prometheus Metrics plugin")
rel = re.findall(r"\]\((?!https?://)[^)]*examples/[^)]*\)", section)
if rel:
    print(f"FAIL: relative examples links break in helm show readme: {', '.join(rel)}")
else:
    print("PASS: no relative examples link in the Metrics section")
PY

  info "The README's scrape configuration"
  # promtool runs as the container's own user, so the folder and file it reads are open to it.
  mkdir "$WORK/scrape"
  py_check "$README_TMPL" "$WORK/scrape/prometheus.yml" <<'PY'
import re, sys, textwrap, yaml

text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r"^## Metrics\n(.*?)^## Pod Security", text, re.S | re.M)
section = m.group(1) if m else ""
# A text block, not a yaml one: CI renders every yaml block in the README as chart values.
blocks = [textwrap.dedent(b) for b in re.findall(r"^ *```text\n(.*?)^ *```", section, re.S | re.M)]
blocks = [b for b in blocks if "scrape_configs:" in b]
if len(blocks) != 1:
    print(f"FAIL: the Metrics section has {len(blocks)} text blocks with scrape_configs, expected 1")
    sys.exit(0)

# Fill the placeholders in as a reader would. Any other one is the path of the token file.
config = blocks[0].replace("<fullname>", "bl-bridgelink").replace("<namespace>", "bridgelink")
config = re.sub(r"<[^<>\n]+>", "/etc/prometheus/bridgelink-token", config)
with open(sys.argv[2], "w", encoding="utf-8") as f:
    f.write(config)
try:
    jobs = (yaml.safe_load(config) or {}).get("scrape_configs") or []
except yaml.YAMLError as e:
    print(f"FAIL: the README's scrape configuration is not valid YAML: {e}")
    sys.exit(0)

# What Prometheus finds with the endpoints role: a target for each port of each Service, and one for
# every other port its pods declare. Those extra ones carry the Service's name but no endpoint port
# name; a label a target lacks reads as empty.
SERVICE, PORT = "__meta_kubernetes_service_name", "__meta_kubernetes_endpoint_port_name"
CONTAINER = "__meta_kubernetes_pod_container_port_name"
METRICS = "the metrics Service's metrics port"
targets = {
    METRICS: {SERVICE: "bl-bridgelink-metrics", PORT: "metrics", CONTAINER: "metrics"},
    "an HTTP Listener's port on the same pod": {SERVICE: "bl-bridgelink-metrics", CONTAINER: "http-adt"},
    "the pod's 8443 port": {SERVICE: "bl-bridgelink-metrics", CONTAINER: "https"},
    "the BridgeLink Service's port": {SERVICE: "bl-bridgelink-bl", PORT: "https", CONTAINER: "https"},
    "another Service's port named metrics": {SERVICE: "node-exporter", PORT: "metrics", CONTAINER: "metrics"},
}

def scraped(job, labels):
    for r in job.get("relabel_configs") or []:
        action = r.get("action", "replace")
        if action not in ("keep", "drop"):
            continue
        value = r.get("separator", ";").join(labels.get(l, "") for l in r.get("source_labels") or [])
        # Prometheus anchors the expression at both ends.
        if bool(re.fullmatch(str(r.get("regex", "(.*)")), value)) != (action == "keep"):
            return False
    return True

got = [name for name, labels in targets.items() if any(scraped(j, labels) for j in jobs)]
if got == [METRICS]:
    print("PASS: the README's scrape configuration keeps only the metrics Service's metrics port")
else:
    print(f"FAIL: the README's scrape configuration scrapes: {'; '.join(got) or 'nothing'}. Expected only {METRICS}")
PY
  if [ -f "$WORK/scrape/prometheus.yml" ]; then
    chmod a+rx "$WORK" "$WORK/scrape" && chmod a+r "$WORK/scrape/prometheus.yml"
    if out="$(docker run --rm -v "$WORK/scrape:/c:ro" --entrypoint promtool "$PROMTOOL_IMAGE" \
        check config --syntax-only /c/prometheus.yml 2>&1)"; then
      ok "promtool check config accepts the README's scrape configuration"
    else
      bad "promtool check config rejects the README's scrape configuration: $out"
    fi
  fi
fi

# ---- no tracker keys ---------------------------------------------------------------------------
info "No internal tracker keys"
if present "$DASHBOARD" "$RULES" "$SAMPLE" "$README_TMPL"; then
  py_check "$DASHBOARD" "$RULES" "$SAMPLE" "$RULE_TESTS" charts/test/monitoring-test.sh "$README_TMPL" <<'PY'
import re, sys
*files, readme = sys.argv[1:]
key = re.compile(r"\b(IRT|AILAB|OPS)-[0-9]+")
hits = []
for f in files:
    try:
        text = open(f, encoding="utf-8").read()
    except FileNotFoundError:
        continue
    hits += [f"{f}: {m.group(0)}" for m in key.finditer(text)]
m = re.search(r"^## Metrics\n(.*?)^## Pod Security", open(readme, encoding="utf-8").read(), re.S | re.M)
if m:
    hits += [f"{readme} Metrics section: {k.group(0)}" for k in key.finditer(m.group(1))]
if hits:
    print("FAIL: tracker keys in public files: " + ", ".join(hits))
else:
    print("PASS: no tracker key in the monitoring files or the README's Metrics section")
PY
fi

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
