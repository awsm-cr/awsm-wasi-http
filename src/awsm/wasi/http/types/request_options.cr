module Awsm::Wasi::Http
  # Per-request timeout options defined by `wasi:http/types` `request-options`.
  #
  # All durations are represented in nanoseconds (`UInt64?`) to match the WASI
  # `duration` type, with convenience helpers for Crystal `Time::Span`.
  #
  # ```
  # opts = Awsm::Wasi::Http::RequestOptions.new(
  #   connect_timeout_ns: 5_000_000_000_u64,
  #   first_byte_timeout_ns: 10_000_000_000_u64,
  #   between_bytes_timeout_ns: 2_000_000_000_u64,
  # )
  # opts.connect_timeout # => 5.seconds
  # ```
  class RequestOptions
    # Maximum duration (in nanoseconds) to wait for a TCP/TLS connection to be established.
    property connect_timeout_ns : UInt64?

    # Maximum duration (in nanoseconds) to wait for the first byte of the HTTP response.
    property first_byte_timeout_ns : UInt64?

    # Maximum duration (in nanoseconds) to wait between consecutive chunks of the response body.
    property between_bytes_timeout_ns : UInt64?

    # Creates a new `RequestOptions` with optional nanosecond timeouts.
    #
    # ```
    # opts = Awsm::Wasi::Http::RequestOptions.new(connect_timeout_ns: 3_000_000_000_u64)
    # ```
    def initialize(
      @connect_timeout_ns : UInt64? = nil,
      @first_byte_timeout_ns : UInt64? = nil,
      @between_bytes_timeout_ns : UInt64? = nil,
    )
    end

    # Returns `connect_timeout_ns` as a Crystal `Time::Span`, or `nil` if unset.
    #
    # ```
    # opts = Awsm::Wasi::Http::RequestOptions.new(connect_timeout_ns: 1_500_000_000_u64)
    # opts.connect_timeout # => 00:00:01.500000000
    # ```
    def connect_timeout : Time::Span?
      @connect_timeout_ns.try { |ns| Time::Span.new(nanoseconds: ns.to_i64) }
    end

    # Sets `connect_timeout_ns` from a Crystal `Time::Span?`.
    #
    # ```
    # opts = Awsm::Wasi::Http::RequestOptions.new
    # opts.connect_timeout = 5.seconds
    # ```
    def connect_timeout=(span : Time::Span?)
      @connect_timeout_ns = span.try(&.total_nanoseconds.to_u64)
    end

    # Returns `first_byte_timeout_ns` as a Crystal `Time::Span`, or `nil` if unset.
    #
    # ```
    # opts = Awsm::Wasi::Http::RequestOptions.new(first_byte_timeout_ns: 2_000_000_000_u64)
    # opts.first_byte_timeout # => 2.seconds
    # ```
    def first_byte_timeout : Time::Span?
      @first_byte_timeout_ns.try { |ns| Time::Span.new(nanoseconds: ns.to_i64) }
    end

    # Sets `first_byte_timeout_ns` from a Crystal `Time::Span?`.
    #
    # ```
    # opts = Awsm::Wasi::Http::RequestOptions.new
    # opts.first_byte_timeout = 10.seconds
    # ```
    def first_byte_timeout=(span : Time::Span?)
      @first_byte_timeout_ns = span.try(&.total_nanoseconds.to_u64)
    end

    # Returns `between_bytes_timeout_ns` as a Crystal `Time::Span`, or `nil` if unset.
    #
    # ```
    # opts = Awsm::Wasi::Http::RequestOptions.new(between_bytes_timeout_ns: 500_000_000_u64)
    # opts.between_bytes_timeout # => 00:00:00.500000000
    # ```
    def between_bytes_timeout : Time::Span?
      @between_bytes_timeout_ns.try { |ns| Time::Span.new(nanoseconds: ns.to_i64) }
    end

    # Sets `between_bytes_timeout_ns` from a Crystal `Time::Span?`.
    #
    # ```
    # opts = Awsm::Wasi::Http::RequestOptions.new
    # opts.between_bytes_timeout = 1.second
    # ```
    def between_bytes_timeout=(span : Time::Span?)
      @between_bytes_timeout_ns = span.try(&.total_nanoseconds.to_u64)
    end
  end
end
