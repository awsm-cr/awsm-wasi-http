# awsm-wasi-http

> [!WARNING]
> **Experimental.** It is **not** yet reachable from a guest component, and its outbound request policy has known bypasses.

[![CI](https://github.com/awsm-cr/awsm-wasi-http/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-wasi-http/actions/workflows/ci.yml)

Pure Crystal implementation of **`wasi:http@0.2.0`** and **`wasi:http@0.3.0`** for WebAssembly components, built on [`awsm-wasi`](https://github.com/awsm-cr/awsm-wasi) and [`awsm-component-runtime`](https://github.com/awsm-cr/awsm-component-runtime).

`awsm-wasi-http` brings sandboxed outgoing HTTP requests, Fiber-native streaming bodies, SSRF protection, and a drop-in Crystal `HTTP::Handler` adapter to WebAssembly components — with **zero `Mutex` usage** (built exclusively on `Sync::RWLock`, `Atomic`, and `Channel`).

## Features

- **Complete `wasi:http/types` (`0.2.0` & `0.3.0`)**:
  - `Method`, `Scheme`, `Fields` (case-insensitive multi-map with immutability, forbidden hop-by-hop validation, size limits, and `HTTP::Headers` interop), `RequestOptions`, and full `ErrorCode` variants
  - `IncomingBody` and `OutgoingBody` supporting WASI 0.2 `Awsm::WASI::IO::InputStream`/`OutputStream`, WASI 0.3 `AsyncStream(UInt8)`, buffered `Bytes`/`IO`, and optional trailing `Fields`
  - `IncomingRequest`, `OutgoingRequest`, `IncomingResponse`, `OutgoingResponse`, and one-shot `ResponseOutparam`
- **Sandbox `Policy` & SSRF Protection**:
  - Exact and wildcard suffix host allowlists/denylists (`"api.example.com"`, `"*.trusted.org"`)
  - Port allowlist (defaults to `[80, 443]`) and scheme allowlist (`["http", "https"]`)
  - Private/loopback/link-local/CGNAT/IPv4-mapped IPv6 blocking (`allow_private_ips: false` by default), enforced both pre-request and post-DNS resolution
  - Configurable request/response body and header size limits
- **Pluggable `Transport`**:
  - `DefaultTransport` backed by Crystal's `HTTP::Client` with timeout and error-code mapping
  - `StubTransport` for deterministic unit testing and virtualized (`vsock`/in-memory) bridging
- **Outgoing & Incoming Handlers**:
  - `OutgoingHandler` supporting WASI 0.2 future-based `#handle`, WASI 0.3 async `#handle_async`, and synchronous `#handle_sync`
  - `IncomingHandler` interface + `CrystalHandler` (`include HTTP::Handler`) to mount any `wasi:http/incoming-handler` component directly in a standard Crystal `HTTP::Server`
- **Component Linker Integration**:
  - `Awsm::Wasi::Http.register(linker, state)` wires `wasi:http/types@0.2.0`, `wasi:http/outgoing-handler@0.2.0`, `wasi:http/types@0.3.0`, and `wasi:http/handler@0.3.0` onto an `Awsm::Component::ComponentLinker` with per-instance `HostState` resource tables

## Installation

Add `awsm-wasi-http` to your `shard.yml`:

```yaml
dependencies:
  awsm-wasi-http:
    github: awsm-cr/awsm-wasi-http
```

Run `shards install`.

## Usage

### Sandboxed Outgoing HTTP Requests

```crystal
require "awsm-wasi-http"

policy = Awsm::Wasi::Http::Policy.new(
  allowed_hosts: ["api.example.com", "*.trusted.org"],
  allowed_ports: [443],
  allowed_schemes: ["https"],
  allow_private_ips: false,
)

handler = Awsm::Wasi::Http::OutgoingHandler.new(policy: policy)

req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://api.example.com/v1/status")
opts = Awsm::Wasi::Http::RequestOptions.new
opts.first_byte_timeout = 5.seconds

# WASI 0.3 Fiber-native async call
result = handler.handle_async(req, opts).await
if result.ok?
  resp = result.unwrap
  puts "Status: #{resp.status}"
  puts String.new(resp.consume.read_all)
else
  puts "Error: #{result.unwrap_err}"
end
```

### Mounting a WASI Incoming Handler in Crystal `HTTP::Server`

```crystal
require "http/server"
require "awsm-wasi-http"

wasi_handler = Awsm::Wasi::Http::CrystalHandler.new(timeout: 10.seconds) do |req, outparam|
  payload = String.new(req.consume.read_all)
  outparam.set_response(
    Awsm::Wasi::Http::OutgoingResponse.json(
      %({"method":"#{req.method}","path":"#{req.path_with_query}","bytes":#{payload.bytesize}})
    )
  )
end

server = HTTP::Server.new([wasi_handler])
address = server.bind_tcp("127.0.0.1", 8080)
puts "Listening on http://#{address}"
server.listen
```

### Registering WASI HTTP on `ComponentLinker`

```crystal
require "awsm-wasi-http"

linker = Awsm::Component::ComponentLinker.new
state = Awsm::Wasi::Http::HostState.new(
  outgoing_handler: Awsm::Wasi::Http::OutgoingHandler.new(
    policy: Awsm::Wasi::Http::Policy.new(allowed_hosts: ["api.example.com"]),
  )
)

registry = Awsm::Wasi::Http.register(linker, state)
```

## Development & Testing

```bash
crystal tool format --check
crystal spec
crystal spec -Dmt
crystal docs
```

## License

MIT — see [LICENSE](LICENSE).
