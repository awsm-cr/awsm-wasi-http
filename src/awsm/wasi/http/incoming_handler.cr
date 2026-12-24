require "./types/request"
require "./types/response_outparam"

module Awsm::Wasi::Http
  # Interface for `wasi:http/incoming-handler@0.2.0` and `wasi:http/handler@0.3.0`
  # server-side request handlers.
  #
  # Implement this module in a Crystal class or wrap a WebAssembly component
  # instance so it can be invoked directly or mounted inside Crystal's standard
  # `HTTP::Server` via `CrystalHandler`.
  #
  # ```
  # class EchoHandler
  #   include Awsm::Wasi::Http::IncomingHandler
  #
  #   def handle(request : Awsm::Wasi::Http::IncomingRequest, response_out : Awsm::Wasi::Http::ResponseOutparam) : Nil
  #     body = String.new(request.consume.read_all)
  #     response_out.set_response(Awsm::Wasi::Http::OutgoingResponse.text("Echo: #{body}"))
  #   end
  # end
  # ```
  module IncomingHandler
    # Handles an `IncomingRequest` and delivers either an `OutgoingResponse` or
    # an `ErrorCode` via `response_out`.
    abstract def handle(request : IncomingRequest, response_out : ResponseOutparam) : Nil
  end

  # Block-backed `IncomingHandler` implementation for ergonomic Crystal handlers
  # and component adapter closures.
  #
  # ```
  # handler = Awsm::Wasi::Http::ProcIncomingHandler.new do |req, outparam|
  #   outparam.set_response(Awsm::Wasi::Http::OutgoingResponse.text("Path: #{req.path_with_query}"))
  # end
  # ```
  class ProcIncomingHandler
    include IncomingHandler

    @block : Proc(IncomingRequest, ResponseOutparam, Nil)

    # Creates a new `ProcIncomingHandler` wrapping `block`.
    #
    # ```
    # handler = Awsm::Wasi::Http::ProcIncomingHandler.new do |_req, outparam|
    #   outparam.set_response(Awsm::Wasi::Http::OutgoingResponse.text("ok"))
    # end
    # ```
    def initialize(&@block : IncomingRequest, ResponseOutparam -> Nil)
    end

    # Invokes the wrapped block with `request` and `response_out`.
    def handle(request : IncomingRequest, response_out : ResponseOutparam) : Nil
      @block.call(request, response_out)
    end
  end
end
