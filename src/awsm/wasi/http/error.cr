require "awsm-ast"

module Awsm::WASI::HTTP
  # The cases of `wasi:http/types.error-code`, in order.
  enum ErrorKind
    DNSTimeout
    DNSError
    DestinationNotFound
    DestinationUnavailable
    DestinationIPProhibited
    DestinationIPUnroutable
    ConnectionRefused
    ConnectionTerminated
    ConnectionTimeout
    ConnectionReadTimeout
    ConnectionWriteTimeout
    ConnectionLimitReached
    TLSProtocolError
    TLSCertificateError
    TLSAlertReceived
    RequestDenied
    RequestLengthRequired
    RequestBodySize
    RequestMethodInvalid
    RequestURIInvalid
    RequestURITooLong
    RequestHeaderSectionSize
    RequestHeaderSize
    RequestTrailerSectionSize
    RequestTrailerSize
    ResponseIncomplete
    ResponseHeaderSectionSize
    ResponseHeaderSize
    ResponseBodySize
    ResponseTrailerSectionSize
    ResponseTrailerSize
    ResponseTransferCoding
    ResponseContentCoding
    ResponseTimeout
    UpgradeFailed
    ProtocolError
    LoopDetected
    ConfigurationError
    InternalError
  end

  # A failed exchange, reported to guests as an `error-code`.
  class Error < ::Awsm::Error::Base
    getter kind : ErrorKind

    # The offending size, for kinds that carry one.
    getter size : UInt64?

    # The text payload for guests, for kinds that carry one.
    getter detail : String?

    def initialize(@kind : ErrorKind, @detail : String? = nil, @size : UInt64? = nil, cause : Exception? = nil)
      super("#{kind}#{detail.try { |text| ": #{text}" }}", cause)
    end
  end

  # The cases of `wasi:http/types.header-error`.
  enum FieldErrorKind
    InvalidSyntax
    Forbidden
    Immutable
    SizeExceeded
  end

  # A rejected change to `Fields`.
  class FieldError < ::Awsm::Error::Base
    getter kind : FieldErrorKind

    def initialize(@kind : FieldErrorKind)
      super("header error: #{kind}")
    end
  end
end
