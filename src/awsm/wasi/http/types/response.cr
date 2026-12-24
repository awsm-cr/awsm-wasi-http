require "atomic"
require "./fields"
require "./body"

module Awsm::Wasi::Http
  # Incoming HTTP response returned by `OutgoingHandler` (`wasi:http/types`
  # `incoming-response`).
  #
  # Headers are immutable per the WASI HTTP specification, and `#consume` yields
  # the `IncomingBody` at most once.
  #
  # ```
  # resp = Awsm::Wasi::Http::IncomingResponse.new(
  #   status: 200_u16,
  #   body: Awsm::Wasi::Http::IncomingBody.from_string("ok"),
  # )
  # resp.status                       # => 200_u16
  # String.new(resp.consume.read_all) # => "ok"
  # ```
  class IncomingResponse
    # Returns the HTTP status code (e.g., `200_u16`).
    getter status : UInt16

    # Returns the immutable response header `Fields`.
    getter headers : Fields

    @body : IncomingBody
    @consumed : Atomic(Bool)

    # Creates a new `IncomingResponse`.
    #
    # The `headers` container is automatically frozen to enforce WASI HTTP immutability.
    #
    # ```
    # resp = Awsm::Wasi::Http::IncomingResponse.new(status: 204_u16)
    # resp.status # => 204_u16
    # ```
    def initialize(
      @status : UInt16 = 200_u16,
      headers : Fields = Fields.new,
      @body : IncomingBody = IncomingBody.empty,
    )
      @headers = headers.immutable? ? headers : headers.clone.freeze!
      @consumed = Atomic(Bool).new(false)
    end

    # Returns `true` if `#consume` has already been called.
    #
    # ```
    # resp = Awsm::Wasi::Http::IncomingResponse.new
    # resp.body_consumed? # => false
    # resp.consume
    # resp.body_consumed? # => true
    # ```
    def body_consumed? : Bool
      @consumed.get
    end

    # Consumes and returns the `IncomingBody` (`wasi:http/types` `incoming-response.consume`).
    #
    # May only be called once; subsequent calls raise.
    #
    # ```
    # resp = Awsm::Wasi::Http::IncomingResponse.new(
    #   body: Awsm::Wasi::Http::IncomingBody.from_string("body")
    # )
    # String.new(resp.consume.read_all) # => "body"
    # ```
    def consume : IncomingBody
      _, swapped = @consumed.compare_and_set(false, true)
      raise "IncomingResponse body has already been consumed" unless swapped
      @body
    end
  end

  # Outgoing HTTP response produced by an `IncomingHandler` (`wasi:http/types`
  # `outgoing-response`).
  #
  # ```
  # resp = Awsm::Wasi::Http::OutgoingResponse.text("Hello, WASI!", status: 200_u16)
  # resp.status                 # => 200_u16
  # String.new(resp.body.bytes) # => "Hello, WASI!"
  # ```
  class OutgoingResponse
    # Returns the HTTP status code (100..599, defaults to `200_u16`).
    getter status : UInt16

    # Returns the response header `Fields`.
    getter headers : Fields

    @body : OutgoingBody
    @body_taken : Atomic(Bool)

    # Creates a new `OutgoingResponse` with `headers` and optional `status` (100..599).
    #
    # Raises `ArgumentError` if `status` is outside `100..599`.
    #
    # ```
    # resp = Awsm::Wasi::Http::OutgoingResponse.new(status: 201_u16)
    # resp.status # => 201_u16
    # ```
    def initialize(
      @headers : Fields = Fields.new,
      status : UInt16 = 200_u16,
      @body : OutgoingBody = OutgoingBody.new,
    )
      validate_status!(status)
      @status = status
      @body_taken = Atomic(Bool).new(false)
    end

    # Convenience constructor for a finished `text/plain; charset=utf-8` response.
    #
    # ```
    # resp = Awsm::Wasi::Http::OutgoingResponse.text("ok")
    # resp.headers.get_strings("content-type") # => ["text/plain; charset=utf-8"]
    # ```
    def self.text(content : String, status : UInt16 = 200_u16, headers : Fields? = nil) : self
      hdrs = headers ? headers.clone : Fields.new
      hdrs.set_string("content-type", "text/plain; charset=utf-8") unless hdrs.has?("content-type")
      resp = new(headers: hdrs, status: status)
      resp.body.write(content)
      resp.body.finish
      resp
    end

    # Convenience constructor for a finished `application/json; charset=utf-8` response.
    #
    # ```
    # resp = Awsm::Wasi::Http::OutgoingResponse.json(%({"ok":true}))
    # resp.headers.get_strings("content-type") # => ["application/json; charset=utf-8"]
    # ```
    def self.json(content : String, status : UInt16 = 200_u16, headers : Fields? = nil) : self
      hdrs = headers ? headers.clone : Fields.new
      hdrs.set_string("content-type", "application/json; charset=utf-8") unless hdrs.has?("content-type")
      resp = new(headers: hdrs, status: status)
      resp.body.write(content)
      resp.body.finish
      resp
    end

    # Sets the HTTP status code (must be in `100..599`).
    #
    # Raises `ArgumentError` if `code` is outside `100..599`.
    #
    # ```
    # resp = Awsm::Wasi::Http::OutgoingResponse.new
    # resp.status = 404_u16
    # ```
    def status=(code : UInt16)
      validate_status!(code)
      @status = code
    end

    # Returns the `OutgoingBody` for direct Crystal writing.
    #
    # ```
    # resp = Awsm::Wasi::Http::OutgoingResponse.new
    # resp.body.write("hello")
    # ```
    def body : OutgoingBody
      @body
    end

    # Acquires the `OutgoingBody` using WASI one-shot semantics (`wasi:http/types`
    # `outgoing-response.body`).
    #
    # Raises if `#take_body` has already been called.
    #
    # ```
    # resp = Awsm::Wasi::Http::OutgoingResponse.new
    # b = resp.take_body
    # b.write("hello")
    # ```
    def take_body : OutgoingBody
      _, swapped = @body_taken.compare_and_set(false, true)
      raise "OutgoingResponse body has already been taken" unless swapped
      @body
    end

    # Returns `true` if `#take_body` has been called.
    #
    # ```
    # resp = Awsm::Wasi::Http::OutgoingResponse.new
    # resp.body_taken? # => false
    # ```
    def body_taken? : Bool
      @body_taken.get
    end

    private def validate_status!(code : UInt16) : Nil
      unless code >= 100_u16 && code <= 599_u16
        raise ArgumentError.new("Invalid HTTP status code: #{code} (expected 100..599)")
      end
    end
  end
end
