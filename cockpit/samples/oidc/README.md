# OIDC client credentials

`callWithClientCredentials` gets an access token from the `Pastry identity provider` token endpoint
(`application/x-www-form-urlencoded`, client credentials grant), then calls `GET /me` on `Pastry admin` with it.
`refuseWrongSecret` and `refuseForgedToken` check that a wrong client secret and a token the provider did not grant are
both refused with 401. Both mocks use a SCRIPT dispatcher: the token endpoint reads the form body, the protected API
reads the `Authorization` header.

## Limits

- **Embedded expressions.** Arazzo allows a value such as `Bearer {$steps.getToken.outputs.accessToken}`, but the Arazzo
  minion only resolves a value that is a runtime expression as a whole. As a workaround, the mocked token response
  carries an extra `authorization` field holding `Bearer <access_token>`, and the workflow passes it as the header.
- **Form payloads.** The minion sends a non-JSON payload as written and applies `replacements` to JSON payloads only, so
  the client credentials are literal in the workflow rather than inputs.
