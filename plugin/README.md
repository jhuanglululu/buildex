# Buildex plugin

A Paper 26.3 plugin that serves the Buildex protocol: a WebSocket at `ws://127.0.0.1:25570/buildex` through which the Buildex client reads world sections and commits block edits. Edits go through FastAsyncWorldEdit, which must be installed on the server for commits.

## Build and test

Requires Java 25.

- `./gradlew build` builds `build/libs/buildex-0.1.0.jar`; copy it into the server's `plugins/` folder.
- `./gradlew test` runs the tests. They need no server.
- `./gradlew runFakeServer -Pport=25571` serves the protocol on `ws://127.0.0.1:25571/buildex` over an in-memory world (one world named `world`, y -64 to 319, stone below y 0 and air above) until stopped with Ctrl-C. It is for checking a client without Minecraft; nothing is saved.
- `./gradlew runServer` starts a development server in `run/` with FastAsyncWorldEdit and Axiom.

The build runs Error Prone and treats every warning as an error.

## Configuration

`plugins/Buildex/config.yml`:

- `bridge.port`: the WebSocket port, 1 to 65535. Default `25570`.
- `bridge.bind-address`: the IP address to listen on. Default `"127.0.0.1"`, which accepts this computer only, over plain WebSocket and without a token. Any other address, such as `"0.0.0.0"`, requires TLS and the token; the plugin does not start without them.
- `bridge.token`: the secret a remote client sends as `Authorization: Bearer <token>`. Left empty, a remote listener writes a random token here at start. A token you set needs at least 32 printable ASCII characters without spaces, with at least 16 different ones.

A remote listener uses `plugins/Buildex/tls/cert.pem` (certificate chain, PEM) and `tls/key.pem` (unencrypted PKCS#8 key). When either is missing, a self-signed certificate is generated, and its SHA-256 fingerprint is logged at every start. Keep `config.yml` and `tls/key.pem` private.
