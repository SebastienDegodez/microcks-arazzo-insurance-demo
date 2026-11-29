# Microcks × Arazzo — commercial insurance underwriting demo

**English** · [Français](README.fr.md)

A complete, runnable demo of [Arazzo](https://spec.openapis.org/arazzo/latest.html) workflows in
[Microcks](https://microcks.io), on a realistic case: an underwriting advisor opens a *Multirisk Pro* insurance case for
a company. A .NET orchestrator calls government and internal APIs, and LLM analysts, in sequence or in parallel. The
advisor stays at the heart of the case: they validate the collected data and take the final decision. The LLM analyses
only advise.

Microcks plays every part around the orchestrator:

| # | Microcks role | Where |
|---|---|---|
| 1 | **Mocks real APIs**: CRM, Sirene (INSEE), BODACC, Géorisques, company financials, claims | `contracts/*.openapi.yaml` |
| 2 | **Mocks an LLM**: an OpenAI-compatible chat completions API, tool calls included; it checks that each agent was given the right tools | `contracts/llm-gateway.openapi.yaml` |
| 3 | **Serves MCP tools, two ways**: its own native MCP endpoint (financial-health agent), or behind reShapr, which exposes Géorisques and BODACC as MCP and calls the Microcks mocks (climate agent) | `tools/reshapr/` |
| 4 | **Impersonates the orchestrator**: a stateful, time-driven mock of the orchestrator API, behind a feature flip in the UI | `contracts/underwriting-cases.openapi.yaml` |
| 5 | **Tests the orchestrator as a provider**: Arazzo workflows play the advisor's journey against the orchestrator | `contracts/underwriting.arazzo.yaml` |
| 6 | **Verifies the orchestrator as a consumer**: in a session, Microcks checks that the orchestrator's outgoing calls follow an Arazzo workflow (order, data passed between steps, contract of each call), with injected failures | `tests/UnderwritingOrchestrator.WorkflowTests/` |

> [!IMPORTANT]
> Arazzo support is not in a Microcks release yet. This demo needs Microcks 2.0 built from the `v2/arazzo` branch of
> [SebastienDegodez/microcks](https://github.com/SebastienDegodez/microcks/tree/v2/arazzo). See
> [Prerequisites](#prerequisites).

## Contents

- [The business scenario](#the-business-scenario)
- [Architecture](#architecture)
- [The orchestrator](#the-orchestrator)
- [The contracts and their mocks](#the-contracts-and-their-mocks)
- [Arazzo, provider side: the advisor's journey](#arazzo-provider-side-the-advisors-journey)
- [Arazzo, consumer side: sessions and the .NET tests](#arazzo-consumer-side-sessions-and-the-net-tests)
- [The advisor UI](#the-advisor-ui)
- [The guided demo page (cockpit)](#the-guided-demo-page-cockpit)
- [Prerequisites](#prerequisites)
- [Running the demo](#running-the-demo)
- [Running the tests](#running-the-tests)
- [Configuration](#configuration)
- [Scripts](#scripts)
- [Repository layout](#repository-layout)
- [Known limitations](#known-limitations)
- [Troubleshooting](#troubleshooting)

## The business scenario

The advisor picks a company by its SIREN (French company number) and opens a case. The orchestrator then:

1. checks that the company is a **customer** (CRM); if it is not, the case stops at once;
2. **collects data** in parallel: legal identity (Sirene), legal announcements (BODACC), financial statements, open
   claims and contracts;
3. has an LLM analyst assess the **data quality**;
4. waits for the **advisor to validate the data**, and to correct the declared headcount if needed;
5. runs the **analyses**: climate risk (an LLM agent with two MCP tools, Géorisques and BODACC, served by reShapr),
   financial health (an LLM agent with one MCP tool, the financial statements, served by Microcks itself), open items;
6. produces an **advisory suggestion** (`synthesis`), by an LLM or by a rule;
7. waits for the **advisor's decision**. When the risk is too high for several reasons, the decision is *reinforced*:
   the advisor must acknowledge each reason one by one and write a comment.

Latency is long and random, as with real services: the financial statements take 30 to 60 seconds, for example. That
latency comes from Microcks (`delay` and `delayStrategy` in the contracts), not from the orchestrator.

### Demo companies

The data is consistent across every mock.

| SIREN | Company | City | What happens | Expected suggestion |
|---|---|---|---|---|
| `100000001` | Boulangerie Les Délices du Port | La Rochelle | Healthy, but **high coastal flooding** risk | `ACCEPT_WITH_SURCHARGE`, +15 % |
| `100000002` | Atelier Mécanique Durand | Clermont-Ferrand | Healthy, low risks | `ACCEPT` |
| `100000003` | Transports Express Nord | Lille | **Receivership** at the BODACC: the orchestrator calls no LLM | `REFUSE` (rule) |
| `100000004` | Restaurant Le Vieux Moulin | Avignon | Fragile finances, clay soil, **3 open claims including 1 in litigation**, inconsistent headcount | `REVIEW`, reinforced decision |
| `999999999` | (unknown) | — | **Not a customer**: the case stops after the first step | `NOT_ELIGIBLE` (rule) |

## Architecture

```mermaid
flowchart LR
    advisor([Advisor]) --> ui["Advisor UI<br/>ASP.NET + BFF · :5190"]
    ui -- "feature flip: real" --> orch["Underwriting orchestrator<br/>.NET 10 · :5180"]
    ui -- "feature flip: mock" --> mockOrch

    subgraph microcks ["Microcks · :8080 (v2/arazzo)"]
        direction TB
        mockOrch["Mock of Underwriting cases<br/>(JS dispatcher + store)"]
        apis["REST mocks<br/>Customer accounts · Sirene · BODACC<br/>Company financials · Claims and contracts"]
        mcpNative["Native MCP endpoint<br/>Company financials"]
        llm["LLM gateway mock<br/>OpenAI chat completions"]
        geo["Georisques mock"]
        arazzo["Arazzo documents<br/>runs · sessions · verification"]
    end

    minion["Arazzo minion<br/>Quarkus · :8082"]
    reshapr["reShapr<br/>MCP gateway · :7778"]

    orch -- REST --> apis
    orch -- "chat completions" --> llm
    orch -- "MCP tools/list, tools/call<br/>(climate agent)" --> reshapr
    orch -- "MCP tools/list, tools/call<br/>(financial-health agent)" --> mcpNative
    reshapr -- "REST (Géorisques, BODACC)" --> geo
    reshapr -- REST --> apis
    arazzo <--> minion
    minion -. "provider runs" .-> orch
```

- **Orchestrator** (`orchestrator/`): an ASP.NET Core minimal API. All its dependency URLs are configuration, so it can
  point at Microcks mocks or at real APIs.
- **UI** (`ui/`): static HTML, CSS and ES modules served by a minimal ASP.NET host, plus a BFF that forwards to either
  backend. No front-end build step.
- **Microcks**: the app on port 8080 (web UI on 5173) holds the mocks, the Arazzo documents, the runs and the sessions.
- **Arazzo minion**: a Quarkus worker on port 8082 that plays a workflow (provider runs). The consumer-side verification
  does not need it.
- **reShapr** ([reshapr.io](https://github.com/reshaprio/reshapr)): turns an OpenAPI API into an MCP server. Here it
  exposes the Géorisques and BODACC APIs, which Microcks simulates behind it. It sits outside Microcks: it is a real
  MCP gateway in front of mocked APIs.

## The orchestrator

`orchestrator/` implements `contracts/underwriting-cases.openapi.yaml` on port **5180**.

| Endpoint | Response |
|---|---|
| `POST /underwriting-cases` `{siren, product}` | 202 `{caseId: "case-<siren>", status: "IN_PROGRESS"}` |
| `GET /underwriting-cases/{caseId}` | the case: `status`, `pendingAction`, `steps` (with `dependsOn` and `calls`), `recommendation`, `escalation`… |
| `POST /underwriting-cases/{caseId}/data-review` `{confirmed, corrections: {declaredHeadcount?}, comment}` | 200 the case; 409 `NOT_EXPECTED` outside `DATA_REVIEW` |
| `POST /underwriting-cases/{caseId}/advisor-decision` `{finalDecision, surchargePercent?, comment, acknowledgedReasons?}` | 200 the case, `DECIDED`; 400 `REASONS_NOT_ACKNOWLEDGED` or `COMMENT_REQUIRED`; 409 `NOT_EXPECTED` outside `DECISION` |

Cases are kept in memory, one live case per SIREN.

### A case, end to end

```mermaid
sequenceDiagram
    actor A as Advisor
    participant U as UI + BFF (:5190)
    participant O as Orchestrator (:5180)
    participant M as Microcks mocks (:8080)
    participant R as reShapr (MCP)
    A->>U: open case 100000002
    U->>O: POST /underwriting-cases {siren, product}
    O-->>U: 202 {caseId: case-100000002, IN_PROGRESS}
    loop every 450 ms until DECIDED
        U->>O: GET /underwriting-cases/case-100000002
        O-->>U: case: steps, calls, status, pendingAction
    end
    O->>M: GET /customers/by-siren/100000002 (CRM)
    M-->>O: 200 {customerId: C-1002}
    par collection, staggered starts
        O->>M: GET /siren/100000002
    and
        O->>M: GET /annonces?siren=100000002
    and
        O->>M: GET /companies/100000002/financials (30 to 60 s)
    and
        O->>M: GET /customers/C-1002/open-items
    end
    O->>M: POST /v1/chat/completions (agent data-quality)
    Note over O: WAITING_ADVISOR · pendingAction DATA_REVIEW
    par may start before the advisor
        O->>R: climateRisk: tools/list, tools/call (see below)
        O->>M: chat completions (climate-risk, open-items)
    end
    A->>U: validate the data
    U->>O: POST …/data-review {confirmed, corrections, comment}
    O->>M: chat completions (financial-health, then verdict)
    Note over O: WAITING_ADVISOR · pendingAction DECISION
    A->>U: decide
    U->>O: POST …/advisor-decision {finalDecision, comment, acknowledgedReasons}
    O-->>U: 200 case DECIDED
```

The orchestrator never calls an API twice and never retries. With a CRM 404, it stops after the first call and goes
straight to `DECISION`; with a collective procedure at the BODACC, no `chat/completions` and no MCP call ever leave.

### Scheduling by dependencies

Each step starts **as soon as the steps of its `dependsOn` are done**. There are no blocking phases: the phase number
only serves the display. Dependencies are declared in `orchestrator/Cases/StepCatalog.cs` and exposed in the JSON.

```mermaid
flowchart TD
    checkAccount["checkAccount<br/>CRM"] --> companyIdentity["companyIdentity<br/>Sirene"]
    checkAccount --> legalEvents["legalEvents<br/>BODACC"]
    checkAccount --> financials["financials<br/>Company financials"]
    checkAccount --> openItems["openItems<br/>Claims (customerId from CRM)"]
    companyIdentity --> dataQuality["dataQuality<br/>LLM"]
    financials --> dataQuality
    companyIdentity & legalEvents & financials & openItems & dataQuality --> dataReview{{"dataReview<br/>ADVISOR"}}
    companyIdentity --> climateRisk["climateRisk<br/>LLM + MCP tools (reShapr)"]
    dataQuality --> climateRisk
    openItems --> openItemsReview["openItemsReview<br/>LLM"]
    dataQuality --> openItemsReview
    financials & legalEvents & dataReview --> financialHealth["financialHealth<br/>LLM + MCP tool (Microcks)"]
    climateRisk & openItemsReview & financialHealth & dataReview --> synthesis["synthesis<br/>LLM or rule"]
    synthesis --> advisorDecision{{"advisorDecision<br/>ADVISOR"}}
```

`climateRisk` and `openItemsReview` may start before the advisor validates the data. `financialHealth` may not:
financial data is sensitive.

The case `status` is recomputed at every change: `IN_PROGRESS` while an automatic step runs, is queued or can still
start; `WAITING_ADVISOR` when every remaining step waits for the advisor. `pendingAction` (`DATA_REVIEW`, `DECISION` or
`null`) appears as soon as the action is possible.

Rules the orchestrator applies:

- **Unknown customer** (CRM 404): every other step is `SKIPPED`, the suggestion is `NOT_ELIGIBLE` from a rule, and the
  advisor still confirms it.
- **Collective procedure** at the BODACC: the data is collected and validated, but no LLM or MCP is called. The
  LLM steps are `SKIPPED` and `synthesis` becomes a `REFUSE` rule. Each LLM step checks the BODACC before calling the
  model.
- **No retry**: a failed call fails its step. Each of the 5 APIs is called once per case, the CRM first.
- **Staggered starts**: a step that is ready waits 0.3 to 5 s before it starts.
- **LLM queue**: at most 2 LLM calls at a time per case. Beyond that, a step is `QUEUED`.

### The agents' MCP tools: two examples

Two agents get MCP tools. In OpenAI tool calling, **the model never calls a tool itself**: it answers `tool_calls`,
the orchestrator runs each of them through MCP and sends the results back (`role: tool` messages). The loop is not
hand-written: the orchestrator builds its agents with **Microsoft Agent Framework** (`ChatClientAgent` over the OpenAI
Chat Completions client of `Microsoft.Extensions.AI`) and opens the MCP servers with the **official MCP C# SDK**
(`ModelContextProtocol`). See `orchestrator/Agents/UnderwritingAgents.cs` and `orchestrator/Dependencies/McpTools.cs`.

| | Example 1, "pure Microcks" | Example 2, through reShapr |
|---|---|---|
| Agent | `financial-health` | `climate-risk` |
| MCP server | the native MCP endpoint of the `Company financials` mock (`/mcp/Company%20financials/1.0.0`) | reShapr (`/mcp/reshapr/georisques-1-0-0-default` and `/mcp/reshapr/bodacc-1-0-0-default`), in front of the Microcks mocks |
| Tools | `get_companies_siren_financials` | `get_resultats_rapport_risque`, `get_annonces` |
| Step calls | `MCP`, `LLM`, `MCP`, `LLM` | `MCP`, `MCP`, `LLM`, `MCP`, `MCP`, `LLM` |
| Seen in an Arazzo session | no: the native MCP endpoint does not record its calls in a session | yes: reShapr forwards `x-microcks-session` (and `x-microcks-delay`) to the mocks |

```mermaid
sequenceDiagram
    participant O as Orchestrator (climateRisk)
    participant R as reShapr (MCP)
    participant L as LLM gateway (Microcks)
    participant G as Georisques, BODACC (Microcks)
    O->>R: tools/list (Géorisques server, BODACC server)
    R-->>O: get_resultats_rapport_risque, get_annonces {inputSchema}
    O->>L: chat completions + tools
    Note over L: the JS dispatcher checks the toolset<br/>(400 missing-tools otherwise)
    L-->>O: tool_calls get_resultats_rapport_risque(code_insee, latlon), get_annonces(siren)
    O->>R: tools/call × 2
    R->>G: GET /resultats_rapport_risque, GET /annonces
    G-->>R: natural risks, legal announcements
    R-->>O: tool results
    O->>L: chat completions + role: tool messages
    L-->>O: structured assessment (JSON)
```

What this tests:

- **The application gives the right tools**: the LLM mock checks that each tool-using agent received its expected
  tools with their required arguments. Without them, it answers `400 missing-tools` and the step fails
  (`AnOrchestratorThatForgetsAToolIsCaught`).
- **The MCP gateway does the right call**: in a session, Microcks sees the calls reShapr makes for the model, and checks
  their data: the INSEE code Géorisques receives must be the one Sirene returned
  (`TheClimateAgentToolsGoThroughReshapr`, workflow `climateToolsGoThroughReshapr`).

The MCP SDK handles the protocol (Streamable HTTP, `initialize` then `notifications/initialized`, `Mcp-Session-Id`,
`MCP-Protocol-Version`, closing the session). No tool name is hard-coded in the orchestrator: the model picks the tools
from `tools/list`.

### Reinforced decision

Before the decision, a deterministic rule (`orchestrator/Underwriting/RiskEscalation.cs`, not an LLM) collects the risk
reasons: `UNKNOWN_CUSTOMER`, `COLLECTIVE_PROCEDURE`, `CLIMATE_HIGH`, `FINANCIAL_FRAGILE`, `OPEN_LITIGATION`,
`DATA_INCONSISTENT`. The level is `REINFORCED` from 2 reasons, or as soon as the customer is unknown or under a
collective procedure. The decision then requires every reason in `acknowledgedReasons`, plus a comment.

## The contracts and their mocks

All contracts are generated by `scripts/generate-contracts.py`. Edit the generator, not the YAML files.

Each API is split in three files, so that the API definition does not depend on Microcks:

| File | Kind | Content |
|---|---|---|
| `<api>.openapi.yaml` | OpenAPI 3.0 (main artifact) | the API definition only, in English: paths, schemas, descriptions; no `x-microcks-*`, no examples |
| `<api>.microcks-metadata.yaml` | `APIMetadata` (secondary artifact) | per operation: `dispatcher`, `dispatcherRules` (JavaScript), `delay`, `delayStrategy` |
| `<api>.microcks-examples.yaml` | `APIExamples` (secondary artifact) | the named examples: request parameters and body, response status and body |

Import order matters: the OpenAPI first, then the metadata, then the examples (an example gets its dispatch criteria
from the dispatcher of its operation). `scripts/import-contracts.sh` and the Testcontainers fixture keep that order.
reShapr imports the pure `georisques.openapi.yaml` and `bodacc.openapi.yaml`.

| Microcks name (`info.title` 1.0.0) | Role | Operations |
|---|---|---|
| `Customer accounts` | internal CRM | `GET /customers/by-siren/{siren}` → 200, or 404 `CUSTOMER_NOT_FOUND` |
| `Sirene` | INSEE company register | `GET /siren/{siren}` |
| `BODACC` | legal announcements (also exposed in MCP by reShapr) | `GET /annonces?siren={siren}` |
| `Georisques` | natural risks (also exposed in MCP by reShapr) | `GET /resultats_rapport_risque?code_insee=…&latlon=…` |
| `Company financials` | financial statements (also served by Microcks' native MCP endpoint) | `GET /companies/{siren}/financials` |
| `Claims and contracts` | internal claims and contracts | `GET /customers/{customerId}/open-items` |
| `LLM gateway` | OpenAI-compatible LLM | `POST /v1/chat/completions` (`operationId: createChatCompletion`) |
| `Underwriting cases` | the orchestrator itself | the 4 endpoints above |

Some mock techniques the demo relies on:

- **JavaScript dispatchers**: every scripted dispatcher is `dispatcher: JS` (Microcks' JavaScript engine; the script
  is the body of a `process()` function that returns the name of the response, with `mockRequest`, `store`,
  `requestContext` and `log`). No Groovy.
- **Dispatching the LLM**: the orchestrator adds `metadata: {agent, siren}` to every chat completion. The JS
  dispatcher reads it and picks the example `<agent>-<siren>`, for example `climate-risk-100000001`. For a tool-using
  agent, it first checks the `tools` (else `missing-tools`), then answers `<agent>-<siren>-tool-calls` until the request
  carries `role: tool` messages. Set `LlmGateway:SendMetadata=false` for a real provider that refuses the field.
- **Latency**: each operation declares `delay` and `delayStrategy` in its `APIMetadata` (`fixed`, `random`,
  `random-XX`). A caller can also ask for a latency per request with the `x-microcks-delay` and
  `x-microcks-delay-strategy` headers. reShapr forwards them to the Géorisques and BODACC mocks; the native MCP
  endpoint of Microcks ignores them.
- **Query parameters over MCP**: `Georisques` and `BODACC` use a JS dispatcher rather than `URI_PARAMS`: with
  `URI_PARAMS`, a `tools/call` on Microcks' native MCP endpoint doubles the query string and no example matches.
- **The orchestrator mock** (`Underwriting cases`): a JS dispatcher with the Microcks store. `POST` records the
  start time and random durations; `GET` picks the snapshot from the elapsed time; the two advisor `POST`s record their
  time and answer 409 out of turn. It behaves like the real orchestrator, timing included.

## Arazzo, provider side: the advisor's journey

`contracts/underwriting.arazzo.yaml` (*Commercial underwriting*, Arazzo 1.1.0) and its overlay
`contracts/underwriting.arazzo-metadata.yaml` (`kind: ArazzoMetadata`), which links each source to a Microcks API by name
and version, and `contracts/underwriting.arazzo-examples.yaml` (`kind: ArazzoExamples`), which holds the named examples
(one per SIREN). The Arazzo document itself is never modified at
import.

The workflow **plays the advisor**: it opens a case, waits with `retry` (every 2 s) until the expected action is there,
posts the data validation, then the decision. Arazzo thus checks that the orchestrator **stops and waits for the human**
at the right places. At `DATA_REVIEW`, for example, it checks that `financialHealth` is still `PENDING`.

| Workflow | What it checks |
|---|---|
| `advisorValidatesThenDecides` | The full journey; the advisor follows the suggestion; `DECIDED` |
| `advisorOverridesSuggestion` | The advisor departs from the suggestion with a comment; `followsRecommendation == false` |
| `decisionWithoutCommentIsRefused` | Departing from the suggestion without a comment → 400 |
| `noDecisionBeforeDataReview` | A decision posted during `DATA_REVIEW` → 409 |
| `unknownCustomerNeedsNoAnalysis` | `999999999` → straight to `DECISION`, everything `SKIPPED`, `NOT_ELIGIBLE` |
| `highRiskRequiresReinforcedDecision` | `100000004` → `REINFORCED`; a decision without the reasons → 400; with them → `DECIDED` |
| `collectiveProcedureSkipsAnalyses` | `100000003` → analyses `SKIPPED`, `REFUSE` from a rule |

The same workflows run **against the real orchestrator** (target: implementation `http://localhost:5180`) and **against
the Microcks mock of the orchestrator** (target: mocks). `scripts/run-arazzo.sh` replays every named example against
the mock.

### How a provider-side run flows

```mermaid
sequenceDiagram
    participant C as Client (UI, CI, test)
    participant W as Microcks app
    participant N as Arazzo minion
    participant O as Orchestrator (:5180)
    C->>W: POST /api/workflows/documents/{id}/workflows/advisorValidatesThenDecides/runs<br/>{example or inputs, implementations, validateSchema}
    Note over W: checks the inputs (400 if missing),<br/>resolves the sources and their base URLs
    W-->>C: 201 Location /api/workflows/runs/{runId} · WorkflowResult IN_PROGRESS
    W->>N: POST /api/runs (run specification)
    N-->>W: 202
    N->>O: POST /underwriting-cases
    loop retry every 2 s while pendingAction != DATA_REVIEW
        N->>O: GET /underwriting-cases/{caseId}
    end
    N->>W: POST /api/workflows/runs/{runId}/steps (each step: request, response, criteria)
    N->>O: POST …/data-review, then wait for DECISION, then POST …/advisor-decision
    N->>W: POST /api/workflows/runs/{runId}/outcome (SUCCESS or FAILURE, outputs)
    C->>W: GET /api/workflows/runs/{runId}
    W-->>C: WorkflowResult: steps, outputs, example verdict MATCHES or DOES_NOT_MATCH
```

With the target *mocks*, the minion calls the Microcks mock of `Underwriting cases` instead of the orchestrator. A run
creates no `TestResult`: it is a `WorkflowResult`, listed in the runs history of the document.

> [!NOTE]
> With several source descriptions, Microcks requires each `operationId` to name its source:
> `$sourceDescriptions.underwritingApi.createUnderwritingCase`, not `createUnderwritingCase`.

## Arazzo, consumer side: sessions and the .NET tests

The provider side checks what the orchestrator *answers*. The consumer side checks what it *calls*: did it call the CRM
first, pass the CRM's `customerId` to the claims API, skip no source, stop after a 404?

### How a session works

```mermaid
sequenceDiagram
    participant T as xUnit test
    participant M as Microcks
    participant O as Orchestrator (in-process)
    T->>M: POST /api/workflows/sessions {documentId, workflowId, inputs, failures?}
    M-->>T: 201 {id}
    T->>O: POST /underwriting-cases (header carries the session)
    O->>M: GET /customers/by-siren/100000002 (session propagated)
    O->>M: GET /siren/100000002, /annonces, /financials, /open-items
    Note over M: each call is recorded in the session<br/>and answered consistently (S16)
    T->>M: POST /api/workflows/sessions/{id}/verification
    M-->>T: WorkflowResult: steps PASSED / FAILED, calls received, unexpected calls
    T->>M: DELETE /api/workflows/sessions/{id}
```

- The session travels on each call to the mocks in the `x-microcks-session: <id>` header, or in the W3C baggage
  `baggage: microcks-session=<id>`.
- Microcks checks the **order** of the calls (relaxed by `dependsOn`), the **data** passed between steps (a parameter
  that must come from `$steps.checkAccount.outputs.customerId` must carry that value), and the **contract** of each
  call.
- **Consistent mocks** (S16): within a session, the mocks reflect the values the application sent and the outputs of
  earlier steps.
- **Injected failures** (S17): `failures: {<stepId>: <example>}` makes one step answer with a given example, for this
  session only. That is how a test simulates an unknown customer or a collective procedure.

```mermaid
sequenceDiagram
    participant T as xUnit test
    participant M as Microcks
    participant O as Orchestrator (in-process)
    T->>M: POST /api/workflows/sessions {workflowId: customerUnknownStopsTheCase,<br/>inputs: {siren: 100000002}, failures: {checkAccount: unknown-999999999}}
    Note over M: the step and the example must exist, otherwise 400
    M-->>T: 201 {id}
    T->>O: POST /underwriting-cases {siren: 100000002} (session)
    O->>M: GET /customers/by-siren/100000002 (session)
    M-->>O: 404 CUSTOMER_NOT_FOUND (example unknown-999999999, this session only)
    Note over O: stops: no Sirene, BODACC, financials or claims call
    T->>M: POST /api/workflows/sessions/{id}/verification
    M-->>T: SUCCESS: checkAccount 404, no unexpected call
```

At the same moment, another session, or a caller without a session, still gets the normal `200` from the same CRM mock.

The workflows used here:

- `orchestratorCollectsCompanyData` (*Commercial underwriting*): `checkAccount`, then `companyIdentity`, `legalEvents`,
  `financials` and `openItems` with `dependsOn: [checkAccount]`. `openItems.customerId` must come from
  `$steps.checkAccount.outputs.customerId`.
- `customerUnknownStopsTheCase` (*Commercial underwriting*): `checkAccount` answers 404, and no other call may follow.
- `collectiveProcedureStopsTheAnalyses` (*Commercial underwriting guards*, `contracts/underwriting-guards.arazzo.yaml`):
  that document also links the `LLM gateway`, so a single LLM call after a collective procedure is reported as an
  unexpected call.
- `climateToolsGoThroughReshapr` (*Commercial underwriting agent tools*, `contracts/underwriting-tools.arazzo.yaml`):
  the collection, then the two tool calls reShapr makes for the climate agent: `climateNaturalRisks` (Géorisques, with
  `code_insee` from `$steps.companyIdentity.outputs.inseeCityCode`) and `climateLegalEvents` (a second BODACC call).

### Propagating the session without touching the orchestrator

The tests run the real orchestrator in-process with `WebApplicationFactory<Program>`. The orchestrator gets no new line
of code: the test adds the propagation from outside
(`tests/UnderwritingOrchestrator.WorkflowTests/Infrastructure/MicrocksSessionPropagation.cs`):

- an `IStartupFilter` reads the session of the incoming request (header or baggage) into an `AsyncLocal`, which flows
  into the background work of the case;
- `ConfigureHttpClientDefaults` adds a `DelegatingHandler` to every `IHttpClientFactory` client (REST, MCP and LLM)
  that writes `x-microcks-session` on each outgoing call. The OpenAI and MCP SDK clients of the orchestrator send
  through the handlers of the named clients `llm-gateway` and `mcp`, so they carry it too; reShapr then forwards it to
  the mocks.

> [!TIP]
> In .NET 10, the **W3C baggage propagates on its own**: a case posted with `baggage: microcks-session=<id>` to an
> orchestrator *without* the handler still carries the session on its outgoing REST and LLM calls, including the calls
> made after the data review (measured before the move to the agent and MCP SDKs). The `x-microcks-session` header alone does not propagate without help.

### The tests

`tests/UnderwritingOrchestrator.WorkflowTests/` (xUnit v3, `Testcontainers`,
`Microsoft.AspNetCore.Mvc.Testing`). Each test opens its own session and its own orchestrator, so the suite runs in
parallel in about a minute (Microcks' native MCP endpoint ignores `x-microcks-delay`: the financial statements tool
keeps its 30 to 60 s latency).

| Test | What it shows |
|---|---|
| `TheUnderwritingOrchestratorFollowsTheWorkflow` | A whole case, green, even when the 4 collection calls arrive in a different order |
| `AnOrchestratorThatSendsTheSirenToClaimsIsCaught` | Planted bug: the claims are fetched with the SIREN. The mock answers 200, the orchestrator sees nothing wrong, the verification says `` `openItems` path `customerId` should come from `$steps.checkAccount.outputs.customerId` (C-1002), got 100000002 `` |
| `AnOrchestratorThatSkipsBodaccIsCaught` | Planted bug: a "cache" answers instead of the BODACC → `` step `legalEvents` missing `` |
| `AnOrchestratorThatSendsTheSiretToSireneIsCaught` | Planted bug: Sirene gets the SIRET → `` `companyIdentity` path `siren` should come from `$inputs.siren` ``… |
| `TheOrchestratorApiHonoursTheAdvisorJourney` | Provider side: a run started through the Microcks API plays the advisor's journey against the orchestrator, while a session verifies its outgoing calls (needs the Arazzo minion) |
| `AnUnknownCustomerStopsTheCase` | Injected CRM 404: that call only, nothing after |
| `ACollectiveProcedureStopsTheAnalyses` | Injected collective procedure: the 5 collection calls, no LLM call |
| `TwoCasesInParallelStayIsolated` | Two sessions at the same time on the same mocks: the failure injected in one never reaches the other |
| `AnOrchestratorThatForgetsAToolIsCaught` | Planted bug: the BODACC tool never reaches the model. The LLM mock answers `400 missing-tools`, `climateRisk` fails after `MCP`, `MCP`, `LLM` |
| `TheClimateAgentToolsGoThroughReshapr` | Example 2 end to end: the model's tool calls go through reShapr to the Géorisques and BODACC mocks, and the session checks them (needs reShapr and `RESHAPR_MCP_URL`) |

The planted bugs are `DelegatingHandler`s added to the orchestrator's HTTP clients (`Infrastructure/Sabotage.cs`), so
the orchestrator's code stays untouched.

## The advisor UI

`ui/` on port **5190**: the advisor's workstation.

- **Feature flip** in the header: *.NET orchestrator ⇄ Microcks (mock)*, kept in `localStorage`, with a badge that always
  says which backend answered.
- **The advisor's two checkpoints**: the data validation (collected data, data quality alerts, headcount correction)
  and the decision (the advisor chooses; the suggestion stays aside, labelled advisory; in `REINFORCED`, each reason is
  acknowledged one by one).
- **Tabs**: 360° view, Company, Risks (with an illustrative map drawn by the page, no external tiles), Finances,
  Claims & contracts, Timeline (lanes over time with `dependsOn` arrows and the LLM queue), Board, Call log.
- **"Understand" mode**: a side panel that animates the real calls at each poll: request packets, the Microcks frame,
  reShapr outside it, the advisor's POSTs. In mock mode, only the UI ⇄ Microcks exchange moves, because nothing is
  called downstream.

### The feature flip: Microcks plays the orchestrator

```mermaid
sequenceDiagram
    actor A as Advisor
    participant U as UI
    participant B as BFF (:5190)
    participant M as Microcks: Underwriting cases mock
    participant S as Microcks store
    A->>U: open case 100000004 (mode Microcks (mock))
    U->>B: POST /bff/microcks/underwriting-cases
    B->>M: POST /rest/Underwriting+cases/1.0.0/underwriting-cases
    M->>S: start time + random durations for case-100000004 (TTL 2 h)
    M-->>U: 202 (X-Backend: microcks)
    loop every 450 ms
        U->>B: GET /bff/microcks/underwriting-cases/case-100000004
        B->>M: GET …/underwriting-cases/case-100000004
        M->>S: elapsed time?
        M-->>U: the snapshot for that moment: running steps, then DATA_REVIEW
    end
    A->>U: validate, then decide
    U->>B: POST …/data-review, POST …/advisor-decision
    B->>M: forwards
    M->>S: record the time (409 out of turn)
    M-->>U: next snapshots, then DECIDED
```

No API, LLM or MCP is called in this mode: the *Understand* panel only animates the UI ⇄ Microcks exchange.

The BFF routes: `/bff/orchestrator/**` → `:5180`, `/bff/microcks/**` → the `Underwriting cases` mock, `/bff/health`.
URL parameters: `?backend=orchestrator|microcks`, `&comprendre=1`, `&tab=timeline`.

## The guided demo page (cockpit)

`cockpit/` holds a single page that presents Arazzo in Microcks and **drives Microcks live**: every *Run* button calls
the Microcks REST API (or a whitelisted script), and the page shows what was really called — a Microcks mock or a real
application — step by step, with an animated diagram replayed from the real run.

| Part | What it is |
|---|---|
| `cockpit/web/index.html` | The page: the problem, Arazzo in one minute, what it brings, the guided demo (tabs below), architecture, discussion points, Q&A, status |
| `cockpit/web/qa.json` | The questions and answers shown on the page |
| `cockpit/server.py` | A small Python proxy on `127.0.0.1:8090`: `/api/` and `/rest/` → Microcks, `/saga/` → `:5080`, `/saga-buggy/` → `:5081`, `/orchestrator/` → `:5180`, `/demo/<name>` → a whitelisted script of `cockpit/scripts/` |
| `cockpit/samples/` | The Arazzo samples the page plays: a .NET Pastry order saga with compensation (and a buggy twin), Pastry scenarios, retry/end on a stateful mock, OAuth 2.0 client credentials, an Arazzo 1.1 + AsyncAPI document |
| `cockpit/scripts/` | Start/stop/reset Microcks (app, minion, web UI) from a `v2/arazzo` build, import the samples, start the saga apps |
| `cockpit/tests/cockpit-check.js` | Plays every scenario of every tab with Playwright and takes screenshots |

What happens behind a *Run* button:

```mermaid
sequenceDiagram
    participant P as Page (browser)
    participant S as server.py (:8090)
    participant W as Microcks app
    participant N as Arazzo minion
    participant X as Target: Microcks mock or real app (:5080, :5180…)
    P->>S: POST /api/workflows/documents/{id}/workflows/{wf}/runs
    S->>W: forwards (same path, same body)
    W-->>P: 201 WorkflowResult IN_PROGRESS
    W->>N: POST /api/runs
    loop each step
        N->>X: the real HTTP call
        N->>W: POST /api/workflows/runs/{runId}/steps
    end
    loop until the run ends
        P->>S: GET /api/workflows/runs/{runId}
        S->>W: forwards
        W-->>P: steps so far: URL, status, criteria
    end
    Note over P: the page tells mock from real app by the URL called,<br/>then replays the animated diagram from these steps
    P->>S: POST /demo/start-saga (a button that runs a script)
    S-->>P: the script's output (whitelisted scripts only)
```

The guided demo tabs:

- **Saga**: the minion tests the real .NET saga app while Microcks mocks its dependencies (stock, payment, delivery);
  a refused card must be compensated; the buggy app is caught.
- **Consumer side**: the saga app is verified in a Microcks session: order of its calls, data passed between steps,
  an injected payment failure, and the buggy app that forgets to release the stock.
- **Insurance**: the real cases of this repository's orchestrator, driven from the page: a session on the real
  orchestrator (`:5180`), an injected unknown customer, the advisor journey run against it, and the 3 planted bugs
  (`cockpit/scripts/insurance-bug.sh` runs one test).
- **Pastry**, **Retry & end**, **OIDC**: recorded examples, `retry`/`end` on a stateful mock, an OAuth 2.0 flow.
- **Async · Arazzo 1.1**: the document is imported and its AsyncAPI source linked; the run is refused for now.

Run it (Microcks built from `v2/arazzo`, see [Prerequisites](#prerequisites)):

```bash
MICROCKS_SRC=../microcks cockpit/scripts/up.sh   # Microcks + minion if needed, saga app, samples, page
open http://localhost:8090
```

`MICROCKS_SRC` defaults to `microcks` next to this repository; the database is `arazzo-demo-v2` (`MICROCKS_DB`).
`cockpit/scripts/reset.sh` empties the demo database, restarts Microcks and imports every sample again, the insurance contracts included. Logs go to
`.run/cockpit/`. The scripts use `zsh` (macOS default shell).

## Prerequisites

| Tool | Used for |
|---|---|
| .NET SDK 10 | orchestrator, UI, tests |
| Java 25 and Maven | building Microcks from `v2/arazzo` |
| Docker (Compose v2.24+) | MongoDB, reShapr, Testcontainers |
| Node.js, `curl`, `jq` | reShapr CLI, scripts |
| Python 3 | `scripts/generate-contracts.py` (only to regenerate the contracts) |

### Build Microcks with Arazzo

```bash
git clone -b v2/arazzo https://github.com/SebastienDegodez/microcks.git microcks
cd microcks
mvn -Pprod -DskipTests install
(cd web-ui && npm ci)   # the web UI (SvelteKit), served on :5173 by cockpit/scripts/start-microcks.sh

# Uber image, for the Testcontainers tests
docker build -f distro/uber/src/main/docker/Dockerfile.jvm -t microcks-uber:v2-arazzo distro/uber
```

### Run Microcks and the Arazzo minion

The demo expects Microcks on `http://localhost:8080` without authentication, and the Arazzo minion on
`http://localhost:8082`. `cockpit/scripts/start-microcks.sh` starts them with the web UI; by hand, from the built jars:

```bash
docker run -d --name microcks-arazzo-mongo -p 27017:27017 mongo:4.4.29

KEYCLOAK_ENABLED=false MONGODB_DATABASE=arazzo-demo-v2 WORKFLOW_MINION_URL=http://localhost:8082 \
  java -jar app/target/quarkus-app/quarkus-run.jar

java -Dquarkus.http.port=8082 -Dmicrocks.url=http://localhost:8080 \
  -jar minions/arazzo/target/quarkus-app/quarkus-run.jar
```

> [!NOTE]
> Microcks 2.0 reads the minion URL from `WORKFLOW_MINION_URL` (`workflow-minion.url`, default `http://localhost:8082`).
> `ARAZZO_MINION_URL`, the variable of `feature/arazzo`, is ignored.

## Running the demo

```bash
scripts/start-demo.sh
```

The script checks Microcks and the minion, starts reShapr if needed (`scripts/start-reshapr.sh`), imports the contracts
(`scripts/import-contracts.sh`), then builds and starts the orchestrator and the UI.

| What | URL |
|---|---|
| Advisor UI | http://localhost:5190 |
| Orchestrator | http://localhost:5180 |
| Microcks workflows | http://localhost:5173/workflows (document *Commercial underwriting*) |
| reShapr console | http://localhost:5555 |
| MCP endpoints (reShapr) | http://localhost:7778/mcp/reshapr/georisques-1-0-0-default, http://localhost:7778/mcp/reshapr/bodacc-1-0-0-default |
| MCP endpoint (Microcks) | http://localhost:8080/mcp/Company%20financials/1.0.0 |

Stop with `scripts/stop-demo.sh` (orchestrator and UI), or `scripts/stop-demo.sh --all` (reShapr too). Microcks keeps
running.

### A suggested walkthrough

1. Open `100000002` with the real orchestrator and the *Understand* panel: the CRM first, then the 4 sources in
   parallel, the data quality analysis, then the case waits for you.
2. Validate the data: `financialHealth` starts only now, while `climateRisk` may already be done. Follow the climate
   agent: `tools/list` on reShapr, the model asking for both tools, the orchestrator running them through reShapr
   (Géorisques, BODACC), the model again. Then the financial-health agent, whose tool is served by Microcks itself.
3. Decide. Then open `100000004`: the decision is reinforced, with 4 reasons to acknowledge.
4. Open `100000003`: the collective procedure stops the analyses, no LLM is called.
5. Flip to *Microcks (mock)* and replay: same journey, but only the UI ⇄ Microcks exchange moves.
6. In Microcks, run `advisorValidatesThenDecides` against the orchestrator, then against the mock.
7. Run the tests: the 3 planted bugs are caught.

## Running the tests

```bash
cd tests/UnderwritingOrchestrator.WorkflowTests

# Testcontainers: Microcks starts in a container (image microcks-uber:v2-arazzo), the contracts are imported at startup
dotnet test --logger "console;verbosity=detailed"

# Against the running stack (Microcks :8080, minion :8082, contracts imported)
../../scripts/import-contracts.sh
MICROCKS_URL=http://localhost:8080 dotnet test --logger "console;verbosity=detailed"

# One test, for the stage
MICROCKS_URL=http://localhost:8080 dotnet test --logger "console;verbosity=detailed" \
  --filter "FullyQualifiedName~AnOrchestratorThatSendsTheSirenToClaimsIsCaught"

# Example 2 through reShapr (scripts/start-reshapr.sh first)
MICROCKS_URL=http://localhost:8080 RESHAPR_MCP_URL=http://localhost:7778 dotnet test \
  --logger "console;verbosity=detailed" --filter "FullyQualifiedName~TheClimateAgentToolsGoThroughReshapr"
```

Without `RESHAPR_MCP_URL`, the climate tools use Microcks' native MCP endpoints and the reShapr test is skipped.

Each test prints Microcks' verdict: the steps, then the calls received in the session.

| | Running stack | Testcontainers |
|---|---|---|
| Consumer side tests (8) | green | green |
| `TheClimateAgentToolsGoThroughReshapr` | green with `RESHAPR_MCP_URL`, skipped otherwise | skipped |
| `TheOrchestratorApiHonoursTheAdvisorJourney` (provider side) | green | skipped: the Arazzo minion has no image yet |

## Configuration

The orchestrator reads `orchestrator/appsettings.json`. Any key can be overridden by an environment variable, for
example `Llm__MaxConcurrency=1`.

| Key | Default |
|---|---|
| `Services:CustomerAccounts`, `Sirene`, `Bodacc`, `CompanyFinancials`, `ClaimsAndContracts` | the Microcks mocks `http://localhost:8080/rest/<Name>/1.0.0/` |
| `Mcp:Georisques`, `Mcp:Bodacc` | reShapr `http://localhost:7778/mcp/reshapr/georisques-1-0-0-default`, `…/bodacc-1-0-0-default` (climate agent) |
| `Mcp:CompanyFinancials` | Microcks' native MCP endpoint `http://localhost:8080/mcp/Company%20financials/1.0.0` (financial-health agent) |
| `LlmGateway:BaseUrl`, `ApiKey`, `Model`, `SendMetadata`, `TimeoutSeconds` | the mocked LLM `http://localhost:8080/rest/LLM+gateway/1.0.0/` |
| `LlmGateway:DelayOverrides:<agent>:{Delay,Strategy}` | none, e.g. `financial-health`: 50000 ms, `random-20` |
| `Demo:MicrocksDelayOverride:{Delay,Strategy}` | empty; applies to every REST, MCP and LLM call |
| `Llm:MaxConcurrency`, `Llm:MaxToolRounds` | 2, 3 |
| `Orchestration:StartJitterMilliseconds:{Min,Max}` | 300, 5000 |
| `Orchestration:ServiceDelayMilliseconds`, `LlmDelayMilliseconds` | 0 (only useful against real APIs) |

A per-agent `DelayOverrides` entry wins over `Demo:MicrocksDelayOverride`. To make everything fast, set both to 0.

**Use Microcks' native MCP servers for the climate agent too** instead of reShapr (Microcks ignores the latency headers
on that path, and does not record those calls in a session):

```bash
Mcp__Georisques=http://localhost:8080/mcp/Georisques/1.0.0 Mcp__Bodacc=http://localhost:8080/mcp/BODACC/1.0.0 dotnet run
```

**Plug in a real LLM** (`BaseUrl` without `/v1`):

```bash
LlmGateway__BaseUrl=https://api.openai.com LlmGateway__ApiKey=sk-... LlmGateway__Model=gpt-4o-mini \
LlmGateway__SendMetadata=false dotnet run
```

## Scripts

| Script | What it does |
|---|---|
| `scripts/start-demo.sh` | Starts reShapr if needed, imports the contracts, builds and starts the orchestrator and the UI |
| `scripts/stop-demo.sh [--all]` | Stops the orchestrator and the UI (`--all`: reShapr too) |
| `scripts/import-contracts.sh [file...]` | Imports the contracts, Arazzo documents and overlays into Microcks; idempotent |
| `scripts/generate-contracts.py` | Generates every file of `contracts/` |
| `scripts/verify-mocks.sh` | Checks that every mock answers for every SIREN with its contract latency, MCP included, then drives the orchestrator mock like an advisor (about 3 min) |
| `scripts/run-arazzo.sh [workflowId...]` | Replays the named examples of the Arazzo workflows against the mocks |
| `scripts/start-reshapr.sh` | Starts reShapr (Docker Compose) and exposes the Géorisques and BODACC mocks as MCP endpoints |
| `scripts/stop-reshapr.sh [--purge]` | Stops reShapr (`--purge`: deletes its database volume) |

## Repository layout

```text
contracts/      OpenAPI definitions, their Microcks metadata and examples, Arazzo documents, their ArazzoMetadata and ArazzoExamples (generated)
orchestrator/   .NET 10 underwriting orchestrator (minimal API)
  Cases/          case model, the 12 steps and their dependsOn, in-memory store
  Underwriting/   workflow, step runner, LLM queue, advisor endpoints, risk escalation, rules
  Dependencies/   REST clients, MCP tools (official MCP C# SDK), call journal and Microcks latency handlers
  Agents/         LLM agents (Microsoft Agent Framework over OpenAI Chat Completions) and advisory prompts
ui/             advisor UI: ASP.NET host + BFF, wwwroot (no build), Playwright e2e tests
tests/          UnderwritingOrchestrator.WorkflowTests: consumer-side and provider-side Arazzo tests
tools/reshapr/  Docker Compose files and CLI for reShapr
scripts/        start, stop, import, verify, replay
cockpit/        guided demo page: web page, Python proxy, samples, scripts, Playwright check
SCENARIO.md     the detailed scenario, in French: the contract between contracts, orchestrator and UI
```

## Known limitations

- **One case per SIREN**: `caseId` is `case-<siren>`. Reposting a SIREN replaces the case, but the calls already
  started by the old one finish. Tests use one orchestrator per test.
- **Async steps are not run**: Microcks reads Arazzo 1.1 AsyncAPI sources but does not run their steps yet.
- **The Arazzo minion has no image**: provider-side runs need the minion started from its jar.
- **Microcks' native MCP endpoint**: it ignores the `x-microcks-delay` headers and does not record its calls in an
  Arazzo session. To see tool calls in a session, put an MCP gateway such as reShapr in front of the REST mocks.
- **Mocks out of session**: some examples are picked in Microcks' storage order. For a SIREN no example knows, a case
  may mix several companies. Inside a session, the verification stays correct.
- Still observed in Microcks `v2/arazzo`, to be reported: `POST /api/workflows/sessions` without `documentId` answers 500
  instead of 400; a run against implementations needs a base URL for every source of the document, even the sources
  the workflow does not call.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| Import refused: `Ambiguous operationId …: the document has several source descriptions` | Qualify the `operationId` with its source: `$sourceDescriptions.<source>.<operationId>`. |
| Import of `*.arazzo-metadata.yaml` or `*.arazzo-examples.yaml` refused: the Arazzo document is not imported | Import the Arazzo document first; `import-contracts.sh` keeps that order. |
| Runs never start, the minion log stays silent | The minion is not at `WORKFLOW_MINION_URL` (`ARAZZO_MINION_URL` is ignored by Microcks 2.0). |
| The verification reports every step `missing` and no call | The session did not reach the mocks. Check the header or the baggage on the outgoing calls. |
| `400 … no base URL for source …` when running against implementations | Pass a URL for every source of the document, mocks included. |
| The UI shows nothing in *Microcks (mock)* mode | The `Underwriting cases` mock is not imported: run `scripts/import-contracts.sh`. `/bff/health` tells which backend answers. |
| Port 7777 already taken | reShapr's gateway is mapped to 7778 here, on purpose. |
| A tool-using step fails with `LLM : réponse HTTP 400` | The LLM mock did not find the expected tools (`missing-tools`): check that the MCP endpoints of `Mcp:*` answer `tools/list`. |
| The BODACC tool times out through reShapr | Its mock answers in up to 30 s: `docker-compose.demo.yml` raises reShapr's backend timeout to 35 s. |

## Disclosure

This demo was built with the help of generative AI (Claude Code), under human review. It is a demo: the companies,
SIRENs and data are fictitious, and the design is only *inspired* by an insurer design system, with no real brand.
