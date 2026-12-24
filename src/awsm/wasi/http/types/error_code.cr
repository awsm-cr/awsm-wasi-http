module Awsm::Wasi::Http
  # Structured HTTP error code defined by `wasi:http/types@0.2.0` and `wasi:http/types@0.3.0`.
  #
  # Covers DNS, TCP connection, TLS, HTTP protocol, size limit, sandbox policy,
  # and internal runtime errors with optional structured payloads.
  #
  # ```
  # err = Awsm::Wasi::Http::ErrorCode.http_request_denied("host blocked by policy")
  # err.kind    # => Awsm::Wasi::Http::ErrorCode::Kind::HttpRequestDenied
  # err.message # => "host blocked by policy"
  # ```
  struct ErrorCode
    # Variant discriminant matching the WIT `error-code` enum/variant cases.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.dns_timeout.kind # => Awsm::Wasi::Http::ErrorCode::Kind::DnsTimeout
    # ```
    enum Kind
      # DNS lookup timed out.
      DnsTimeout
      # DNS lookup returned an error (`rcode` in `message`, optional `info_code` in `code`).
      DnsError
      # Destination host was not found.
      DestinationNotFound
      # Destination host is temporarily unavailable.
      DestinationUnavailable
      # Destination IP address is prohibited by sandbox policy (e.g., private/loopback IP).
      DestinationIpProhibited
      # Destination IP address is unroutable.
      DestinationIpUnroutable
      # TCP connection was actively refused by the remote peer.
      ConnectionRefused
      # TCP connection was unexpectedly terminated.
      ConnectionTerminated
      # TCP connection attempt timed out.
      ConnectionTimeout
      # Reading from the connection timed out.
      ConnectionReadTimeout
      # Writing to the connection timed out.
      ConnectionWriteTimeout
      # Maximum concurrent connection limit was reached.
      ConnectionLimitReached
      # TLS protocol negotiation or framing error.
      TlsProtocolError
      # TLS peer certificate verification failed.
      TlsCertificateError
      # TLS alert received from the remote peer (`alert_id` in `code`, `alert_message` in `message`).
      TlsAlertReceived
      # Outgoing HTTP request was denied by host/sandbox policy.
      HttpRequestDenied
      # Server or host requires a `Content-Length` header.
      HttpRequestLengthRequired
      # Request body exceeded the allowed size (`size` in `code`).
      HttpRequestBodySize
      # Request HTTP method is invalid.
      HttpRequestMethodInvalid
      # Request URI is malformed or missing required components.
      HttpRequestUriInvalid
      # Request URI exceeded the maximum allowed length.
      HttpRequestUriTooLong
      # Total size of request headers exceeded the limit (`size` in `code`).
      HttpRequestHeaderSectionSize
      # A single request header exceeded the size limit (`field_name`, `size` in `code`).
      HttpRequestHeaderSize
      # Total size of request trailers exceeded the limit (`size` in `code`).
      HttpRequestTrailerSectionSize
      # A single request trailer exceeded the size limit (`field_name`, `size` in `code`).
      HttpRequestTrailerSize
      # HTTP response ended prematurely before completion.
      HttpResponseIncomplete
      # Total size of response headers exceeded the limit (`size` in `code`).
      HttpResponseHeaderSectionSize
      # A single response header exceeded the size limit (`field_name`, `size` in `code`).
      HttpResponseHeaderSize
      # Response body exceeded the allowed size (`size` in `code`).
      HttpResponseBodySize
      # Total size of response trailers exceeded the limit (`size` in `code`).
      HttpResponseTrailerSectionSize
      # A single response trailer exceeded the size limit (`field_name`, `size` in `code`).
      HttpResponseTrailerSize
      # Unsupported or malformed response transfer coding (`coding` in `message`).
      HttpResponseTransferCoding
      # Unsupported or malformed response content coding (`coding` in `message`).
      HttpResponseContentCoding
      # Timed out waiting for HTTP response headers or body.
      HttpResponseTimeout
      # HTTP protocol upgrade failed.
      HttpUpgradeFailed
      # Generic HTTP protocol framing or parsing error.
      HttpProtocolError
      # Request routing loop was detected.
      LoopDetected
      # Host HTTP configuration error.
      ConfigurationError
      # Unspecified internal error (`message` carries optional diagnostic text).
      InternalError
    end

    # Returns the `Kind` discriminant for this error code.
    getter kind : Kind

    # Returns optional human-readable detail, rcode, coding, or alert message.
    getter message : String?

    # Returns optional numeric payload (byte size, DNS info code, or TLS alert ID).
    getter code : UInt64?

    # Returns optional offending header or trailer field name.
    getter field_name : String?

    # Creates a new `ErrorCode` with the given `kind` and optional payload fields.
    #
    # ```
    # err = Awsm::Wasi::Http::ErrorCode.new(
    #   Awsm::Wasi::Http::ErrorCode::Kind::InternalError,
    #   message: "unexpected failure"
    # )
    # ```
    def initialize(
      @kind : Kind,
      @message : String? = nil,
      @code : UInt64? = nil,
      @field_name : String? = nil,
    )
    end

    # Creates a `Kind::DnsTimeout` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.dns_timeout.kind # => ErrorCode::Kind::DnsTimeout
    # ```
    def self.dns_timeout : self
      new(Kind::DnsTimeout)
    end

    # Creates a `Kind::DnsError` error code with optional `rcode` and `info_code`.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.dns_error("NXDOMAIN", 3_u16)
    # ```
    def self.dns_error(rcode : String? = nil, info_code : UInt16? = nil) : self
      new(Kind::DnsError, message: rcode, code: info_code.try(&.to_u64))
    end

    # Creates a `Kind::DestinationNotFound` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.destination_not_found
    # ```
    def self.destination_not_found(message : String? = nil) : self
      new(Kind::DestinationNotFound, message: message)
    end

    # Creates a `Kind::DestinationUnavailable` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.destination_unavailable
    # ```
    def self.destination_unavailable(message : String? = nil) : self
      new(Kind::DestinationUnavailable, message: message)
    end

    # Creates a `Kind::DestinationIpProhibited` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.destination_ip_prohibited("127.0.0.1 is private")
    # ```
    def self.destination_ip_prohibited(message : String? = nil) : self
      new(Kind::DestinationIpProhibited, message: message)
    end

    # Creates a `Kind::DestinationIpUnroutable` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.destination_ip_unroutable
    # ```
    def self.destination_ip_unroutable(message : String? = nil) : self
      new(Kind::DestinationIpUnroutable, message: message)
    end

    # Creates a `Kind::ConnectionRefused` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.connection_refused
    # ```
    def self.connection_refused(message : String? = nil) : self
      new(Kind::ConnectionRefused, message: message)
    end

    # Creates a `Kind::ConnectionTerminated` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.connection_terminated
    # ```
    def self.connection_terminated(message : String? = nil) : self
      new(Kind::ConnectionTerminated, message: message)
    end

    # Creates a `Kind::ConnectionTimeout` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.connection_timeout
    # ```
    def self.connection_timeout(message : String? = nil) : self
      new(Kind::ConnectionTimeout, message: message)
    end

    # Creates a `Kind::ConnectionReadTimeout` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.connection_read_timeout
    # ```
    def self.connection_read_timeout(message : String? = nil) : self
      new(Kind::ConnectionReadTimeout, message: message)
    end

    # Creates a `Kind::ConnectionWriteTimeout` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.connection_write_timeout
    # ```
    def self.connection_write_timeout(message : String? = nil) : self
      new(Kind::ConnectionWriteTimeout, message: message)
    end

    # Creates a `Kind::TlsProtocolError` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.tls_protocol_error("handshake failed")
    # ```
    def self.tls_protocol_error(message : String? = nil) : self
      new(Kind::TlsProtocolError, message: message)
    end

    # Creates a `Kind::TlsCertificateError` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.tls_certificate_error("expired cert")
    # ```
    def self.tls_certificate_error(message : String? = nil) : self
      new(Kind::TlsCertificateError, message: message)
    end

    # Creates a `Kind::TlsAlertReceived` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.tls_alert_received(40_u8, "handshake_failure")
    # ```
    def self.tls_alert_received(alert_id : UInt8? = nil, alert_message : String? = nil) : self
      new(Kind::TlsAlertReceived, message: alert_message, code: alert_id.try(&.to_u64))
    end

    # Creates a `Kind::HttpRequestDenied` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.http_request_denied("port 22 not allowed")
    # ```
    def self.http_request_denied(message : String? = nil) : self
      new(Kind::HttpRequestDenied, message: message)
    end

    # Creates a `Kind::HttpRequestBodySize` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.http_request_body_size(10_485_760_u64)
    # ```
    def self.http_request_body_size(size : UInt64? = nil) : self
      new(Kind::HttpRequestBodySize, code: size)
    end

    # Creates a `Kind::HttpRequestUriInvalid` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.http_request_uri_invalid("missing authority")
    # ```
    def self.http_request_uri_invalid(message : String? = nil) : self
      new(Kind::HttpRequestUriInvalid, message: message)
    end

    # Creates a `Kind::HttpRequestHeaderSectionSize` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.http_request_header_section_size(65536_u32)
    # ```
    def self.http_request_header_section_size(size : UInt32? = nil) : self
      new(Kind::HttpRequestHeaderSectionSize, code: size.try(&.to_u64))
    end

    # Creates a `Kind::HttpResponseHeaderSectionSize` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.http_response_header_section_size(65536_u32)
    # ```
    def self.http_response_header_section_size(size : UInt32? = nil) : self
      new(Kind::HttpResponseHeaderSectionSize, code: size.try(&.to_u64))
    end

    # Creates a `Kind::HttpResponseBodySize` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.http_response_body_size(52_428_800_u64)
    # ```
    def self.http_response_body_size(size : UInt64? = nil) : self
      new(Kind::HttpResponseBodySize, code: size)
    end

    # Creates a `Kind::HttpResponseTimeout` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.http_response_timeout
    # ```
    def self.http_response_timeout(message : String? = nil) : self
      new(Kind::HttpResponseTimeout, message: message)
    end

    # Creates a `Kind::HttpProtocolError` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.http_protocol_error("malformed response")
    # ```
    def self.http_protocol_error(message : String? = nil) : self
      new(Kind::HttpProtocolError, message: message)
    end

    # Creates a `Kind::ConfigurationError` error code.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.configuration_error("invalid TLS config")
    # ```
    def self.configuration_error(message : String? = nil) : self
      new(Kind::ConfigurationError, message: message)
    end

    # Creates a `Kind::InternalError` error code with optional diagnostic `message`.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.internal_error("unexpected host error")
    # ```
    def self.internal_error(message : String? = nil) : self
      new(Kind::InternalError, message: message)
    end

    # Writes a human-readable description of this error code to `io`.
    #
    # ```
    # Awsm::Wasi::Http::ErrorCode.http_request_denied("blocked").to_s
    # # => "HttpRequestDenied: blocked"
    # ```
    def to_s(io : IO) : Nil
      io << @kind.to_s
      if fn = @field_name
        io << " (" << fn << ")"
      end
      if c = @code
        io << " [" << c << "]"
      end
      if msg = @message
        io << ": " << msg
      end
    end
  end

  # Exception wrapper around an `ErrorCode` for Crystal callers that prefer
  # exception-based error handling.
  #
  # ```
  # err = Awsm::Wasi::Http::HttpError.new(Awsm::Wasi::Http::ErrorCode.connection_refused)
  # err.error_code.kind # => Awsm::Wasi::Http::ErrorCode::Kind::ConnectionRefused
  # ```
  class HttpError < Exception
    # Returns the underlying WASI HTTP `ErrorCode`.
    getter error_code : ErrorCode

    # Creates a new `HttpError` wrapping `error_code`.
    #
    # ```
    # raise Awsm::Wasi::Http::HttpError.new(Awsm::Wasi::Http::ErrorCode.dns_timeout)
    # ```
    def initialize(@error_code : ErrorCode)
      super(@error_code.to_s)
    end
  end
end
