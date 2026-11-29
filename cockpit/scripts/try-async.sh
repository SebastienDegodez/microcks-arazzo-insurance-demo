#!/bin/zsh
# Imports the Arazzo 1.1 AsyncAPI sample (S28): the contracts, the document and its ArazzoMetadata are accepted and the
# sources are linked, but Microcks refuses to run a workflow with async steps yet.
source ${0:A:h}/env.sh
D=$SAMPLES/async-order-events
M=$MICROCKS_URL
up() { echo "POST /api/artifact/upload  ${1:t}"; curl -s -w ' [HTTP %{http_code}]\n' -F "file=@$1" "$M/api/artifact/upload?mainArtifact=$2"; }
up $D/pastry-order-intake.openapi.yaml true
up $D/pastry-order-events.asyncapi.yaml true
up $D/order-confirmation.arazzo.yaml true
up $D/order-confirmation.arazzo-metadata.yaml false
echo
echo "GET /api/workflows/documents  → Pastry order confirmation"
curl -s $M/api/workflows/documents | python3 -c '
import json, sys
for d in json.load(sys.stdin):
    if d["title"] != "Pastry order confirmation": continue
    print("  Arazzo", d["formatVersion"])
    for s in d["sources"]:
        l = s["link"]
        print("  source", l["sourceName"], "→", (l.get("apiName", "?") + " " + l.get("apiVersion", "")) if l["linked"] else "non liée", s.get("apiType", ""))
    for w in d["workflows"]:
        st = w["status"]
        print("  workflow", st["workflowId"], "runnable:", st["runnable"])
        for r in st["reasons"]: print("    raison :", r)
        print("DOC", d["id"], st["workflowId"])
' | tee /dev/stderr | awk '/^DOC/ {print $2, $3}' > $LOGS/.try-async 2>/dev/null
read DOC WF < $LOGS/.try-async; rm -f $LOGS/.try-async
echo
echo "POST /api/workflows/documents/$DOC/workflows/$WF/runs"
curl -s -w '\n[HTTP %{http_code}]\n' -H 'Content-Type: application/json' -d '{"inputs":{"pastry":"Eclair Cafe","quantity":2}}' "$M/api/workflows/documents/$DOC/workflows/$WF/runs"
