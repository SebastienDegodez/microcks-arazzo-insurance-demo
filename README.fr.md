# Microcks × Arazzo — démo de souscription d'assurance entreprise

[English](README.md) · **Français**

Une démo complète et exécutable des workflows [Arazzo](https://spec.openapis.org/arazzo/latest.html) dans
[Microcks](https://microcks.io), sur un cas réaliste : un conseiller souscription ouvre un dossier d'assurance
*Multirisque Pro* pour une entreprise. Un orchestrateur .NET appelle des API de l'État et des API internes, ainsi que des
analystes LLM, à la chaîne ou en parallèle. Le conseiller reste au cœur du dossier : il valide les données collectées et
prend la décision finale. Les analyses LLM ne font qu'éclairer.

Microcks joue tous les rôles autour de l'orchestrateur :

| # | Rôle de Microcks | Où |
|---|---|---|
| 1 | **Mocke de vraies API** : CRM, Sirene (INSEE), BODACC, Géorisques, bilans, sinistres | `contracts/*.openapi.yaml` |
| 2 | **Mocke un LLM** : une API chat completions compatible OpenAI, appels d'outils compris ; il vérifie que chaque agent a reçu les bons outils | `contracts/llm-gateway.openapi.yaml` |
| 3 | **Sert des outils MCP, de deux façons** : par son propre endpoint MCP natif (agent santé financière), ou derrière reShapr, qui expose Géorisques et BODACC en MCP et appelle les mocks Microcks (agent climat) | `tools/reshapr/` |
| 4 | **Se fait passer pour l'orchestrateur** : un mock à état, piloté par le temps, de l'API de l'orchestrateur, derrière un feature flip dans l'IHM | `contracts/underwriting-cases.openapi.yaml` |
| 5 | **Teste l'orchestrateur côté fournisseur** : des workflows Arazzo jouent le parcours du conseiller contre l'orchestrateur | `contracts/underwriting.arazzo.yaml` |
| 6 | **Vérifie l'orchestrateur côté consommateur** : dans une session, Microcks vérifie que les appels sortants de l'orchestrateur suivent un workflow Arazzo (ordre, données passées d'une étape à l'autre, contrat de chaque appel), avec des pannes injectées | `tests/UnderwritingOrchestrator.WorkflowTests/` |

> [!IMPORTANT]
> Le support d'Arazzo n'est pas encore dans une version publiée de Microcks. Cette démo demande un Microcks 2.0 construit
> depuis la branche `v2/arazzo` de
> [SebastienDegodez/microcks](https://github.com/SebastienDegodez/microcks/tree/v2/arazzo). Voir
> [Prérequis](#prérequis).

## Sommaire

- [Le scénario métier](#le-scénario-métier)
- [Architecture](#architecture)
- [L'orchestrateur](#lorchestrateur)
- [Les contrats et leurs mocks](#les-contrats-et-leurs-mocks)
- [Arazzo côté fournisseur : le parcours du conseiller](#arazzo-côté-fournisseur--le-parcours-du-conseiller)
- [Arazzo côté consommateur : les sessions et les tests .NET](#arazzo-côté-consommateur--les-sessions-et-les-tests-net)
- [L'IHM du conseiller](#lihm-du-conseiller)
- [La page de démo pilotée (cockpit)](#la-page-de-démo-pilotée-cockpit)
- [Prérequis](#prérequis)
- [Lancer la démo](#lancer-la-démo)
- [Lancer les tests](#lancer-les-tests)
- [Configuration](#configuration)
- [Scripts](#scripts)
- [Organisation du dépôt](#organisation-du-dépôt)
- [Limites connues](#limites-connues)
- [Dépannage](#dépannage)

## Le scénario métier

Le conseiller choisit une entreprise par son SIREN et ouvre un dossier. L'orchestrateur, ensuite :

1. vérifie que l'entreprise est **cliente** (CRM) ; si elle ne l'est pas, le dossier s'arrête aussitôt ;
2. **collecte les données** en parallèle : identité légale (Sirene), annonces légales (BODACC), bilans, sinistres et
   contrats en cours ;
3. fait évaluer la **qualité des données** par un analyste LLM ;
4. attend que le **conseiller valide les données**, et corrige l'effectif déclaré si besoin ;
5. lance les **analyses** : risque climatique (un agent LLM avec deux outils MCP, Géorisques et BODACC, servis par
   reShapr), santé financière (un agent LLM avec un outil MCP, les comptes annuels, servi par Microcks lui-même),
   encours ;
6. produit une **suggestion consultative** (`synthesis`), par un LLM ou par une règle ;
7. attend la **décision du conseiller**. Quand le risque est trop important pour plusieurs raisons, la décision est
   *renforcée* : le conseiller doit reconnaître chaque raison une à une et écrire un commentaire.

Les temps sont longs et aléatoires, comme avec de vrais services : les bilans prennent 30 à 60 secondes, par exemple.
Cette latence vient de Microcks (`delay` et `delayStrategy` dans les contrats), pas de l'orchestrateur.

### Entreprises de démo

Les données sont cohérentes dans tous les mocks.

| SIREN | Entreprise | Ville | Ce qui se passe | Suggestion attendue |
|---|---|---|---|---|
| `100000001` | Boulangerie Les Délices du Port | La Rochelle | Saine, mais risque **submersion marine fort** | `ACCEPT_WITH_SURCHARGE`, +15 % |
| `100000002` | Atelier Mécanique Durand | Clermont-Ferrand | Saine, risques faibles | `ACCEPT` |
| `100000003` | Transports Express Nord | Lille | **Redressement judiciaire** au BODACC : l'orchestrateur n'appelle aucun LLM | `REFUSE` (règle) |
| `100000004` | Restaurant Le Vieux Moulin | Avignon | Finances fragiles, argiles, **3 sinistres ouverts dont 1 en contentieux**, effectif incohérent | `REVIEW`, décision renforcée |
| `999999999` | (inconnue) | — | **Pas cliente** : le dossier s'arrête après la première étape | `NOT_ELIGIBLE` (règle) |

## Architecture

```mermaid
flowchart LR
    advisor([Conseiller]) --> ui["IHM du conseiller<br/>ASP.NET + BFF · :5190"]
    ui -- "feature flip : réel" --> orch["Orchestrateur de souscription<br/>.NET 10 · :5180"]
    ui -- "feature flip : mock" --> mockOrch

    subgraph microcks ["Microcks · :8080 (v2/arazzo)"]
        direction TB
        mockOrch["Mock de Underwriting cases<br/>(dispatcher JS + store)"]
        apis["Mocks REST<br/>Customer accounts · Sirene · BODACC<br/>Company financials · Claims and contracts"]
        mcpNative["Endpoint MCP natif<br/>Company financials"]
        llm["Mock LLM gateway<br/>chat completions OpenAI"]
        geo["Mock Georisques"]
        arazzo["Documents Arazzo<br/>runs · sessions · vérification"]
    end

    minion["Minion Arazzo<br/>Quarkus · :8082"]
    reshapr["reShapr<br/>passerelle MCP · :7778"]

    orch -- REST --> apis
    orch -- "chat completions" --> llm
    orch -- "MCP tools/list, tools/call<br/>(agent climat)" --> reshapr
    orch -- "MCP tools/list, tools/call<br/>(agent santé financière)" --> mcpNative
    reshapr -- "REST (Géorisques, BODACC)" --> geo
    reshapr -- REST --> apis
    arazzo <--> minion
    minion -. "runs côté fournisseur" .-> orch
```

- **Orchestrateur** (`orchestrator/`) : une minimal API ASP.NET Core. Toutes les URL de ses dépendances sont en
  configuration : il peut pointer vers les mocks Microcks ou vers de vraies API.
- **IHM** (`ui/`) : HTML, CSS et modules ES servis par un hôte ASP.NET minimal, avec un BFF qui relaie vers l'un ou
  l'autre backend. Pas d'étape de build front.
- **Microcks** : l'app, sur le port 8080 (IHM web sur 5173), porte les mocks, les documents Arazzo, les runs et les sessions.
- **Minion Arazzo** : un worker Quarkus, sur le port 8082, qui joue un workflow (runs côté fournisseur). La vérification
  côté consommateur n'en a pas besoin.
- **reShapr** ([reshapr.io](https://github.com/reshaprio/reshapr)) : transforme une API OpenAPI en serveur MCP. Ici, il
  expose les API Géorisques et BODACC, que Microcks simule derrière lui. Il est en dehors de Microcks : une vraie
  passerelle MCP devant des API mockées.

## L'orchestrateur

`orchestrator/` implémente `contracts/underwriting-cases.openapi.yaml` sur le port **5180**.

| Endpoint | Réponse |
|---|---|
| `POST /underwriting-cases` `{siren, product}` | 202 `{caseId: "case-<siren>", status: "IN_PROGRESS"}` |
| `GET /underwriting-cases/{caseId}` | le dossier : `status`, `pendingAction`, `steps` (avec `dependsOn` et `calls`), `recommendation`, `escalation`… |
| `POST /underwriting-cases/{caseId}/data-review` `{confirmed, corrections: {declaredHeadcount?}, comment}` | 200 le dossier ; 409 `NOT_EXPECTED` hors `DATA_REVIEW` |
| `POST /underwriting-cases/{caseId}/advisor-decision` `{finalDecision, surchargePercent?, comment, acknowledgedReasons?}` | 200 le dossier, `DECIDED` ; 400 `REASONS_NOT_ACKNOWLEDGED` ou `COMMENT_REQUIRED` ; 409 `NOT_EXPECTED` hors `DECISION` |

Les dossiers sont gardés en mémoire, un dossier vivant par SIREN.

### Un dossier, de bout en bout

```mermaid
sequenceDiagram
    actor A as Conseiller
    participant U as IHM + BFF (:5190)
    participant O as Orchestrateur (:5180)
    participant M as Mocks Microcks (:8080)
    participant R as reShapr (MCP)
    A->>U: ouvre le dossier 100000002
    U->>O: POST /underwriting-cases {siren, product}
    O-->>U: 202 {caseId: case-100000002, IN_PROGRESS}
    loop toutes les 450 ms jusqu'à DECIDED
        U->>O: GET /underwriting-cases/case-100000002
        O-->>U: dossier : étapes, appels, status, pendingAction
    end
    O->>M: GET /customers/by-siren/100000002 (CRM)
    M-->>O: 200 {customerId: C-1002}
    par collecte, démarrages décalés
        O->>M: GET /siren/100000002
    and
        O->>M: GET /annonces?siren=100000002
    and
        O->>M: GET /companies/100000002/financials (30 à 60 s)
    and
        O->>M: GET /customers/C-1002/open-items
    end
    O->>M: POST /v1/chat/completions (agent data-quality)
    Note over O: WAITING_ADVISOR · pendingAction DATA_REVIEW
    par peuvent partir avant le conseiller
        O->>R: climateRisk : tools/list, tools/call (voir plus bas)
        O->>M: chat completions (climate-risk, open-items)
    end
    A->>U: valide les données
    U->>O: POST …/data-review {confirmed, corrections, comment}
    O->>M: chat completions (financial-health, puis verdict)
    Note over O: WAITING_ADVISOR · pendingAction DECISION
    A->>U: décide
    U->>O: POST …/advisor-decision {finalDecision, comment, acknowledgedReasons}
    O-->>U: 200 dossier DECIDED
```

L'orchestrateur n'appelle jamais une API deux fois et ne fait aucun retry. Sur un 404 du CRM, il s'arrête après le premier
appel et passe directement à `DECISION` ; sur une procédure collective au BODACC, aucun `chat/completions` ni appel MCP ne
part.

### Ordonnancement par dépendances

Chaque étape démarre **dès que les étapes de son `dependsOn` sont terminées**. Il n'y a pas de phases bloquantes : le
numéro de phase ne sert qu'à l'affichage. Les dépendances sont déclarées dans `orchestrator/Cases/StepCatalog.cs` et
exposées dans le JSON.

```mermaid
flowchart TD
    checkAccount["checkAccount<br/>CRM"] --> companyIdentity["companyIdentity<br/>Sirene"]
    checkAccount --> legalEvents["legalEvents<br/>BODACC"]
    checkAccount --> financials["financials<br/>Bilans"]
    checkAccount --> openItems["openItems<br/>Sinistres (customerId du CRM)"]
    companyIdentity --> dataQuality["dataQuality<br/>LLM"]
    financials --> dataQuality
    companyIdentity & legalEvents & financials & openItems & dataQuality --> dataReview{{"dataReview<br/>CONSEILLER"}}
    companyIdentity --> climateRisk["climateRisk<br/>LLM + outils MCP (reShapr)"]
    dataQuality --> climateRisk
    openItems --> openItemsReview["openItemsReview<br/>LLM"]
    dataQuality --> openItemsReview
    financials & legalEvents & dataReview --> financialHealth["financialHealth<br/>LLM + outil MCP (Microcks)"]
    climateRisk & openItemsReview & financialHealth & dataReview --> synthesis["synthesis<br/>LLM ou règle"]
    synthesis --> advisorDecision{{"advisorDecision<br/>CONSEILLER"}}
```

`climateRisk` et `openItemsReview` peuvent partir avant que le conseiller valide les données. `financialHealth`, non :
les données financières sont sensibles.

Le `status` du dossier est recalculé à chaque changement : `IN_PROGRESS` tant qu'une étape automatique tourne, est en
file ou peut encore partir ; `WAITING_ADVISOR` quand toutes les étapes restantes attendent le conseiller.
`pendingAction` (`DATA_REVIEW`, `DECISION` ou `null`) apparaît dès que l'action est possible.

Les règles de l'orchestrateur :

- **Client inconnu** (404 du CRM) : toutes les autres étapes sont `SKIPPED`, la suggestion est `NOT_ELIGIBLE` par une
  règle, et le conseiller la confirme quand même.
- **Procédure collective** au BODACC : les données sont collectées et validées, mais aucun LLM ni MCP n'est appelé. Les
  étapes LLM sont `SKIPPED` et `synthesis` devient une règle `REFUSE`. Chaque étape LLM consulte le BODACC avant
  d'appeler le modèle.
- **Pas de retry** : un appel en échec fait échouer son étape. Chacune des 5 API est appelée une fois par dossier, le CRM
  en premier.
- **Démarrages décalés** : une étape prête attend 0,3 à 5 s avant de partir.
- **File LLM** : au plus 2 appels LLM en même temps par dossier. Au-delà, l'étape passe `QUEUED`.

### Les outils MCP des agents : deux exemples

Deux agents reçoivent des outils MCP. Dans l'appel d'outils OpenAI, **le modèle n'appelle jamais un outil lui-même** :
il répond par des `tool_calls`, l'orchestrateur exécute chacun d'eux via MCP et renvoie les résultats (messages
`role: tool`). La boucle n'est pas écrite à la main : l'orchestrateur construit ses agents avec **Microsoft Agent
Framework** (`ChatClientAgent` sur le client OpenAI Chat Completions de `Microsoft.Extensions.AI`) et ouvre les serveurs
MCP avec le **SDK MCP C# officiel** (`ModelContextProtocol`). Voir `orchestrator/Agents/UnderwritingAgents.cs` et
`orchestrator/Dependencies/McpTools.cs`.

| | Exemple 1, « Microcks pur » | Exemple 2, via reShapr |
|---|---|---|
| Agent | `financial-health` | `climate-risk` |
| Serveur MCP | l'endpoint MCP natif du mock `Company financials` (`/mcp/Company%20financials/1.0.0`) | reShapr (`/mcp/reshapr/georisques-1-0-0-default` et `/mcp/reshapr/bodacc-1-0-0-default`), devant les mocks Microcks |
| Outils | `get_companies_siren_financials` | `get_resultats_rapport_risque`, `get_annonces` |
| Appels de l'étape | `MCP`, `LLM`, `MCP`, `LLM` | `MCP`, `MCP`, `LLM`, `MCP`, `MCP`, `LLM` |
| Vu dans une session Arazzo | non : l'endpoint MCP natif n'enregistre pas ses appels dans une session | oui : reShapr transmet `x-microcks-session` (et `x-microcks-delay`) aux mocks |

```mermaid
sequenceDiagram
    participant O as Orchestrateur (climateRisk)
    participant R as reShapr (MCP)
    participant L as LLM gateway (Microcks)
    participant G as Georisques, BODACC (Microcks)
    O->>R: tools/list (serveur Géorisques, serveur BODACC)
    R-->>O: get_resultats_rapport_risque, get_annonces {inputSchema}
    O->>L: chat completions + tools
    Note over L: le dispatcher JS vérifie les outils<br/>(sinon 400 missing-tools)
    L-->>O: tool_calls get_resultats_rapport_risque(code_insee, latlon), get_annonces(siren)
    O->>R: tools/call × 2
    R->>G: GET /resultats_rapport_risque, GET /annonces
    G-->>R: risques naturels, annonces légales
    R-->>O: résultats des outils
    O->>L: chat completions + messages role: tool
    L-->>O: évaluation structurée (JSON)
```

Ce que cela teste :

- **L'application donne les bons outils** : le mock LLM vérifie que chaque agent à outils a reçu les outils attendus,
  avec leurs arguments obligatoires. Sinon, il répond `400 missing-tools` et l'étape échoue
  (`AnOrchestratorThatForgetsAToolIsCaught`).
- **La passerelle MCP fait le bon appel** : dans une session, Microcks voit les appels que reShapr fait pour le modèle,
  et vérifie leurs données : le code INSEE reçu par Géorisques doit être celui que Sirene a renvoyé
  (`TheClimateAgentToolsGoThroughReshapr`, workflow `climateToolsGoThroughReshapr`).

Le SDK MCP gère le protocole (Streamable HTTP, `initialize` puis `notifications/initialized`, `Mcp-Session-Id`,
`MCP-Protocol-Version`, fermeture de la session). Aucun nom d'outil n'est en dur dans l'orchestrateur : le modèle choisit
les outils parmi ceux de `tools/list`.

### Décision renforcée

Avant la décision, une règle déterministe (`orchestrator/Underwriting/RiskEscalation.cs`, pas un LLM) relève les raisons
de risque : `UNKNOWN_CUSTOMER`, `COLLECTIVE_PROCEDURE`, `CLIMATE_HIGH`, `FINANCIAL_FRAGILE`, `OPEN_LITIGATION`,
`DATA_INCONSISTENT`. Le niveau est `REINFORCED` à partir de 2 raisons, ou dès que le client est inconnu ou en procédure
collective. La décision exige alors chaque raison dans `acknowledgedReasons`, et un commentaire.

## Les contrats et leurs mocks

Tous les contrats sont générés par `scripts/generate-contracts.py`. Modifiez le générateur, pas les fichiers YAML.

Chaque API tient en trois fichiers, pour que la définition de l'API ne dépende pas de Microcks :

| Fichier | Type | Contenu |
|---|---|---|
| `<api>.openapi.yaml` | OpenAPI 3.0 (artefact principal) | la seule définition de l'API, en anglais : chemins, schémas, descriptions ; ni `x-microcks-*`, ni exemples |
| `<api>.microcks-metadata.yaml` | `APIMetadata` (artefact secondaire) | par opération : `dispatcher`, `dispatcherRules` (JavaScript), `delay`, `delayStrategy` |
| `<api>.microcks-examples.yaml` | `APIExamples` (artefact secondaire) | les exemples nommés : paramètres et corps de la requête, statut et corps de la réponse |

L'ordre d'import compte : l'OpenAPI d'abord, puis les métadonnées, puis les exemples (un exemple tire son critère de
dispatch du dispatcher de son opération). `scripts/import-contracts.sh` et le fixture Testcontainers respectent cet
ordre. reShapr importe les `georisques.openapi.yaml` et `bodacc.openapi.yaml` purs.

| Nom Microcks (`info.title` 1.0.0) | Rôle | Opérations |
|---|---|---|
| `Customer accounts` | CRM interne | `GET /customers/by-siren/{siren}` → 200, ou 404 `CUSTOMER_NOT_FOUND` |
| `Sirene` | répertoire INSEE | `GET /siren/{siren}` |
| `BODACC` | annonces légales (exposé aussi en MCP par reShapr) | `GET /annonces?siren={siren}` |
| `Georisques` | risques naturels (exposé aussi en MCP par reShapr) | `GET /resultats_rapport_risque?code_insee=…&latlon=…` |
| `Company financials` | bilans (servi aussi par l'endpoint MCP natif de Microcks) | `GET /companies/{siren}/financials` |
| `Claims and contracts` | sinistres et contrats internes | `GET /customers/{customerId}/open-items` |
| `LLM gateway` | LLM compatible OpenAI | `POST /v1/chat/completions` (`operationId: createChatCompletion`) |
| `Underwriting cases` | l'orchestrateur lui-même | les 4 endpoints ci-dessus |

Quelques techniques de mock sur lesquelles repose la démo :

- **Des dispatchers JavaScript** : tous les dispatchers scriptés sont en `dispatcher: JS` (le moteur JavaScript de
  Microcks ; le script est le corps d'une fonction `process()` qui renvoie le nom de la réponse, avec `mockRequest`,
  `store`, `requestContext` et `log`). Plus de Groovy.
- **Le dispatch du LLM** : l'orchestrateur ajoute `metadata: {agent, siren}` à chaque chat completion. Le dispatcher JS
  le lit et choisit l'exemple `<agent>-<siren>`, par exemple `climate-risk-100000001`. Pour un agent à outils, il
  vérifie d'abord les `tools` (sinon `missing-tools`), puis répond `<agent>-<siren>-tool-calls` tant que la requête ne
  contient pas de messages `role: tool`. Mettez `LlmGateway:SendMetadata=false` face à un vrai fournisseur qui refuse
  ce champ.
- **La latence** : chaque opération déclare `delay` et `delayStrategy` dans son `APIMetadata` (`fixed`, `random`,
  `random-XX`). Un appelant peut aussi demander une latence par requête avec les en-têtes `x-microcks-delay` et
  `x-microcks-delay-strategy`. reShapr les transmet aux mocks Géorisques et BODACC ; l'endpoint MCP natif de Microcks
  les ignore.
- **Les paramètres de requête en MCP** : `Georisques` et `BODACC` utilisent un dispatcher JS plutôt que `URI_PARAMS` :
  avec `URI_PARAMS`, un `tools/call` sur l'endpoint MCP natif de Microcks double la query string et aucun exemple ne
  correspond.
- **Le mock de l'orchestrateur** (`Underwriting cases`) : un dispatcher JS avec le store de Microcks. Le `POST`
  enregistre l'heure de départ et des durées aléatoires ; le `GET` choisit l'instantané d'après le temps écoulé ; les
  deux `POST` du conseiller enregistrent leur heure et répondent 409 hors de leur tour. Il se comporte comme
  l'orchestrateur réel, au temps près.

## Arazzo côté fournisseur : le parcours du conseiller

`contracts/underwriting.arazzo.yaml` (*Commercial underwriting*, Arazzo 1.1.0) et son overlay
`contracts/underwriting.arazzo-metadata.yaml` (`kind: ArazzoMetadata`), qui relie chaque source à une API Microcks par nom
et version, et `contracts/underwriting.arazzo-examples.yaml` (`kind: ArazzoExamples`), qui porte les exemples nommés (un
par SIREN). Le document Arazzo lui-même n'est jamais modifié à l'import.

Le workflow **joue le conseiller** : il ouvre un dossier, attend par `retry` (toutes les 2 s) que l'action attendue soit
là, poste la validation des données, puis la décision. Arazzo vérifie ainsi que l'orchestrateur **s'arrête et attend
l'humain** aux bons endroits. Au moment de `DATA_REVIEW`, par exemple, il vérifie que `financialHealth` est encore
`PENDING`.

| Workflow | Ce qu'il vérifie |
|---|---|
| `advisorValidatesThenDecides` | Le parcours complet ; le conseiller suit la suggestion ; `DECIDED` |
| `advisorOverridesSuggestion` | Le conseiller s'écarte de la suggestion avec un commentaire ; `followsRecommendation == false` |
| `decisionWithoutCommentIsRefused` | S'écarter de la suggestion sans commentaire → 400 |
| `noDecisionBeforeDataReview` | Une décision postée pendant `DATA_REVIEW` → 409 |
| `unknownCustomerNeedsNoAnalysis` | `999999999` → directement `DECISION`, tout `SKIPPED`, `NOT_ELIGIBLE` |
| `highRiskRequiresReinforcedDecision` | `100000004` → `REINFORCED` ; une décision sans les raisons → 400 ; avec → `DECIDED` |
| `collectiveProcedureSkipsAnalyses` | `100000003` → analyses `SKIPPED`, `REFUSE` par une règle |

Les mêmes workflows tournent **contre l'orchestrateur réel** (cible : implémentation `http://localhost:5180`) et **contre
le mock Microcks de l'orchestrateur** (cible : mocks). `scripts/run-arazzo.sh` rejoue tous les exemples nommés contre le
mock.

### Comment se déroule un run côté fournisseur

```mermaid
sequenceDiagram
    participant C as Client (IHM, CI, test)
    participant W as App Microcks
    participant N as Minion Arazzo
    participant O as Orchestrateur (:5180)
    C->>W: POST /api/workflows/documents/{id}/workflows/advisorValidatesThenDecides/runs<br/>{exemple ou inputs, implementations, validateSchema}
    Note over W: vérifie les inputs (400 s'il en manque),<br/>résout les sources et leurs URL de base
    W-->>C: 201 Location /api/workflows/runs/{runId} · WorkflowResult IN_PROGRESS
    W->>N: POST /api/runs (spécification du run)
    N-->>W: 202
    N->>O: POST /underwriting-cases
    loop retry toutes les 2 s tant que pendingAction != DATA_REVIEW
        N->>O: GET /underwriting-cases/{caseId}
    end
    N->>W: POST /api/workflows/runs/{runId}/steps (chaque étape : requête, réponse, critères)
    N->>O: POST …/data-review, attente de DECISION, puis POST …/advisor-decision
    N->>W: POST /api/workflows/runs/{runId}/outcome (SUCCESS ou FAILURE, outputs)
    C->>W: GET /api/workflows/runs/{runId}
    W-->>C: WorkflowResult : étapes, outputs, verdict de l'exemple MATCHES ou DOES_NOT_MATCH
```

Avec la cible *mocks*, le minion appelle le mock Microcks de `Underwriting cases` au lieu de l'orchestrateur. Un run ne
crée aucun `TestResult` : c'est un `WorkflowResult`, listé dans l'historique des runs du document.

> [!NOTE]
> Avec plusieurs sources, Microcks exige que chaque `operationId` nomme sa source :
> `$sourceDescriptions.underwritingApi.createUnderwritingCase`, et non `createUnderwritingCase`.

## Arazzo côté consommateur : les sessions et les tests .NET

Le côté fournisseur vérifie ce que l'orchestrateur *répond*. Le côté consommateur vérifie ce qu'il *appelle* : a-t-il
appelé le CRM en premier, passé le `customerId` du CRM à l'API sinistres, n'a-t-il sauté aucune source, s'est-il arrêté
après un 404 ?

### Comment marche une session

```mermaid
sequenceDiagram
    participant T as Test xUnit
    participant M as Microcks
    participant O as Orchestrateur (dans le process)
    T->>M: POST /api/workflows/sessions {documentId, workflowId, inputs, failures?}
    M-->>T: 201 {id}
    T->>O: POST /underwriting-cases (l'en-tête porte la session)
    O->>M: GET /customers/by-siren/100000002 (session propagée)
    O->>M: GET /siren/100000002, /annonces, /financials, /open-items
    Note over M: chaque appel est enregistré dans la session<br/>et reçoit une réponse cohérente (S16)
    T->>M: POST /api/workflows/sessions/{id}/verification
    M-->>T: WorkflowResult : étapes PASSED / FAILED, appels reçus, appels inattendus
    T->>M: DELETE /api/workflows/sessions/{id}
```

- La session voyage sur chaque appel aux mocks, dans l'en-tête `x-microcks-session: <id>` ou dans le baggage W3C
  `baggage: microcks-session=<id>`.
- Microcks vérifie l'**ordre** des appels (relâché par `dependsOn`), les **données** passées d'une étape à l'autre (un
  paramètre qui doit venir de `$steps.checkAccount.outputs.customerId` doit porter cette valeur) et le **contrat** de
  chaque appel.
- **Mocks cohérents** (S16) : dans une session, les mocks reflètent les valeurs envoyées par l'application et les outputs
  des étapes précédentes.
- **Pannes injectées** (S17) : `failures: {<stepId>: <exemple>}` fait répondre une étape avec un exemple donné, pour
  cette session seulement. C'est ainsi qu'un test simule un client inconnu ou une procédure collective.

```mermaid
sequenceDiagram
    participant T as Test xUnit
    participant M as Microcks
    participant O as Orchestrateur (dans le process)
    T->>M: POST /api/workflows/sessions {workflowId: customerUnknownStopsTheCase,<br/>inputs: {siren: 100000002}, failures: {checkAccount: unknown-999999999}}
    Note over M: l'étape et l'exemple doivent exister, sinon 400
    M-->>T: 201 {id}
    T->>O: POST /underwriting-cases {siren: 100000002} (session)
    O->>M: GET /customers/by-siren/100000002 (session)
    M-->>O: 404 CUSTOMER_NOT_FOUND (exemple unknown-999999999, pour cette session seulement)
    Note over O: s'arrête : aucun appel à Sirene, BODACC, bilans ou sinistres
    T->>M: POST /api/workflows/sessions/{id}/verification
    M-->>T: SUCCESS : checkAccount 404, aucun appel inattendu
```

Au même moment, une autre session, ou un appelant sans session, reçoit toujours le `200` normal du même mock CRM.

Les workflows utilisés ici :

- `orchestratorCollectsCompanyData` (*Commercial underwriting*) : `checkAccount`, puis `companyIdentity`, `legalEvents`,
  `financials` et `openItems` avec `dependsOn: [checkAccount]`. `openItems.customerId` doit venir de
  `$steps.checkAccount.outputs.customerId`.
- `customerUnknownStopsTheCase` (*Commercial underwriting*) : `checkAccount` répond 404, et aucun autre appel ne doit
  suivre.
- `collectiveProcedureStopsTheAnalyses` (*Commercial underwriting guards*, `contracts/underwriting-guards.arazzo.yaml`) :
  ce document relie aussi le `LLM gateway`, donc un seul appel LLM après une procédure collective est signalé comme appel
  inattendu.
- `climateToolsGoThroughReshapr` (*Commercial underwriting agent tools*, `contracts/underwriting-tools.arazzo.yaml`) :
  la collecte, puis les deux appels d'outils que reShapr fait pour l'agent climat : `climateNaturalRisks` (Géorisques,
  avec `code_insee` issu de `$steps.companyIdentity.outputs.inseeCityCode`) et `climateLegalEvents` (un second appel au
  BODACC).

### Propager la session sans toucher à l'orchestrateur

Les tests font tourner le vrai orchestrateur dans le process avec `WebApplicationFactory<Program>`. L'orchestrateur ne
reçoit aucune ligne de code : c'est le test qui ajoute la propagation de l'extérieur
(`tests/UnderwritingOrchestrator.WorkflowTests/Infrastructure/MicrocksSessionPropagation.cs`) :

- un `IStartupFilter` lit la session de la requête entrante (en-tête ou baggage) dans un `AsyncLocal`, qui suit le
  travail du dossier en arrière-plan ;
- `ConfigureHttpClientDefaults` ajoute un `DelegatingHandler` à chaque client `IHttpClientFactory` (REST, MCP et LLM),
  qui écrit `x-microcks-session` sur chaque appel sortant. Les clients OpenAI et MCP de l'orchestrateur passent par les
  handlers des clients nommés `llm-gateway` et `mcp` : ils la portent aussi, et reShapr la transmet ensuite aux mocks.

> [!TIP]
> En .NET 10, le **baggage W3C se propage tout seul** : un dossier posté avec `baggage: microcks-session=<id>` à un
> orchestrateur *sans* le handler porte quand même la session sur ses appels sortants REST et LLM, y compris ceux qui
> partent après la validation des données (mesuré avant le passage aux SDK d'agent et MCP). L'en-tête `x-microcks-session` seul ne se propage pas sans aide.

### Les tests

`tests/UnderwritingOrchestrator.WorkflowTests/` (xUnit v3, `Testcontainers`,
`Microsoft.AspNetCore.Mvc.Testing`). Chaque test ouvre sa propre session et son propre orchestrateur : la suite tourne en
parallèle en une minute environ (l'endpoint MCP natif de Microcks ignore `x-microcks-delay` : l'outil des comptes
annuels garde sa latence de 30 à 60 s).

| Test | Ce qu'il montre |
|---|---|
| `TheUnderwritingOrchestratorFollowsTheWorkflow` | Un dossier complet, vert, même quand les 4 appels de collecte arrivent dans un autre ordre |
| `AnOrchestratorThatSendsTheSirenToClaimsIsCaught` | Bug planté : les sinistres sont lus avec le SIREN. Le mock répond 200, l'orchestrateur ne voit rien, la vérification dit `` `openItems` path `customerId` should come from `$steps.checkAccount.outputs.customerId` (C-1002), got 100000002 `` |
| `AnOrchestratorThatSkipsBodaccIsCaught` | Bug planté : un « cache » répond à la place du BODACC → `` step `legalEvents` missing `` |
| `AnOrchestratorThatSendsTheSiretToSireneIsCaught` | Bug planté : Sirene reçoit le SIRET → `` `companyIdentity` path `siren` should come from `$inputs.siren` ``… |
| `TheOrchestratorApiHonoursTheAdvisorJourney` | Côté fournisseur : un run lancé par l'API Microcks joue le parcours du conseiller contre l'orchestrateur, pendant qu'une session vérifie ses appels sortants (il faut le minion Arazzo) |
| `AnUnknownCustomerStopsTheCase` | 404 du CRM injecté : cet appel seulement, rien après |
| `ACollectiveProcedureStopsTheAnalyses` | Procédure collective injectée : les 5 appels de collecte, aucun appel LLM |
| `TwoCasesInParallelStayIsolated` | Deux sessions en même temps sur les mêmes mocks : la panne injectée dans l'une n'atteint jamais l'autre |
| `AnOrchestratorThatForgetsAToolIsCaught` | Bug planté : l'outil BODACC n'arrive jamais au modèle. Le mock LLM répond `400 missing-tools`, `climateRisk` échoue après `MCP`, `MCP`, `LLM` |
| `TheClimateAgentToolsGoThroughReshapr` | L'exemple 2 de bout en bout : les appels d'outils du modèle passent par reShapr jusqu'aux mocks Géorisques et BODACC, et la session les vérifie (il faut reShapr et `RESHAPR_MCP_URL`) |

Les bugs plantés sont des `DelegatingHandler` ajoutés aux clients HTTP de l'orchestrateur (`Infrastructure/Sabotage.cs`) :
le code de l'orchestrateur reste intact.

## L'IHM du conseiller

`ui/` sur le port **5190** : le poste de travail du conseiller.

- **Feature flip** dans l'en-tête : *Orchestrateur .NET ⇄ Microcks (mock)*, gardé en `localStorage`, avec un badge qui
  dit toujours quel backend a répondu.
- **Les deux points de contrôle du conseiller** : la validation des données (données collectées, alertes de qualité,
  correction de l'effectif) et la décision (le conseiller choisit ; la suggestion reste à côté, libellée consultative ; en
  `REINFORCED`, chaque raison est reconnue une à une).
- **Onglets** : Vue 360, Entreprise, Risques (avec une carte illustrative dessinée par la page, sans tuile externe),
  Finances, Sinistres & contrats, Parcours (couloirs dans le temps, flèches `dependsOn`, file LLM), Tableau, Journal des
  appels.
- **Mode « Comprendre »** : un panneau latéral qui anime les vrais appels à chaque poll : paquets de requêtes, cadre
  Microcks, reShapr en dehors, POST du conseiller. En mode mock, seul l'échange IHM ⇄ Microcks bouge, car rien n'est
  appelé en aval.

### Le feature flip : Microcks joue l'orchestrateur

```mermaid
sequenceDiagram
    actor A as Conseiller
    participant U as IHM
    participant B as BFF (:5190)
    participant M as Microcks : mock Underwriting cases
    participant S as Store Microcks
    A->>U: ouvre le dossier 100000004 (mode Microcks (mock))
    U->>B: POST /bff/microcks/underwriting-cases
    B->>M: POST /rest/Underwriting+cases/1.0.0/underwriting-cases
    M->>S: heure de départ + durées aléatoires pour case-100000004 (TTL 2 h)
    M-->>U: 202 (X-Backend: microcks)
    loop toutes les 450 ms
        U->>B: GET /bff/microcks/underwriting-cases/case-100000004
        B->>M: GET …/underwriting-cases/case-100000004
        M->>S: temps écoulé ?
        M-->>U: l'instantané de ce moment : étapes en cours, puis DATA_REVIEW
    end
    A->>U: valide, puis décide
    U->>B: POST …/data-review, POST …/advisor-decision
    B->>M: relaie
    M->>S: enregistre l'heure (409 hors de son tour)
    M-->>U: instantanés suivants, puis DECIDED
```

Aucune API, aucun LLM ni MCP n'est appelé dans ce mode : le panneau *Comprendre* n'anime que l'échange IHM ⇄ Microcks.

Les routes du BFF : `/bff/orchestrator/**` → `:5180`, `/bff/microcks/**` → le mock `Underwriting cases`, `/bff/health`.
Paramètres d'URL : `?backend=orchestrator|microcks`, `&comprendre=1`, `&tab=timeline`.

## La page de démo pilotée (cockpit)

`cockpit/` contient une page unique qui présente Arazzo dans Microcks et **pilote Microcks en direct** : chaque bouton
*Lancer* appelle l'API REST de Microcks (ou un script autorisé), et la page montre ce qui a vraiment été appelé — un mock
Microcks ou une vraie application — étape par étape, avec un schéma animé rejoué à partir du vrai run.

| Partie | Ce que c'est |
|---|---|
| `cockpit/web/index.html` | La page : le problème, Arazzo en 1 minute, ce que ça apporte, la démo pilotée (onglets ci-dessous), l'architecture, les points à discuter, les questions-réponses, l'état |
| `cockpit/web/qa.json` | Les questions-réponses affichées dans la page |
| `cockpit/server.py` | Un petit proxy Python sur `127.0.0.1:8090` : `/api/` et `/rest/` → Microcks, `/saga/` → `:5080`, `/saga-buggy/` → `:5081`, `/orchestrator/` → `:5180`, `/demo/<nom>` → un script autorisé de `cockpit/scripts/` |
| `cockpit/samples/` | Les samples Arazzo joués par la page : une saga .NET de commande Pastry avec compensation (et sa jumelle buggée), des scénarios Pastry, retry/end sur un mock à état, OAuth 2.0 client credentials, un document Arazzo 1.1 + AsyncAPI |
| `cockpit/scripts/` | Démarrer, arrêter, réinitialiser Microcks (app, minion, IHM web) à partir d'un build `v2/arazzo`, importer les samples, démarrer les apps saga |
| `cockpit/tests/cockpit-check.js` | Joue chaque scénario de chaque onglet avec Playwright et prend des captures |

Ce qui se passe derrière un bouton *Lancer* :

```mermaid
sequenceDiagram
    participant P as Page (navigateur)
    participant S as server.py (:8090)
    participant W as App Microcks
    participant N as Minion Arazzo
    participant X as Cible : mock Microcks ou vraie app (:5080, :5180…)
    P->>S: POST /api/workflows/documents/{id}/workflows/{wf}/runs
    S->>W: relaie (même chemin, même corps)
    W-->>P: 201 WorkflowResult IN_PROGRESS
    W->>N: POST /api/runs
    loop chaque étape
        N->>X: le vrai appel HTTP
        N->>W: POST /api/workflows/runs/{runId}/steps
    end
    loop jusqu'à la fin du run
        P->>S: GET /api/workflows/runs/{runId}
        S->>W: relaie
        W-->>P: les étapes déjà jouées : URL, statut, critères
    end
    Note over P: la page distingue mock et vraie app par l'URL appelée,<br/>puis rejoue le schéma animé à partir de ces étapes
    P->>S: POST /demo/start-saga (un bouton qui lance un script)
    S-->>P: la sortie du script (scripts autorisés seulement)
```

Les onglets de la démo pilotée :

- **Saga** : le minion teste la vraie app saga .NET pendant que Microcks mocke ses dépendances (stock, paiement,
  livraison) ; une carte refusée doit être compensée ; l'app buggée est attrapée.
- **Côté consommateur** : l'app saga est vérifiée dans une session Microcks : ordre de ses appels, données passées d'une
  étape à l'autre, panne de paiement injectée, et l'app buggée qui oublie de libérer le stock.
- **Assurance** : les vrais cas de l'orchestrateur de ce dépôt, pilotés depuis la page : une session sur le vrai
  orchestrateur (`:5180`), un client inconnu injecté, le parcours du conseiller joué contre lui, et les 3 bugs plantés
  (`cockpit/scripts/insurance-bug.sh` lance un test).
- **Pastry**, **Retry & end**, **OIDC** : exemples enregistrés, `retry`/`end` sur un mock à état, un parcours OAuth 2.0.
- **Async · Arazzo 1.1** : le document est importé et sa source AsyncAPI liée ; le run est refusé pour l'instant.

Lancement (Microcks construit depuis `v2/arazzo`, voir [Prérequis](#prérequis)) :

```bash
MICROCKS_SRC=../microcks cockpit/scripts/up.sh   # Microcks + minion si besoin, app saga, samples, page
open http://localhost:8090
```

`MICROCKS_SRC` vaut par défaut `microcks` à côté de ce dépôt ; la base est `arazzo-demo-v2` (`MICROCKS_DB`).
`cockpit/scripts/reset.sh` vide la base de démo, redémarre Microcks et réimporte tous les samples, contrats de l'assurance compris. Les logs vont dans
`.run/cockpit/`. Les scripts utilisent `zsh` (shell par défaut de macOS).

## Prérequis

| Outil | Pour |
|---|---|
| SDK .NET 10 | orchestrateur, IHM, tests |
| Java 25 et Maven | construire Microcks depuis `v2/arazzo` |
| Docker (Compose v2.24+) | MongoDB, reShapr, Testcontainers |
| Node.js, `curl`, `jq` | CLI reShapr, scripts |
| Python 3 | `scripts/generate-contracts.py` (seulement pour régénérer les contrats) |

### Construire Microcks avec Arazzo

```bash
git clone -b v2/arazzo https://github.com/SebastienDegodez/microcks.git microcks
cd microcks
mvn -Pprod -DskipTests install
(cd web-ui && npm ci)   # l'IHM web (SvelteKit), servie sur :5173 par cockpit/scripts/start-microcks.sh

# Image uber, pour les tests Testcontainers
docker build -f distro/uber/src/main/docker/Dockerfile.jvm -t microcks-uber:v2-arazzo distro/uber
```

### Lancer Microcks et le minion Arazzo

La démo attend Microcks sur `http://localhost:8080`, sans authentification, et le minion Arazzo sur
`http://localhost:8082`. `cockpit/scripts/start-microcks.sh` les démarre avec l'IHM web ; à la main, à partir des jars
construits :

```bash
docker run -d --name microcks-arazzo-mongo -p 27017:27017 mongo:4.4.29

KEYCLOAK_ENABLED=false MONGODB_DATABASE=arazzo-demo-v2 WORKFLOW_MINION_URL=http://localhost:8082 \
  java -jar app/target/quarkus-app/quarkus-run.jar

java -Dquarkus.http.port=8082 -Dmicrocks.url=http://localhost:8080 \
  -jar minions/arazzo/target/quarkus-app/quarkus-run.jar
```

> [!NOTE]
> Microcks 2.0 lit l'URL du minion dans `WORKFLOW_MINION_URL` (`workflow-minion.url`, par défaut
> `http://localhost:8082`). `ARAZZO_MINION_URL`, la variable de `feature/arazzo`, est ignorée.

## Lancer la démo

```bash
scripts/start-demo.sh
```

Le script vérifie Microcks et le minion, démarre reShapr si besoin (`scripts/start-reshapr.sh`), importe les contrats
(`scripts/import-contracts.sh`), puis construit et démarre l'orchestrateur et l'IHM.

| Quoi | URL |
|---|---|
| IHM du conseiller | http://localhost:5190 |
| Orchestrateur | http://localhost:5180 |
| Workflows dans Microcks | http://localhost:5173/workflows (document *Commercial underwriting*) |
| Console reShapr | http://localhost:5555 |
| Endpoints MCP (reShapr) | http://localhost:7778/mcp/reshapr/georisques-1-0-0-default, http://localhost:7778/mcp/reshapr/bodacc-1-0-0-default |
| Endpoint MCP (Microcks) | http://localhost:8080/mcp/Company%20financials/1.0.0 |

Arrêt : `scripts/stop-demo.sh` (orchestrateur et IHM), ou `scripts/stop-demo.sh --all` (reShapr aussi). Microcks reste
démarré.

### Un déroulé possible

1. Ouvrez `100000002` avec l'orchestrateur réel et le panneau *Comprendre* : le CRM d'abord, puis les 4 sources en
   parallèle, l'analyse de qualité des données, puis le dossier vous attend.
2. Validez les données : `financialHealth` ne démarre que maintenant, alors que `climateRisk` a peut-être déjà fini.
   Suivez l'agent climat : `tools/list` sur reShapr, le modèle qui demande les deux outils, l'orchestrateur qui les
   exécute via reShapr (Géorisques, BODACC), de nouveau le modèle. Puis l'agent santé financière, dont l'outil est servi
   par Microcks lui-même.
3. Décidez. Ouvrez ensuite `100000004` : la décision est renforcée, avec 4 raisons à reconnaître.
4. Ouvrez `100000003` : la procédure collective coupe les analyses, aucun LLM n'est appelé.
5. Basculez sur *Microcks (mock)* et rejouez : même parcours, mais seul l'échange IHM ⇄ Microcks bouge.
6. Dans Microcks, lancez `advisorValidatesThenDecides` contre l'orchestrateur, puis contre le mock.
7. Lancez les tests : les 3 bugs plantés sont attrapés.

## Lancer les tests

```bash
cd tests/UnderwritingOrchestrator.WorkflowTests

# Testcontainers : Microcks démarre dans un conteneur (image microcks-uber:v2-arazzo), les contrats sont importés au démarrage
dotnet test --logger "console;verbosity=detailed"

# Contre la stack déjà démarrée (Microcks :8080, minion :8082, contrats importés)
../../scripts/import-contracts.sh
MICROCKS_URL=http://localhost:8080 dotnet test --logger "console;verbosity=detailed"

# Un seul test, pour la scène
MICROCKS_URL=http://localhost:8080 dotnet test --logger "console;verbosity=detailed" \
  --filter "FullyQualifiedName~AnOrchestratorThatSendsTheSirenToClaimsIsCaught"

# L'exemple 2 via reShapr (scripts/start-reshapr.sh d'abord)
MICROCKS_URL=http://localhost:8080 RESHAPR_MCP_URL=http://localhost:7778 dotnet test \
  --logger "console;verbosity=detailed" --filter "FullyQualifiedName~TheClimateAgentToolsGoThroughReshapr"
```

Sans `RESHAPR_MCP_URL`, les outils climat passent par les endpoints MCP natifs de Microcks et le test reShapr est sauté.

Chaque test imprime le verdict de Microcks : les étapes, puis les appels reçus dans la session.

| | Stack démarrée | Testcontainers |
|---|---|---|
| Tests côté consommateur (8) | verts | verts |
| `TheClimateAgentToolsGoThroughReshapr` | vert avec `RESHAPR_MCP_URL`, sauté sinon | sauté |
| `TheOrchestratorApiHonoursTheAdvisorJourney` (côté fournisseur) | vert | sauté : le minion Arazzo n'a pas encore d'image |

## Configuration

L'orchestrateur lit `orchestrator/appsettings.json`. Toute clé se surcharge par variable d'environnement, par exemple
`Llm__MaxConcurrency=1`.

| Clé | Défaut |
|---|---|
| `Services:CustomerAccounts`, `Sirene`, `Bodacc`, `CompanyFinancials`, `ClaimsAndContracts` | les mocks Microcks `http://localhost:8080/rest/<Nom>/1.0.0/` |
| `Mcp:Georisques`, `Mcp:Bodacc` | reShapr `http://localhost:7778/mcp/reshapr/georisques-1-0-0-default`, `…/bodacc-1-0-0-default` (agent climat) |
| `Mcp:CompanyFinancials` | l'endpoint MCP natif de Microcks `http://localhost:8080/mcp/Company%20financials/1.0.0` (agent santé financière) |
| `LlmGateway:BaseUrl`, `ApiKey`, `Model`, `SendMetadata`, `TimeoutSeconds` | le LLM mocké `http://localhost:8080/rest/LLM+gateway/1.0.0/` |
| `LlmGateway:DelayOverrides:<agent>:{Delay,Strategy}` | aucun ; par exemple `financial-health` : 50000 ms, `random-20` |
| `Demo:MicrocksDelayOverride:{Delay,Strategy}` | vide ; s'applique à tous les appels REST, MCP et LLM |
| `Llm:MaxConcurrency`, `Llm:MaxToolRounds` | 2, 3 |
| `Orchestration:StartJitterMilliseconds:{Min,Max}` | 300, 5000 |
| `Orchestration:ServiceDelayMilliseconds`, `LlmDelayMilliseconds` | 0 (utile seulement face à de vraies API) |

Une entrée `DelayOverrides` par agent l'emporte sur `Demo:MicrocksDelayOverride`. Pour tout accélérer, mettez les deux à 0.

**Utiliser aussi les serveurs MCP natifs de Microcks pour l'agent climat**, à la place de reShapr (Microcks ignore alors
les en-têtes de latence, et n'enregistre pas ces appels dans une session) :

```bash
Mcp__Georisques=http://localhost:8080/mcp/Georisques/1.0.0 Mcp__Bodacc=http://localhost:8080/mcp/BODACC/1.0.0 dotnet run
```

**Brancher un vrai LLM** (`BaseUrl` sans `/v1`) :

```bash
LlmGateway__BaseUrl=https://api.openai.com LlmGateway__ApiKey=sk-... LlmGateway__Model=gpt-4o-mini \
LlmGateway__SendMetadata=false dotnet run
```

## Scripts

| Script | Ce qu'il fait |
|---|---|
| `scripts/start-demo.sh` | Démarre reShapr si besoin, importe les contrats, construit et démarre l'orchestrateur et l'IHM |
| `scripts/stop-demo.sh [--all]` | Arrête l'orchestrateur et l'IHM (`--all` : reShapr aussi) |
| `scripts/import-contracts.sh [fichier...]` | Importe les contrats, documents Arazzo et overlays dans Microcks ; idempotent |
| `scripts/generate-contracts.py` | Génère tous les fichiers de `contracts/` |
| `scripts/verify-mocks.sh` | Vérifie que chaque mock répond pour chaque SIREN avec la latence de son contrat, MCP compris, puis pilote le mock de l'orchestrateur comme un conseiller (3 min environ) |
| `scripts/run-arazzo.sh [workflowId...]` | Rejoue les exemples nommés des workflows Arazzo contre les mocks |
| `scripts/start-reshapr.sh` | Démarre reShapr (Docker Compose) et expose les mocks Géorisques et BODACC en endpoints MCP |
| `scripts/stop-reshapr.sh [--purge]` | Arrête reShapr (`--purge` : supprime le volume de sa base) |

## Organisation du dépôt

```text
contracts/      définitions OpenAPI, leurs métadonnées et exemples Microcks, documents Arazzo, leurs ArazzoMetadata et ArazzoExamples (générés)
orchestrator/   orchestrateur de souscription .NET 10 (minimal API)
  Cases/          modèle du dossier, les 12 étapes et leurs dependsOn, stockage en mémoire
  Underwriting/   workflow, exécution des étapes, file LLM, endpoints du conseiller, décision renforcée, règles
  Dependencies/   clients REST, outils MCP (SDK MCP C# officiel), journal des appels et handlers de latence Microcks
  Agents/         agents LLM (Microsoft Agent Framework sur OpenAI Chat Completions) et prompts consultatifs
ui/             IHM du conseiller : hôte ASP.NET + BFF, wwwroot (sans build), tests e2e Playwright
tests/          UnderwritingOrchestrator.WorkflowTests : tests Arazzo côté consommateur et côté fournisseur
tools/reshapr/  fichiers Docker Compose et CLI de reShapr
scripts/        démarrer, arrêter, importer, vérifier, rejouer
cockpit/        page de démo pilotée : page web, proxy Python, samples, scripts, vérification Playwright
SCENARIO.md     le scénario détaillé : le contrat entre contrats, orchestrateur et IHM
```

## Limites connues

- **Un dossier par SIREN** : `caseId` vaut `case-<siren>`. Reposter un SIREN remplace le dossier, mais les appels déjà
  lancés par l'ancien vont au bout. Les tests utilisent un orchestrateur par test.
- **Les étapes async ne sont pas jouées** : Microcks lit les sources AsyncAPI d'Arazzo 1.1 mais ne joue pas encore leurs
  étapes.
- **Le minion Arazzo n'a pas d'image** : les runs côté fournisseur demandent le minion démarré depuis son jar.
- **L'endpoint MCP natif de Microcks** : il ignore les en-têtes `x-microcks-delay` et n'enregistre pas ses appels dans
  une session Arazzo. Pour voir les appels d'outils dans une session, placez une passerelle MCP comme reShapr devant les
  mocks REST.
- **Les mocks hors session** : certains exemples sont choisis dans l'ordre de stockage de Microcks. Pour un SIREN qu'aucun
  exemple ne connaît, un dossier peut mélanger plusieurs entreprises. Dans une session, la vérification reste juste.
- Toujours constaté dans Microcks `v2/arazzo`, à remonter : `POST /api/workflows/sessions` sans `documentId` répond 500
  au lieu de 400 ; un run contre les implémentations demande une URL de base pour chaque source du document, même celles
  que le workflow n'appelle pas.

## Dépannage

| Symptôme | Cause et solution |
|---|---|
| Import refusé : `Ambiguous operationId …: the document has several source descriptions` | Qualifiez l'`operationId` avec sa source : `$sourceDescriptions.<source>.<operationId>`. |
| Import de `*.arazzo-metadata.yaml` ou `*.arazzo-examples.yaml` refusé : le document Arazzo n'est pas importé | Importez d'abord le document Arazzo ; `import-contracts.sh` respecte cet ordre. |
| Les runs ne démarrent jamais, le log du minion reste muet | Le minion n'est pas à `WORKFLOW_MINION_URL` (`ARAZZO_MINION_URL` est ignorée par Microcks 2.0). |
| La vérification signale toutes les étapes `missing` et aucun appel | La session n'est pas arrivée jusqu'aux mocks. Vérifiez l'en-tête ou le baggage sur les appels sortants. |
| `400 … no base URL for source …` pour un run contre les implémentations | Passez une URL pour chaque source du document, mocks compris. |
| L'IHM n'affiche rien en mode *Microcks (mock)* | Le mock `Underwriting cases` n'est pas importé : lancez `scripts/import-contracts.sh`. `/bff/health` dit quel backend répond. |
| Port 7777 déjà pris | La passerelle reShapr est volontairement exposée sur 7778 ici. |
| Une étape à outils échoue avec `LLM : réponse HTTP 400` | Le mock LLM n'a pas trouvé les outils attendus (`missing-tools`) : vérifiez que les endpoints MCP de `Mcp:*` répondent à `tools/list`. |
| L'outil BODACC expire via reShapr | Son mock répond en 30 s au plus : `docker-compose.demo.yml` porte le délai backend de reShapr à 35 s. |

## Transparence

Cette démo a été construite avec l'aide d'une IA générative (Claude Code), sous relecture humaine. C'est une démo : les
entreprises, les SIREN et les données sont fictifs, et le design s'inspire seulement d'un design system d'assureur, sans
aucune marque réelle.
