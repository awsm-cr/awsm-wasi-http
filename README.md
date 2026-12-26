# awsm-wasi-http

> [!NOTE]
> The request policy and the sandbox have not had an independent audit. See [SECURITY.md](https://github.com/awsm-cr/awsm/blob/main/SECURITY.md).

[![CI](https://github.com/awsm-cr/awsm-wasi-http/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-wasi-http/actions/workflows/ci.yml)

`wasi:http` 0.2 and 0.3 for WebAssembly components: messages with streamed bodies, a client that enforces a request policy, and an HTTP/1.1 server that components can answer requests for.

## Installation

```yaml
dependencies:
  awsm-wasi-http:
    github: awsm-cr/awsm-wasi-http
    version: ~> 0.1.0
```

## Usage

This serves and sends a request without touching the host's network. Pass `VSock::TCP.system` instead of `VSock::TCP.memory` to use it.

```crystal
require "awsm-wasi-http"

alias WasiHTTP = Awsm::WASI::HTTP

network = VSock::TCP.memory
server = WasiHTTP::Server.new(network.server.new("127.0.0.1", 80)) do |request|
  WasiHTTP::Response.new(200, body: WasiHTTP::Body.of("You asked for #{request.path_with_query}"))
end
spawn { server.listen }

policy = WasiHTTP::Policy.new(["127.0.0.1"])
policy.allow_private_networks = true
client = WasiHTTP::Client.new(policy, network)

request = WasiHTTP::Request.new
request.scheme = "http"
request.authority = "127.0.0.1"
request.path_with_query = "/status"
response = client.send(request)
puts response.status
puts String.new(response.body.read_all)

request = WasiHTTP::Request.new
request.authority = "example.com"
begin
  client.send(request)
rescue error : WasiHTTP::Error
  puts error.kind
end
```

### With components

- `WasiHTTP.link(linker)` defines `wasi:http` 0.2 and 0.3 for components, next to the rest of WASI from [`awsm-wasi`](https://github.com/awsm-cr/awsm-wasi).
- A component may only send requests if its store has an `Access` with a client: `store.attach(WasiHTTP::Access.new(client))`. All others are denied.
- `ComponentHandler` answers requests with a component of the `wasi:http/service` (0.3) or `wasi:http/proxy` (0.2) world, giving each request an instance of its own. Its `time_limit` stops components after 30 seconds, and its `memory_budget` lets the instances of all requests take 2 GiB together. Set them to other values, or to nil for no limit.
- `ComponentFilter` lets a component of the `wasi:http/filter` world (0.3), which WASI marks as unstable, change requests on their way to a handler, and its responses.

`Awsm::Engine` in [`awsm`](https://github.com/awsm-cr/awsm) puts this together, and `awsm serve` of [`awsm-cli`](https://github.com/awsm-cr/awsm-cli) serves a component from the command line.

## Policy

- A new `Policy` permits no request. `allowed_hosts` takes names, `*.domain`, IP addresses and ranges, or `*`; `denied_hosts` takes precedence.
- A host name is resolved once. Addresses that are not globally reachable are dropped unless `allow_private_networks` is set, and the connection goes to exactly an address that passed, so a second DNS answer cannot redirect it.
- Only ports 80 and 443 are permitted unless `allowed_ports` says otherwise.
- Redirects are never followed; the guest sees them.
- Sizes, connection counts and every wait are bounded. `Server` drops clients that send or receive less than `minimum_rate` for too long. A guest can shorten the timeouts but not extend them.

## Protocol

- HTTP/1.1, with one request per connection in both directions.
- Bodies are streamed through a buffer of 64 KiB, with trailers.
- Messages whose end is ambiguous are refused, and so are fields that a guest must not set, such as `host` and `transfer-encoding`.
- `HTTP::Server` of the standard library ends a response normally when its handler fails midway, which hides a truncated body from the client. `Awsm::WASI::HTTP::Server` is separate for that reason and breaks the connection off instead.

## Development

```bash
crystal spec
crystal spec -Dmt
crystal tool format --check
```

[`awsm-cli`](https://github.com/awsm-cr/awsm-cli#conformance) tests this shard with the official wasi-testsuite and the guest programs of wasmtime.

## License

MIT — see [LICENSE](LICENSE).
