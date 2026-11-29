# Arazzo samples

[Arazzo](https://spec.openapis.org/arazzo/latest.html) documents that chain the operations of APIs known to Microcks,
with the contracts they use and their overlays: an `ArazzoMetadata` links each source description of a document to a
Microcks API by name and version, an `ArazzoExamples` records named examples of its workflows.

| Case | What it shows |
|---|---|
| [`pastry-scenarios/`](pastry-scenarios/) | Data passing between two steps of API Pastry, a scenario the mock examples do not support, and recorded examples whose expected outputs are checked. |
| [`order-tracking/`](order-tracking/) | Polling a stateful mock with `retry` actions, ending a workflow early with an `end` action, and a response that breaks its schema (order 13). |
| [`oidc/`](oidc/) | OAuth 2.0 client credentials: getting a token from an identity provider, then calling a protected API with it, plus two refusals. |
| [`async-order-events/`](async-order-events/) | Arazzo 1.1: an HTTP call followed by the Kafka event that confirms it. **Imported and linked, not run yet.** |

## Import

Import the contracts and the Arazzo documents as main artifacts, then the overlays as secondary artifacts (from the
repository root; `cockpit/scripts/seed-samples.sh` does it for every sample):

```bash
MICROCKS_URL=http://localhost:8080
# Contracts first, then the Arazzo document.
curl -F "file=@cockpit/samples/APIPastry-openapi.yaml" "$MICROCKS_URL/api/artifact/upload?mainArtifact=true"
curl -F "file=@cockpit/samples/pastry-scenarios/pastry-scenarios.arazzo.yaml" "$MICROCKS_URL/api/artifact/upload?mainArtifact=true"
# The ArazzoMetadata links the source descriptions, the ArazzoExamples brings the recorded examples.
curl -F "file=@cockpit/samples/pastry-scenarios/pastry-scenarios.arazzo-metadata.yaml" "$MICROCKS_URL/api/artifact/upload?mainArtifact=false"
curl -F "file=@cockpit/samples/pastry-scenarios/pastry-scenarios.arazzo-examples.yaml" "$MICROCKS_URL/api/artifact/upload?mainArtifact=false"
```

The same works from the import dialog of the UI (http://localhost:5173). The workflows then show on the
**Workflows** page, where they can be run against the Microcks mocks or against implementations.
