#!/bin/zsh
# Imports the Pastry order saga sample: the contracts of the saga dependencies and of its Orders API, the Arazzo
# documents (provider side: pastry-order-saga, consumer side: pastry-order-saga-calls), their ArazzoMetadata (source
# links) and their ArazzoExamples (recorded examples).
source ${0:A:h}/env.sh
D=$SAMPLES/pastry-order-saga
for f in pastry-stock.openapi.yaml payment.openapi.yaml delivery.openapi.yaml pastry-orders.openapi.yaml pastry-order-saga.arazzo.yaml pastry-order-saga-calls.arazzo.yaml; do
  printf "%-44s " $f; curl -s -w ' [%{http_code}]\n' -F "file=@$D/$f" "$MICROCKS_URL/api/artifact/upload?mainArtifact=true"
done
for f in pastry-order-saga.arazzo-metadata.yaml pastry-order-saga-calls.arazzo-metadata.yaml \
         pastry-order-saga.arazzo-examples.yaml pastry-order-saga-calls.arazzo-examples.yaml; do
  printf "%-44s " $f; curl -s -w ' [%{http_code}]\n' -F "file=@$D/$f" "$MICROCKS_URL/api/artifact/upload?mainArtifact=false"
done
curl -s $MICROCKS_URL/api/workflows/documents | python3 -c 'import sys,json; [print(d["id"], d["title"]) for d in json.load(sys.stdin) if d["title"].startswith("Pastry order saga")]'
