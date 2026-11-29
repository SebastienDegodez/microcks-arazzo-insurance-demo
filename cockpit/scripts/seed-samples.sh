#!/bin/zsh
# Imports the Arazzo samples (pastry-scenarios, order-tracking, oidc): contracts and Arazzo documents as main
# artifacts, then their ArazzoMetadata (source links) and
# ArazzoExamples (expected runs) as secondary artifacts.
source ${0:A:h}/env.sh
A=$SAMPLES
upload() { printf "%-60s " ${1#$A/}; curl -s -w ' [%{http_code}]\n' -F "file=@$1" "$MICROCKS_URL/api/artifact/upload?mainArtifact=$2"; }
for f in $A/APIPastry-openapi.yaml $A/pastry-scenarios/pastry-scenarios.arazzo.yaml \
         $A/order-tracking/order-status.openapi.yaml $A/order-tracking/order-tracking.arazzo.yaml \
         $A/oidc/identity-provider.openapi.yaml $A/oidc/pastry-admin.openapi.yaml \
         $A/oidc/oidc-client-credentials.arazzo.yaml; do
  upload $f true
done
for f in $A/pastry-scenarios/pastry-scenarios.arazzo-metadata.yaml $A/pastry-scenarios/pastry-scenarios.arazzo-examples.yaml \
         $A/order-tracking/order-tracking.arazzo-metadata.yaml $A/oidc/oidc-client-credentials.arazzo-metadata.yaml; do
  upload $f false
done
curl -s $MICROCKS_URL/api/workflows/documents | python3 -c 'import sys,json; [print(d["id"], d["title"]) for d in json.load(sys.stdin)]'
