# Pastry order saga

An Arazzo document as the contract of a saga. Microcks plays the dependencies of the saga with its mocks, and plays
the Arazzo workflows against the saga to check that it confirms a paid order and compensates a refused payment.

```
 Microcks ──Arazzo workflows──▶ Pastry orders (app/, .NET) ──▶ Pastry stock    ┐
                                                           ├──▶ Payment         ├ Microcks mocks
                                                           └──▶ Pastry delivery ┘
```

| File | What |
|---|---|
| `pastry-stock.openapi.yaml` | Dependency: reserve pastries, release a reservation (the compensation). |
| `payment.openapi.yaml` | Dependency: card `4242424242424242` is authorized (201), any other card is refused (402). |
| `delivery.openapi.yaml` | Dependency: schedule a delivery. |
| `pastry-orders.openapi.yaml` | The API of the saga. Its mock answers order `ord-1001` (confirmed) or `ord-1002` (cancelled) depending on the card. |
| `pastry-order-saga.arazzo.yaml` | Workflows `orderIsConfirmed` and `refusedPaymentIsCompensated`: place an order, then poll it (retry every second while it is `PENDING`) until its saga ends. |
| `pastry-order-saga.arazzo-metadata.yaml` | Links `ordersApi` to *Pastry orders 1.0.0*. |
| `pastry-order-saga.arazzo-examples.yaml` | Records named examples with their expected outputs. |
| `pastry-order-saga-calls.arazzo.yaml` | Consumer side. Workflows `sagaReservesPaysThenDelivers` and `refusedPaymentReleasesTheReservation`: the calls the saga must make to Stock, Payment and Delivery, in their order, with the data each one passes on. |
| `pastry-order-saga-calls.arazzo-metadata.yaml` | Links `stockApi`, `paymentApi` and `deliveryApi` to the three dependency mocks. |
| `pastry-order-saga-calls.arazzo-examples.yaml` | Records one example per workflow. |
| `app/` | The saga: a .NET minimal API on port 5080 that reserves, pays, then delivers, and releases the reservation when the payment is refused. |

## Run it

1. Import the four contracts and the Arazzo document as main artifacts, then the overlay as a secondary artifact:

   ```bash
   for f in pastry-stock payment delivery pastry-orders; do
     curl -F "file=@$f.openapi.yaml" "http://localhost:8080/api/artifact/upload?mainArtifact=true"
   done
   curl -F "file=@pastry-order-saga.arazzo.yaml" "http://localhost:8080/api/artifact/upload?mainArtifact=true"
   curl -F "file=@pastry-order-saga.arazzo-metadata.yaml" "http://localhost:8080/api/artifact/upload?mainArtifact=false"
   curl -F "file=@pastry-order-saga.arazzo-examples.yaml" "http://localhost:8080/api/artifact/upload?mainArtifact=false"
   curl -F "file=@pastry-order-saga-calls.arazzo.yaml" "http://localhost:8080/api/artifact/upload?mainArtifact=true"
   curl -F "file=@pastry-order-saga-calls.arazzo-metadata.yaml" "http://localhost:8080/api/artifact/upload?mainArtifact=false"
   curl -F "file=@pastry-order-saga-calls.arazzo-examples.yaml" "http://localhost:8080/api/artifact/upload?mainArtifact=false"
   ```

2. Start the saga, which calls the Microcks mocks configured in `app/appsettings.json`:

   ```bash
   cd app && dotnet run
   ```

3. In Microcks, open **Workflows › Pastry order saga** and run a workflow, or run all its examples:
   - against the **mocks**: checks that the examples of *Pastry orders* tell a coherent story;
   - against the **implementation**, with `http://localhost:5080` as the base URL of `ordersApi`: checks the saga
     itself. The run polls the order two or three times before its saga ends.

   ```bash
   curl -H 'Content-Type: application/json' \
     -d '{"implementations":{"ordersApi":"http://localhost:5080"}}' \
     "http://localhost:8080/api/workflows/documents/<documentId>/workflows/refusedPaymentIsCompensated/examples/runs"
   ```

4. Ship the bug: start the saga with `dotnet run -- --Saga:Compensate=false`. A refused payment no longer releases the
   reservation, and the `eclairs-card-refused` example no longer matches: `Output stockReleased: expected true`.

## Consumer side: verify the calls of the saga in a session

`pastry-order-saga` checks the outcome of the saga through the state the application exposes. `pastry-order-saga-calls`
checks the calls the application makes to the mocks: each step is one of them. A test opens a verification session,
places an order carrying the session in a W3C `baggage` header, waits for the saga to end, then asks Microcks for the
verdict: order of the calls, data passed from one step to the next (the `reservationId` returned by Stock must come
back in the `DELETE`), and conformance of each request to its contract. Pastry delivery is linked in both workflows,
so a delivery scheduled after a refused payment is an unexpected call.

```bash
# 1. Open a session; make the pay step fail with the `refused` example of Payment, for this session only
curl -H 'Content-Type: application/json' -d '{"documentId":"Pastry order saga calls:1.0.0",
  "workflowId":"refusedPaymentReleasesTheReservation",
  "inputs":{"pastry":"Eclair Cafe","quantity":2,"card":"4242424242424242"},
  "failures":{"pay":"refused"}}' http://localhost:8080/api/workflows/sessions        # → 201 {"id": "<sessionId>", …}

# 2. Place an order that carries the session
curl -H 'Content-Type: application/json' -H 'baggage: microcks-session=<sessionId>' \
  -d '{"pastry":"Eclair Cafe","quantity":2,"card":"4242424242424242"}' http://localhost:5080/orders

# 3. Once the order is CANCELLED, get the verdict, then close the session
curl -X POST http://localhost:8080/api/workflows/sessions/<sessionId>/verification   # → SUCCESS: reserve, pay (402), release
curl -X DELETE http://localhost:8080/api/workflows/sessions/<sessionId>
```

Against the buggy saga (`--Saga:Compensate=false`), the verdict is `FAILURE` with ``step `release` missing``.

The application needs no change: in .NET 10, the `baggage` header received by `POST /orders` flows to the saga that
runs in the background after the `202` (`Task.Run` captures the execution context, hence the current `Activity`), and
`HttpClient` propagates it on every outgoing call. The `x-microcks-session` header alone does not propagate: an
application that uses it must forward it itself.
