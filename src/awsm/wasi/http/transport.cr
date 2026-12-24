require "http/client"
require "openssl"
require "socket"
require "sync/rw_lock"
require "awsm-wasi"
require "./types/request"
require "./types/response"
require "./types/request_options"
require "./types/error_code"
require "./policy"

module Awsm::Wasi::Http
  # Abstract transport interface used by `OutgoingHandler` to dispatch HTTP requests.
  #
  # Implement custom subclasses to bridge WASI HTTP over virtualized sockets
  # (`vsock`), in-memory test harnesses, or custom proxies.
  #
  # ```
  # class CustomTransport < Awsm::Wasi::Http::Transport
  #   def send(request, options, policy)
  #     Awsm::WASI::Result(Awsm::Wasi::Http::IncomingResponse, Awsm::Wasi::Http::ErrorCode).ok(
  #       Awsm::Wasi::Http::IncomingResponse.new(status: 200_u16)
  #     )
  #   end
  # end
  # ```
  abstract class Transport
    # Alias for the `Awsm::WASI::Result` returned by `#send`.
    alias SendResult = Awsm::WASI::Result(IncomingResponse, ErrorCode)

    # Dispatches `request` with optional `options` under `policy` and returns a
    # `SendResult` containing either an `IncomingResponse` or a WASI `ErrorCode`.
    abstract def send(
      request : OutgoingRequest,
      options : RequestOptions?,
      policy : Policy,
    ) : SendResult
  end

  # Production `Transport` backed by Crystal's standard `HTTP::Client`.
  #
  # Performs pre-connect DNS resolution and SSRF IP validation when
  # `policy.allow_private_ips` is `false`, applies `RequestOptions` timeouts,
  # enforces response header and body size limits, and maps socket/TLS/HTTP
  # exceptions to WASI `ErrorCode` values.
  #
  # ```
  # transport = Awsm::Wasi::Http::DefaultTransport.new
  # handler = Awsm::Wasi::Http::OutgoingHandler.new(transport: transport)
  # ```
  class DefaultTransport < Transport
    # Creates a new `DefaultTransport`.
    #
    # ```
    # transport = Awsm::Wasi::Http::DefaultTransport.new
    # ```
    def initialize
    end

    # Executes `request` via `HTTP::Client`, enforcing DNS SSRF checks, timeouts,
    # and response size limits from `policy`.
    #
    # ```
    # transport = Awsm::Wasi::Http::DefaultTransport.new
    # req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://example.com/")
    # result = transport.send(req, nil, Awsm::Wasi::Http::Policy.new)
    # ```
    def send(
      request : OutgoingRequest,
      options : RequestOptions?,
      policy : Policy,
    ) : SendResult
      uri = begin
        request.uri
      rescue ex : HttpError
        return SendResult.err(ex.error_code)
      end

      host = uri.host
      return SendResult.err(ErrorCode.http_request_uri_invalid("Missing host")) unless host

      port = uri.port || request.scheme.try(&.default_port) || 80
      tls = request.scheme.try(&.https?) || false

      # Post-DNS SSRF check before connecting when private IPs are prohibited.
      unless policy.allow_private_ips
        begin
          addrs = Socket::Addrinfo.tcp(host, port)
          addrs.each do |addr|
            if err = policy.validate_resolved_ip(addr.ip_address.address)
              return SendResult.err(err)
            end
          end
        rescue ex : Socket::Addrinfo::Error
          return SendResult.err(ErrorCode.dns_error(ex.message))
        end
      end

      client = HTTP::Client.new(host, port: port, tls: tls)
      if opts = options
        if ct = opts.connect_timeout
          client.connect_timeout = ct
        end
        if rt = opts.first_byte_timeout || opts.between_bytes_timeout
          client.read_timeout = rt
        end
      end

      headers = request.headers.to_http_headers
      body_bytes = request.body.bytes
      req_body = body_bytes.empty? ? nil : IO::Memory.new(body_bytes)
      path = request.path_with_query || "/"
      path = "/#{path}" unless path.starts_with?('/')

      begin
        http_req = HTTP::Request.new(request.method.to_s, path, headers, req_body)
        http_resp = client.exec(http_req)

        resp_fields = begin
          Fields.from_http_headers(
            http_resp.headers,
            immutable: true,
            max_entries: policy.max_headers,
            max_total_bytes: policy.max_header_bytes,
          )
        rescue ex : HeaderError
          return SendResult.err(ErrorCode.http_response_header_section_size)
        end

        resp_bytes = http_resp.body.to_slice
        if resp_bytes.size.to_u64 > policy.max_response_body_bytes
          return SendResult.err(ErrorCode.http_response_body_size(resp_bytes.size.to_u64))
        end

        incoming = IncomingResponse.new(
          status: http_resp.status_code.to_u16,
          headers: resp_fields,
          body: IncomingBody.from_bytes(resp_bytes.dup),
        )
        SendResult.ok(incoming)
      ensure
        client.close
      end
    rescue ex : Socket::ConnectError
      if ex.message.try(&.includes?("Connection refused"))
        SendResult.err(ErrorCode.connection_refused(ex.message))
      else
        SendResult.err(ErrorCode.connection_timeout(ex.message))
      end
    rescue ex : ::IO::TimeoutError
      SendResult.err(ErrorCode.http_response_timeout(ex.message))
    rescue ex : OpenSSL::SSL::Error
      SendResult.err(ErrorCode.tls_protocol_error(ex.message))
    rescue ex : Socket::Error
      SendResult.err(ErrorCode.connection_terminated(ex.message))
    rescue ex : ::IO::Error
      SendResult.err(ErrorCode.http_protocol_error(ex.message))
    rescue ex : HttpError
      SendResult.err(ex.error_code)
    rescue ex
      SendResult.err(ErrorCode.internal_error(ex.message))
    end
  end

  # Thread-safe in-memory stub `Transport` for testing and virtualized bridging.
  #
  # Records every dispatched `OutgoingRequest` and responds using either a custom
  # handler block or registered route stubs. Synchronized via `Sync::RWLock`.
  #
  # ```
  # stub = Awsm::Wasi::Http::StubTransport.new do |req, _opts|
  #   Awsm::Wasi::Http::Transport::SendResult.ok(
  #     Awsm::Wasi::Http::IncomingResponse.new(
  #       status: 200_u16,
  #       body: Awsm::Wasi::Http::IncomingBody.from_string("pong: #{req.path_with_query}"),
  #     )
  #   )
  # end
  # ```
  class StubTransport < Transport
    # Handler callback signature invoked for each outgoing request.
    alias HandlerProc = Proc(OutgoingRequest, RequestOptions?, SendResult)

    @lock : Sync::RWLock
    @handler : HandlerProc?
    @routes : Hash(String, HandlerProc)
    @recorded : Array(OutgoingRequest)

    # Creates a new `StubTransport` with a custom handler block.
    #
    # ```
    # stub = Awsm::Wasi::Http::StubTransport.new do |_req, _opts|
    #   Awsm::Wasi::Http::Transport::SendResult.ok(
    #     Awsm::Wasi::Http::IncomingResponse.new(status: 200_u16)
    #   )
    # end
    # ```
    def initialize(&handler : OutgoingRequest, RequestOptions? -> SendResult)
      @lock = Sync::RWLock.new
      @handler = handler
      @routes = {} of String => HandlerProc
      @recorded = [] of OutgoingRequest
    end

    # Creates a new `StubTransport` with no default handler (register routes via `#stub`).
    #
    # ```
    # stub = Awsm::Wasi::Http::StubTransport.new
    # stub.stub("GET", "api.example.com", "/health", status: 200_u16, body: "ok")
    # ```
    def initialize
      @lock = Sync::RWLock.new
      @handler = nil
      @routes = {} of String => HandlerProc
      @recorded = [] of OutgoingRequest
    end

    # Registers a static response stub for `{method, authority, path_with_query}`.
    #
    # ```
    # stub = Awsm::Wasi::Http::StubTransport.new
    # stub.stub("GET", "example.com", "/ping", status: 200_u16, body: "pong")
    # ```
    def stub(
      method : String,
      authority : String,
      path_with_query : String,
      status : UInt16 = 200_u16,
      body : String = "",
      headers : Fields? = nil,
    ) : self
      key = route_key(method, authority, path_with_query)
      @lock.write do
        @routes[key] = ->(_req : OutgoingRequest, _opts : RequestOptions?) {
          hdrs = headers ? headers.clone.freeze! : Fields.new(immutable: true)
          SendResult.ok(IncomingResponse.new(
            status: status,
            headers: hdrs,
            body: IncomingBody.from_string(body),
          ))
        }
      end
      self
    end

    # Registers a dynamic handler block for `{method, authority, path_with_query}`.
    #
    # ```
    # stub = Awsm::Wasi::Http::StubTransport.new
    # stub.stub("POST", "example.com", "/echo") do |req, _opts|
    #   Awsm::Wasi::Http::Transport::SendResult.ok(
    #     Awsm::Wasi::Http::IncomingResponse.new(
    #       status: 200_u16,
    #       body: Awsm::Wasi::Http::IncomingBody.from_bytes(req.body.bytes),
    #     )
    #   )
    # end
    # ```
    def stub(
      method : String,
      authority : String,
      path_with_query : String,
      &block : OutgoingRequest, RequestOptions? -> SendResult
    ) : self
      key = route_key(method, authority, path_with_query)
      @lock.write { @routes[key] = block }
      self
    end

    # Returns a snapshot of all `OutgoingRequest` objects dispatched through this transport.
    #
    # ```
    # stub = Awsm::Wasi::Http::StubTransport.new
    # stub.recorded_requests.size # => 0
    # ```
    def recorded_requests : Array(OutgoingRequest)
      @lock.read { @recorded.dup }
    end

    # Clears all recorded requests.
    #
    # ```
    # stub.clear_recorded!
    # ```
    def clear_recorded! : Nil
      @lock.write { @recorded.clear }
    end

    # Dispatches `request` against registered route stubs or the default handler block.
    #
    # Returns `ErrorCode::Kind::DestinationNotFound` if no matching stub is configured.
    def send(
      request : OutgoingRequest,
      options : RequestOptions?,
      policy : Policy,
    ) : SendResult
      key = route_key(request.method.to_s, request.authority || "", request.path_with_query || "/")
      route_handler = @lock.write do
        @recorded << request
        @routes[key]? || @handler
      end

      if h = route_handler
        res = h.call(request, options)
        if res.ok?
          resp = res.unwrap
          if resp.headers.size > policy.max_headers || resp.headers.total_bytes > policy.max_header_bytes
            return SendResult.err(ErrorCode.http_response_header_section_size(resp.headers.total_bytes.to_u32))
          end
        end
        res
      else
        SendResult.err(ErrorCode.destination_not_found("No stub registered for #{key}"))
      end
    end

    private def route_key(method : String, authority : String, path_with_query : String) : String
      "#{method.upcase} #{authority.downcase}#{path_with_query}"
    end
  end
end
