require "atomic"
require "http/request"
require "uri"
require "./method"
require "./scheme"
require "./fields"
require "./body"

module Awsm::Wasi::Http
  # Incoming HTTP request delivered to a guest or host `IncomingHandler`
  # (`wasi:http/types` `incoming-request`).
  #
  # Headers are immutable per the WASI HTTP specification, and `#consume` yields
  # the `IncomingBody` at most once.
  #
  # ```
  # req = Awsm::Wasi::Http::IncomingRequest.new(
  #   method: Awsm::Wasi::Http::Method.get,
  #   path_with_query: "/hello?name=world",
  #   scheme: Awsm::Wasi::Http::Scheme.https,
  #   authority: "example.com",
  # )
  # req.method.to_s # => "GET"
  # ```
  class IncomingRequest
    # Returns the HTTP request method.
    getter method : Method

    # Returns the request path and optional query string (e.g., `"/items?page=1"`).
    getter path_with_query : String?

    # Returns the request URI scheme (`http`, `https`, or custom).
    getter scheme : Scheme?

    # Returns the request authority (`host` or `host:port`).
    getter authority : String?

    # Returns the immutable request header `Fields`.
    getter headers : Fields

    @body : IncomingBody
    @consumed : Atomic(Bool)

    # Creates a new `IncomingRequest`.
    #
    # The `headers` container is automatically frozen to enforce WASI HTTP immutability.
    #
    # ```
    # req = Awsm::Wasi::Http::IncomingRequest.new(
    #   method: Awsm::Wasi::Http::Method.post,
    #   path_with_query: "/submit",
    #   body: Awsm::Wasi::Http::IncomingBody.from_string("data"),
    # )
    # ```
    def initialize(
      @method : Method = Method.get,
      @path_with_query : String? = "/",
      @scheme : Scheme? = Scheme.http,
      @authority : String? = nil,
      headers : Fields = Fields.new,
      @body : IncomingBody = IncomingBody.empty,
    )
      @headers = headers.immutable? ? headers : headers.clone.freeze!
      @consumed = Atomic(Bool).new(false)
    end

    # Constructs an `IncomingRequest` from a Crystal `HTTP::Request`.
    #
    # - `request`: Standard Crystal `HTTP::Request` (e.g., from `HTTP::Server::Context`).
    # - `scheme`: URI scheme of the server endpoint (defaults to `Scheme.http`).
    # - `max_body_bytes`: Optional maximum request body size limit.
    #
    # ```
    # http_req = HTTP::Request.new("GET", "/ping", HTTP::Headers{"Host" => "example.com"})
    # req = Awsm::Wasi::Http::IncomingRequest.from_http_request(http_req)
    # req.authority       # => "example.com"
    # req.path_with_query # => "/ping"
    # ```
    def self.from_http_request(
      request : HTTP::Request,
      scheme : Scheme = Scheme.http,
      max_body_bytes : UInt64? = nil,
    ) : self
      method = Method.parse(request.method)
      authority = request.headers["Host"]?
      fields = Fields.from_http_headers(request.headers, immutable: true)
      body = if io = request.body
               IncomingBody.from_io(io, max_bytes: max_body_bytes)
             else
               IncomingBody.empty
             end
      new(
        method: method,
        path_with_query: request.resource,
        scheme: scheme,
        authority: authority,
        headers: fields,
        body: body,
      )
    end

    # Returns `true` if `#consume` has already been called.
    #
    # ```
    # req = Awsm::Wasi::Http::IncomingRequest.new
    # req.body_consumed? # => false
    # req.consume
    # req.body_consumed? # => true
    # ```
    def body_consumed? : Bool
      @consumed.get
    end

    # Consumes and returns the `IncomingBody` (`wasi:http/types` `incoming-request.consume`).
    #
    # Per the WASI HTTP specification, may only be called once; subsequent calls raise.
    #
    # ```
    # req = Awsm::Wasi::Http::IncomingRequest.new(
    #   body: Awsm::Wasi::Http::IncomingBody.from_string("hello")
    # )
    # String.new(req.consume.read_all) # => "hello"
    # ```
    def consume : IncomingBody
      _, swapped = @consumed.compare_and_set(false, true)
      raise "IncomingRequest body has already been consumed" unless swapped
      @body
    end
  end

  # Outgoing HTTP request constructed by a guest or host caller to be sent via
  # `OutgoingHandler` (`wasi:http/types` `outgoing-request`).
  #
  # ```
  # req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://api.example.com/v1/items")
  # req.method = Awsm::Wasi::Http::Method.post
  # req.headers.set_string("content-type", "application/json")
  # req.body.write(%({"name":"widget"}))
  # req.body.finish
  # ```
  class OutgoingRequest
    # HTTP method for this outgoing request (defaults to `Method.get`).
    property method : Method

    # Request path and optional query string (e.g., `"/v1/items?limit=10"`).
    property path_with_query : String?

    # URI scheme (`Scheme.http`, `Scheme.https`, or custom).
    property scheme : Scheme?

    # Target authority (`host` or `host:port`).
    property authority : String?

    # Returns the request header `Fields`.
    getter headers : Fields

    @body : OutgoingBody
    @body_taken : Atomic(Bool)

    # Creates a new `OutgoingRequest`.
    #
    # ```
    # req = Awsm::Wasi::Http::OutgoingRequest.new(
    #   method: Awsm::Wasi::Http::Method.get,
    #   scheme: Awsm::Wasi::Http::Scheme.https,
    #   authority: "example.com",
    #   path_with_query: "/",
    # )
    # ```
    def initialize(
      @method : Method = Method.get,
      @scheme : Scheme? = nil,
      @authority : String? = nil,
      @path_with_query : String? = nil,
      @headers : Fields = Fields.new,
      @body : OutgoingBody = OutgoingBody.new,
    )
      @body_taken = Atomic(Bool).new(false)
    end

    # Constructs an `OutgoingRequest` by parsing a URI string or Crystal `URI`.
    #
    # ```
    # req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://example.com:8443/api?x=1")
    # req.scheme.not_nil!.https? # => true
    # req.authority              # => "example.com:8443"
    # req.path_with_query        # => "/api?x=1"
    # ```
    def self.from_uri(
      uri : String | URI,
      method : Method = Method.get,
      headers : Fields = Fields.new,
    ) : self
      parsed = uri.is_a?(URI) ? uri : URI.parse(uri)
      scheme = parsed.scheme.try { |s| Scheme.parse(s) }
      authority = if host = parsed.host
                    host_str = host.includes?(':') && !host.starts_with?('[') ? "[#{host}]" : host
                    if port = parsed.port
                      "#{host_str}:#{port}"
                    else
                      host_str
                    end
                  end
      path = parsed.path.empty? ? "/" : parsed.path
      path_with_query = if q = parsed.query
                          "#{path}?#{q}"
                        else
                          path
                        end
      new(
        method: method,
        scheme: scheme,
        authority: authority,
        path_with_query: path_with_query,
        headers: headers,
      )
    end

    # Returns the `OutgoingBody` for direct Crystal writing.
    #
    # ```
    # req = Awsm::Wasi::Http::OutgoingRequest.new
    # req.body.write("hello")
    # ```
    def body : OutgoingBody
      @body
    end

    # Acquires the `OutgoingBody` using WASI one-shot semantics (`wasi:http/types`
    # `outgoing-request.body`).
    #
    # Raises if `#take_body` has already been called.
    #
    # ```
    # req = Awsm::Wasi::Http::OutgoingRequest.new
    # b = req.take_body
    # b.write("payload")
    # ```
    def take_body : OutgoingBody
      _, swapped = @body_taken.compare_and_set(false, true)
      raise "OutgoingRequest body has already been taken" unless swapped
      @body
    end

    # Returns `true` if `#take_body` has been called.
    #
    # ```
    # req = Awsm::Wasi::Http::OutgoingRequest.new
    # req.body_taken? # => false
    # ```
    def body_taken? : Bool
      @body_taken.get
    end

    # Builds a Crystal `URI` from `scheme`, `authority`, and `path_with_query`.
    #
    # Raises `HttpError` (`ErrorCode::Kind::HttpRequestUriInvalid`) if `scheme` or
    # `authority` is missing or malformed.
    #
    # ```
    # req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://example.com/test")
    # req.uri.to_s # => "https://example.com/test"
    # ```
    def uri : URI
      s = @scheme
      a = @authority
      if s.nil? || a.nil? || a.empty?
        raise HttpError.new(ErrorCode.http_request_uri_invalid("Request requires both scheme and authority"))
      end
      pq = @path_with_query || "/"
      pq = "/#{pq}" unless pq.starts_with?('/')
      URI.parse("#{s}://#{a}#{pq}")
    rescue ex : URI::Error
      raise HttpError.new(ErrorCode.http_request_uri_invalid(ex.message))
    end
  end
end
