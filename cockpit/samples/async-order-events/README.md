# Pastry order confirmation (Arazzo 1.1, read but not run yet)

`order-confirmation.arazzo.yaml` is a target example written against
[Arazzo 1.1.0](https://spec.openapis.org/arazzo/v1.1.0.html), which adds AsyncAPI source descriptions. The workflow
places an order over HTTP (`Pastry order intake`, OpenAPI), then waits up to 10 seconds for the `OrderConfirmed`
Kafka event (`Pastry order events`, AsyncAPI 3.0) whose correlation id is the id of the order. It uses the Arazzo 1.1
step fields `action: receive`, `correlationId` and `timeout`, and the `$message.payload` runtime expression.

## Status

Microcks imports both contracts and mocks them, the events through the async minion. Since S28 it also imports the
Arazzo document: `order-confirmation.arazzo-metadata.yaml` links `orderIntake` to the REST API and `orderEvents` to the
event API, and the workflow page shows the `receiveConfirmation` step with its EVENT chip. Microcks still refuses to run
the workflow:

```
400 Async steps cannot be run yet: receiveConfirmation
```

## Envisaged path

- In the Arazzo minion, play a `receive` step by consuming the channel with the same protocol consumers the async minion
  already has (Kafka first), keep the first message whose correlation id matches, and fail the step on timeout.
- A `send` step publishes the message, so a workflow can also check that an event triggers the expected HTTP-visible
  outcome.
- Report the received message in the run like the response of an HTTP step, so the run page and the history stay the
  same.
