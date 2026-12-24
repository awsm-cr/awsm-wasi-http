require "http/server/handler"
require "./types/request"
require "./types/response"
require "./types/response_outparam"
require "./types/scheme"
require "./types/error_code"
require "./incoming_handler"

module Awsm::Wasi::Http
  # Crystal `HTTP::Handler` adapter that mounts any WASI HTTP `IncomingHandler`
  # (WebAssembly component or Crystal handler) directly in a standard Crystal
  # `HTTP::Server`.
  #
  # Translates `HTTP::Server::Context#request` into a WASI `IncomingRequest`,
  # invokes the `IncomingHandler` with a `ResponseOutparam`, awaits the result
  # (with optional timeout), and writes the resulting status, headers, and body
  # back to `HTTP::Server::Context#response`.
  #
  # ```
  # handler = Awsm::Wasi::Http::CrystalHandler.new do |req, outparam|
  #   outparam.set_response(Awsm::Wasi::Http::OutgoingResponse.text("Hello from WASI!"))
  # end
  #
  # server = HTTP::Server.new([handler])
  # ```
  class CrystalHandler
    include HTTP::Handler

    # Returns the wrapped WASI `IncomingHandler`.
    getter handler : IncomingHandler

    # Returns the URI scheme advertised to the incoming handler (`Scheme.http` or `Scheme.https`).
    getter scheme : Scheme

    # Returns the optional timeout for awaiting `ResponseOutparam`.
    getter timeout : Time::Span?

    # Returns the optional maximum incoming request body size in bytes.
    getter max_request_body_bytes : UInt64?

    # Creates a new `CrystalHandler` wrapping an `IncomingHandler`.
    #
    # - `handler`: Any object including `IncomingHandler`.
    # - `scheme`: URI scheme reported on `IncomingRequest` (defaults to `Scheme.http`).
    # - `timeout`: Optional timeout waiting for the handler to resolve `ResponseOutparam`.
    # - `max_request_body_bytes`: Optional limit on incoming request body bytes.
    #
    # ```
    # adapter = Awsm::Wasi::Http::CrystalHandler.new(my_wasi_handler, timeout: 30.seconds)
    # ```
    def initialize(
      @handler : IncomingHandler,
      @scheme : Scheme = Scheme.http,
      @timeout : Time::Span? = nil,
      @max_request_body_bytes : UInt64? = nil,
    )
    end

    # Creates a new `CrystalHandler` directly from a block.
    #
    # ```
    # adapter = Awsm::Wasi::Http::CrystalHandler.new do |req, outparam|
    #   outparam.set_response(Awsm::Wasi::Http::OutgoingResponse.text("Hi #{req.path_with_query}"))
    # end
    # ```
    def self.new(
      scheme : Scheme = Scheme.http,
      timeout : Time::Span? = nil,
      max_request_body_bytes : UInt64? = nil,
      &block : IncomingRequest, ResponseOutparam -> Nil
    ) : self
      new(
        ProcIncomingHandler.new(&block),
        scheme: scheme,
        timeout: timeout,
        max_request_body_bytes: max_request_body_bytes,
      )
    end

    # Processes a Crystal `HTTP::Server::Context` by bridging it to `@handler`.
    #
    # Converts `context.request` to a WASI `IncomingRequest`, invokes `@handler.handle`,
    # awaits the `ResponseOutparam`, and writes the response to `context.response`.
    # Maps WASI `ErrorCode` failures to appropriate HTTP status codes (`403`, `413`,
    # `504`, `502`, or `500`).
    def call(context : HTTP::Server::Context) : Nil
      incoming_req = begin
        IncomingRequest.from_http_request(
          context.request,
          scheme: @scheme,
          max_body_bytes: @max_request_body_bytes,
        )
      rescue ex : HttpError
        write_error(context.response, ex.error_code)
        return
      rescue ex
        write_error(context.response, ErrorCode.internal_error(ex.message))
        return
      end

      outparam = ResponseOutparam.new
      begin
        @handler.handle(incoming_req, outparam)
      rescue ex : HttpError
        outparam.set_error(ex.error_code)
      rescue ex
        outparam.set_error(ErrorCode.internal_error(ex.message))
      end

      result = outparam.await(@timeout)
      if result.ok?
        resp = result.unwrap
        context.response.status_code = resp.status.to_i32
        resp.headers.entries.each do |name, value|
          context.response.headers.add(name, String.new(value))
        end
        body_bytes = resp.body.bytes
        context.response.write(body_bytes) unless body_bytes.empty?
      else
        write_error(context.response, result.unwrap_err)
      end
    end

    private def write_error(response : HTTP::Server::Response, error : ErrorCode) : Nil
      status = case error.kind
               when .http_request_denied?, .destination_ip_prohibited?
                 403
               when .http_request_body_size?, .http_request_header_section_size?, .http_request_header_size?
                 413
               when .http_response_timeout?, .connection_timeout?, .dns_timeout?,
                    .connection_read_timeout?, .connection_write_timeout?
                 504
               when .connection_refused?, .connection_terminated?, .destination_not_found?,
                    .destination_unavailable?, .http_protocol_error?, .tls_protocol_error?
                 502
               else
                 500
               end
      response.status_code = status
      response.content_type = "text/plain; charset=utf-8"
      response.print(error.to_s)
    end
  end
end
