require "./bindings/body_streams"
require "./bindings/shared"
require "./preview2/messages"
require "./preview2/exchange"

module Awsm::WASI::HTTP
  # :nodoc:
  # `wasi:http` 0.2.
  module Preview2
    extend self

    alias V = Component::V
    alias Value = Component::Value

    # The resources of `wasi:io`.
    alias IOResources = WASI::Preview2::Resources

    VERSION = WASI::Preview2::VERSION

    FIELDS            = ResourceKind(Fields).new("fields")
    OPTIONS           = ResourceKind(SharedFunctions::Options).new("request-options")
    INCOMING_REQUEST  = ResourceKind(Message(Request)).new("incoming-request")
    OUTGOING_REQUEST  = ResourceKind(Message(Request)).new("outgoing-request")
    INCOMING_RESPONSE = ResourceKind(Message(Response)).new("incoming-response")
    OUTGOING_RESPONSE = ResourceKind(Message(Response)).new("outgoing-response")
    INCOMING_BODY     = ResourceKind(IncomingBody).new("incoming-body")
    OUTGOING_BODY     = ResourceKind(OutgoingBody).new("outgoing-body")
    FUTURE_TRAILERS   = ResourceKind(FutureTrailers).new("future-trailers")
    FUTURE_RESPONSE   = ResourceKind(FutureResponse).new("future-incoming-response")
    OUTPARAM          = ResourceKind(ResponseOutparam).new("response-outparam")

    def define(linker : Component::Linker) : Nil
      linker.interface("wasi:http/types@#{VERSION}") do |interface|
        definition = Bindings::Definition.new(interface)
        definition.resource("input-stream", IOResources::INPUT_STREAM)
        definition.resource("output-stream", IOResources::OUTPUT_STREAM)
        definition.resource("io-error", IOResources::ERROR)
        definition.resource("pollable", IOResources::POLLABLE)
        definition.func("http-error-code") do |call|
          V.option(IOResources::ERROR.get(call[0]).as?(Error).try { |error| Codec.error(error) })
        end
        # 0.2 has no case for fields that are too large.
        SharedFunctions.fields(definition, FIELDS, "entries") do |ex|
          name = ex.kind.size_exceeded? ? "invalid-syntax" : ex.kind.to_s.underscore.tr("_", "-")
          V.variant(name).as(Value)
        end
        SharedFunctions.options(definition, OPTIONS, "", frozen: nil)
        incoming(definition)
        outgoing(definition)
        bodies(definition)
        exchange(definition)
      end
      linker.interface("wasi:http/outgoing-handler@#{VERSION}") { |interface| handler(Bindings::Definition.new(interface)) }
    end

    private def incoming(definition) : Nil
      definition.resource("incoming-request", INCOMING_REQUEST)
      SharedFunctions.request_getters(definition, "incoming-request", "") { |call| INCOMING_REQUEST.get(call[0]).content }
      definition.func("[method]incoming-request.headers") { |call| headers(call, INCOMING_REQUEST.get(call[0])) }
      definition.func("[method]incoming-request.consume") { |call| consume(call, INCOMING_REQUEST.get(call[0])) }

      definition.resource("incoming-response", INCOMING_RESPONSE)
      definition.func("[method]incoming-response.status") { |call| INCOMING_RESPONSE.get(call[0]).content.status.to_u16 }
      definition.func("[method]incoming-response.headers") { |call| headers(call, INCOMING_RESPONSE.get(call[0])) }
      definition.func("[method]incoming-response.consume") { |call| consume(call, INCOMING_RESPONSE.get(call[0])) }
    end

    private def outgoing(definition) : Nil
      definition.resource("outgoing-request", OUTGOING_REQUEST)
      definition.func("[constructor]outgoing-request") do |call|
        headers = FIELDS.take(call[0]).freeze
        request = Request.new(headers, Access.of(call.store).outgoing_body(headers))
        OUTGOING_REQUEST.own(call.host, Message.new(request))
      end
      SharedFunctions.request_getters(definition, "outgoing-request", "") { |call| OUTGOING_REQUEST.get(call[0]).content }
      SharedFunctions.request_setters(definition, "outgoing-request") { |call| OUTGOING_REQUEST.get(call[0]).content }
      definition.func("[method]outgoing-request.headers") { |call| headers(call, OUTGOING_REQUEST.get(call[0])) }
      definition.func("[method]outgoing-request.body") { |call| produce(call, OUTGOING_REQUEST.get(call[0])) }

      definition.resource("outgoing-response", OUTGOING_RESPONSE)
      definition.func("[constructor]outgoing-response") do |call|
        headers = FIELDS.take(call[0]).freeze
        response = Response.new(200, headers, Access.of(call.store).outgoing_body(headers))
        OUTGOING_RESPONSE.own(call.host, Message.new(response))
      end
      SharedFunctions.status(definition, "outgoing-response", "") { |call| OUTGOING_RESPONSE.get(call[0]).content }
      definition.func("[method]outgoing-response.headers") { |call| headers(call, OUTGOING_RESPONSE.get(call[0])) }
      definition.func("[method]outgoing-response.body") { |call| produce(call, OUTGOING_RESPONSE.get(call[0])) }
    end

    private def bodies(definition) : Nil
      definition.resource("incoming-body", INCOMING_BODY)
      definition.func("[method]incoming-body.stream") do |call|
        stream = INCOMING_BODY.get(call[0]).stream
        stream ? V.ok(IOResources::INPUT_STREAM.own(call.host, stream)) : V.error
      end
      definition.func("[static]incoming-body.finish") do |call|
        FUTURE_TRAILERS.own(call.host, INCOMING_BODY.take(call[0]).finish)
      end

      definition.resource("future-trailers", FUTURE_TRAILERS)
      definition.func("[method]future-trailers.subscribe") do |call|
        WASI::Preview2.subscribe(call.host, FUTURE_TRAILERS.get(call[0]).task, FUTURE_TRAILERS.handle(call[0]))
      end
      definition.func("[method]future-trailers.get") do |call|
        host = call.host
        once(FUTURE_TRAILERS.get(call[0])) do |trailers|
          V.option(trailers.try { |fields| FIELDS.own(host, fields.freeze) })
        end
      end

      definition.resource("outgoing-body", OUTGOING_BODY)
      definition.func("[method]outgoing-body.write") do |call|
        stream = OUTGOING_BODY.get(call[0]).stream
        stream ? V.ok(IOResources::OUTPUT_STREAM.own(call.host, stream)) : V.error
      end
      definition.func("[static]outgoing-body.finish") do |call|
        OUTGOING_BODY.take(call[0]).finish(call.option(1).try { |trailers| FIELDS.take(trailers) })
        V.ok
      rescue ex : Error
        V.error(Codec.error(ex))
      end
    end

    private def exchange(definition) : Nil
      definition.resource("response-outparam", OUTPARAM)
      definition.func("[method]response-outparam.send-informational") do |call|
        OUTPARAM.get(call[0]).inform(call[1].as(UInt16).to_i, FIELDS.take(call[2]))
        V.ok
      rescue ex : Error
        V.error(Codec.error(ex))
      end
      definition.func("[static]response-outparam.set") do |call|
        result = call[1].as(Component::Values::Result)
        payload = result.payload.as(Value)
        OUTPARAM.take(call[0]).set(result.ok? ? OUTGOING_RESPONSE.take(payload).sealed : Codec.to_error(payload))
        nil
      end

      definition.resource("future-incoming-response", FUTURE_RESPONSE)
      definition.func("[method]future-incoming-response.subscribe") do |call|
        WASI::Preview2.subscribe(call.host, FUTURE_RESPONSE.get(call[0]).task, FUTURE_RESPONSE.handle(call[0]))
      end
      definition.func("[method]future-incoming-response.get") do |call|
        host = call.host
        once(FUTURE_RESPONSE.get(call[0])) { |response| INCOMING_RESPONSE.own(host, Message.new(response)) }
      end
    end

    private def handler(definition) : Nil
      definition.resource("outgoing-request", OUTGOING_REQUEST)
      definition.resource("request-options", OPTIONS)
      definition.resource("future-incoming-response", FUTURE_RESPONSE)
      definition.func("handle") do |call|
        request = OUTGOING_REQUEST.take(call[0]).sealed
        if options = call.option(1)
          request.timeouts = OPTIONS.take(options).timeouts
        end
        access = Access.of(call.store)
        access.check(request)
        V.ok(FUTURE_RESPONSE.own(call.host, FutureResponse.new { access.send(request) }))
      rescue ex : Error
        V.error(Codec.error(ex))
      end
    end

    private def headers(call : Bindings::Call, message : Message) : Value
      FIELDS.own(call.host, message.content.headers)
    end

    private def consume(call : Bindings::Call, message : Message) : Value
      body = message.take_body
      body ? V.ok(INCOMING_BODY.own(call.host, IncomingBody.new(body))) : V.error
    end

    private def produce(call : Bindings::Call, message : Message) : Value
      body = message.take_body
      body ? V.ok(OUTGOING_BODY.own(call.host, OutgoingBody.new(body))) : V.error
    end

    # Encodes what a future holds, which can be asked for once it is ready.
    private def once(future : Future(T), & : T -> Value) : Value forall T
      return V.none unless future.task.ready?
      return V.some(V.error) unless future.claim
      V.some(V.ok(begin
        V.ok(yield future.task.result)
      rescue ex : Error
        V.error(Codec.error(ex))
      end))
    end
  end
end
