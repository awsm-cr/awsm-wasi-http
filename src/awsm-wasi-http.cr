require "awsm-wasi"
require "awsm-component-runtime"
require "./awsm/wasi/http/support/types"
require "./awsm/wasi/http/support/resource_table"
require "./awsm/wasi/http/support/io"
require "./awsm/wasi/http/types/method"
require "./awsm/wasi/http/types/scheme"
require "./awsm/wasi/http/types/error_code"
require "./awsm/wasi/http/types/fields"
require "./awsm/wasi/http/types/request_options"
require "./awsm/wasi/http/types/body"
require "./awsm/wasi/http/types/request"
require "./awsm/wasi/http/types/response"
require "./awsm/wasi/http/types/response_outparam"
require "./awsm/wasi/http/policy"
require "./awsm/wasi/http/transport"
require "./awsm/wasi/http/outgoing_handler"
require "./awsm/wasi/http/incoming_handler"
require "./awsm/wasi/http/crystal_handler"
require "./awsm/wasi/http/linker"

# Root namespace for the `awsm` pure-Crystal WebAssembly toolkit.
module Awsm
  # WASI host interface implementations for `awsm`.
  module Wasi
    # Pure Crystal implementation of `wasi:http@0.2.0` and `wasi:http@0.3.0` for
    # WebAssembly components.
    #
    # Provides:
    # - Full WASI HTTP types (`Method`, `Scheme`, `Fields`, `RequestOptions`,
    #   `ErrorCode`, `IncomingBody`, `OutgoingBody`, `IncomingRequest`,
    #   `OutgoingRequest`, `IncomingResponse`, `OutgoingResponse`, `ResponseOutparam`)
    # - Sandbox `Policy` with host allowlists/denylists, port/scheme restrictions,
    #   SSRF private-IP blocking, and header/body size limits
    # - Pluggable `Transport` (`DefaultTransport` via Crystal `HTTP::Client`,
    #   `StubTransport` for testing and virtualized bridging)
    # - `OutgoingHandler` supporting WASI 0.2 futures and WASI 0.3 async streams
    # - `IncomingHandler` and `CrystalHandler` (`include HTTP::Handler`) for mounting
    #   WASI HTTP components directly inside Crystal's `HTTP::Server`
    # - `Awsm::Wasi::Http.register` for wiring `wasi:http@0.2.0` and `wasi:http@0.3.0`
    #   host functions onto `Awsm::Component::ComponentLinker`
    #
    # ```
    # require "awsm-wasi-http"
    #
    # stub = Awsm::Wasi::Http::StubTransport.new
    # stub.stub("GET", "api.example.com", "/ping", status: 200_u16, body: "pong")
    #
    # handler = Awsm::Wasi::Http::OutgoingHandler.new(
    #   policy: Awsm::Wasi::Http::Policy.new(allowed_hosts: ["api.example.com"]),
    #   transport: stub,
    # )
    # req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://api.example.com/ping")
    # resp = handler.handle_sync(req).unwrap
    # String.new(resp.consume.read_all) # => "pong"
    # ```
    module Http
      # Current semantic version of the `awsm-wasi-http` shard.
      VERSION = "0.1.0"
    end
  end
end
