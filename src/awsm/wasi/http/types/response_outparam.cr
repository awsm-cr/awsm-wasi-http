require "atomic"
require "awsm-wasi"
require "./response"
require "./error_code"

module Awsm::Wasi::Http
  # One-shot response delivery channel (`wasi:http/types` `response-outparam`).
  #
  # Passed to an `IncomingHandler` so the guest or host handler can deliver either
  # an `OutgoingResponse` or an `ErrorCode` exactly once. Backed by an `Atomic(Bool)`
  # guard and a buffered `Channel` (zero `Mutex` usage) with an optional completion
  # callback.
  #
  # ```
  # outparam = Awsm::Wasi::Http::ResponseOutparam.new
  # spawn { outparam.set_response(Awsm::Wasi::Http::OutgoingResponse.text("ok")) }
  # result = outparam.await
  # result.unwrap.status # => 200_u16
  # ```
  class ResponseOutparam
    # Alias for the `Awsm::WASI::Result` delivered through a `ResponseOutparam`.
    alias ResponseResult = Awsm::WASI::Result(OutgoingResponse, ErrorCode)

    @channel : Channel(ResponseResult)
    @resolved : Atomic(Bool)
    @callback : Proc(ResponseResult, Nil)?

    # Creates a new unresolved `ResponseOutparam` with an optional completion callback.
    #
    # ```
    # outparam = Awsm::Wasi::Http::ResponseOutparam.new do |res|
    #   puts "Delivered: #{res.ok?}"
    # end
    # ```
    def initialize(&@callback : ResponseResult -> Nil)
      @channel = Channel(ResponseResult).new(1)
      @resolved = Atomic(Bool).new(false)
    end

    # Creates a new unresolved `ResponseOutparam` without a callback.
    #
    # ```
    # outparam = Awsm::Wasi::Http::ResponseOutparam.new
    # outparam.resolved? # => false
    # ```
    def initialize
      @channel = Channel(ResponseResult).new(1)
      @resolved = Atomic(Bool).new(false)
      @callback = nil
    end

    # Returns `true` if a response or error has already been delivered.
    #
    # ```
    # outparam = Awsm::Wasi::Http::ResponseOutparam.new
    # outparam.resolved? # => false
    # outparam.set_response(Awsm::Wasi::Http::OutgoingResponse.text("hi"))
    # outparam.resolved? # => true
    # ```
    def resolved? : Bool
      @resolved.get
    end

    # Delivers `result` (`OutgoingResponse` or `ErrorCode`) to any awaiting fiber.
    #
    # Returns `true` if this call resolved the outparam, or `false` if it was
    # already resolved by an earlier call.
    #
    # ```
    # outparam = Awsm::Wasi::Http::ResponseOutparam.new
    # ok = Awsm::Wasi::Http::ResponseOutparam::ResponseResult.ok(
    #   Awsm::Wasi::Http::OutgoingResponse.text("done")
    # )
    # outparam.set(ok) # => true
    # outparam.set(ok) # => false
    # ```
    def set(result : ResponseResult) : Bool
      _, swapped = @resolved.compare_and_set(false, true)
      return false unless swapped
      @channel.send(result)
      @channel.close
      @callback.try(&.call(result))
      true
    rescue Channel::ClosedError
      false
    end

    # Convenience helper to deliver a successful `OutgoingResponse`.
    #
    # ```
    # outparam = Awsm::Wasi::Http::ResponseOutparam.new
    # outparam.set_response(Awsm::Wasi::Http::OutgoingResponse.text("hello"))
    # ```
    def set_response(response : OutgoingResponse) : Bool
      set(ResponseResult.ok(response))
    end

    # Convenience helper to deliver an `ErrorCode`.
    #
    # ```
    # outparam = Awsm::Wasi::Http::ResponseOutparam.new
    # outparam.set_error(Awsm::Wasi::Http::ErrorCode.internal_error("boom"))
    # ```
    def set_error(error : ErrorCode) : Bool
      set(ResponseResult.err(error))
    end

    # Blocks the current fiber until the outparam is resolved or `timeout` elapses.
    #
    # If `timeout` expires before `#set` is called, returns an error result containing
    # `ErrorCode.http_response_timeout`.
    #
    # ```
    # outparam = Awsm::Wasi::Http::ResponseOutparam.new
    # outparam.set_response(Awsm::Wasi::Http::OutgoingResponse.text("ok"))
    # outparam.await(1.second).unwrap.status # => 200_u16
    # ```
    def await(timeout : Time::Span? = nil) : ResponseResult
      if t = timeout
        select
        when res = @channel.receive
          res
        when ::timeout(t)
          ResponseResult.err(ErrorCode.http_response_timeout("Timed out waiting for response-outparam"))
        end
      else
        @channel.receive
      end
    end
  end
end
