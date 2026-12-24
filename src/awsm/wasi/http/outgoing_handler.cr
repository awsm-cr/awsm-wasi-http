require "awsm-component-runtime"
require "awsm-wasi"
require "./types/request"
require "./types/response"
require "./types/request_options"
require "./types/error_code"
require "./policy"
require "./transport"

module Awsm::Wasi::Http
  # Host implementation of `wasi:http/outgoing-handler@0.2.0` and
  # `wasi:http/handler@0.3.0` for executing sandboxed outgoing HTTP requests.
  #
  # Validates every `OutgoingRequest` against `policy` before invoking `transport`,
  # and supports both WASI 0.2 future-based `#handle` and WASI 0.3 async `#handle_async`
  # as well as synchronous `#handle_sync`.
  #
  # ```
  # stub = Awsm::Wasi::Http::StubTransport.new
  # stub.stub("GET", "api.example.com", "/status", status: 200_u16, body: "healthy")
  #
  # handler = Awsm::Wasi::Http::OutgoingHandler.new(
  #   policy: Awsm::Wasi::Http::Policy.new(allowed_hosts: ["api.example.com"]),
  #   transport: stub,
  # )
  #
  # req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://api.example.com/status")
  # resp = handler.handle_sync(req).unwrap
  # String.new(resp.consume.read_all) # => "healthy"
  # ```
  class OutgoingHandler
    # Alias for the `Awsm::WASI::Result` returned for an outgoing request.
    alias HandleResult = Awsm::WASI::Result(IncomingResponse, ErrorCode)

    # Alias for the `AsyncFuture` wrapping `HandleResult` (`future-incoming-response`).
    alias FutureIncomingResponse = Awsm::Component::AsyncRuntime::AsyncFuture(HandleResult)

    # Returns the sandbox `Policy` enforced on every outgoing request.
    getter policy : Policy

    # Returns the `Transport` used to execute permitted requests.
    getter transport : Transport

    # Creates a new `OutgoingHandler` with the given `policy` and `transport`.
    #
    # ```
    # handler = Awsm::Wasi::Http::OutgoingHandler.new(
    #   policy: Awsm::Wasi::Http::Policy.new(allowed_hosts: ["*.example.com"]),
    # )
    # ```
    def initialize(
      @policy : Policy = Policy.new,
      @transport : Transport = DefaultTransport.new,
    )
    end

    # Executes `request` synchronously under `@policy` and `@transport`.
    #
    # Policy checks run before any transport/network call. If `options` specifies a
    # `first_byte_timeout` or `connect_timeout`, enforces the timeout cooperatively
    # across Crystal fibers.
    #
    # ```
    # result = handler.handle_sync(request)
    # if result.ok?
    #   puts result.unwrap.status
    # end
    # ```
    def handle_sync(
      request : OutgoingRequest,
      options : RequestOptions? = nil,
    ) : HandleResult
      if policy_err = @policy.validate_request(request)
        return HandleResult.err(policy_err)
      end

      timeout_span = options.try { |o| o.first_byte_timeout || o.connect_timeout }
      if span = timeout_span
        ch = Channel(HandleResult).new(1)
        spawn do
          res = begin
            @transport.send(request, options, @policy)
          rescue ex : HttpError
            HandleResult.err(ex.error_code)
          rescue ex
            HandleResult.err(ErrorCode.internal_error(ex.message))
          end
          ch.send(res)
        rescue Channel::ClosedError
        end

        select
        when res = ch.receive
          res
        when timeout(span)
          ch.close
          HandleResult.err(ErrorCode.http_response_timeout("Outgoing HTTP request timed out after #{span}"))
        end
      else
        begin
          @transport.send(request, options, @policy)
        rescue ex : HttpError
          HandleResult.err(ex.error_code)
        rescue ex
          HandleResult.err(ErrorCode.internal_error(ex.message))
        end
      end
    end

    # WASI 0.2 `wasi:http/outgoing-handler@0.2.0` `handle` entry point.
    #
    # Validates the request against `@policy` immediately (resolving with an error
    # future if denied) and otherwise spawns a Crystal fiber to execute the request
    # and resolve the returned `FutureIncomingResponse`.
    #
    # ```
    # future = handler.handle(request)
    # response = future.await.unwrap
    # ```
    def handle(
      request : OutgoingRequest,
      options : RequestOptions? = nil,
    ) : FutureIncomingResponse
      if policy_err = @policy.validate_request(request)
        fut = FutureIncomingResponse.new
        fut.resolve(HandleResult.err(policy_err))
        return fut
      end

      Awsm::Component::AsyncRuntime.spawn_task do
        handle_sync(request, options)
      end
    end

    # WASI 0.3 `wasi:http/handler@0.3.0` asynchronous `handle` entry point.
    #
    # Spawns a fiber-native async task returning a `FutureIncomingResponse` whose
    # `IncomingResponse` body is readable via `AsyncStream(UInt8)`.
    #
    # ```
    # future = handler.handle_async(request)
    # response = future.await.unwrap
    # bytes = response.consume.stream.collect_bytes
    # ```
    def handle_async(
      request : OutgoingRequest,
      options : RequestOptions? = nil,
    ) : FutureIncomingResponse
      handle(request, options)
    end
  end
end
