require "./bindings/body_streams"
require "./bindings/shared"
require "./preview3/guest_content"
require "./preview3/received_content"

module Awsm::WASI::HTTP
  # :nodoc:
  # `wasi:http` 0.3.
  module Preview3
    extend self

    alias V = Component::V
    alias Value = Component::Value
    alias Types = Component::Types

    VERSION = WASI::Preview3::VERSION

    FIELDS   = ResourceKind(Fields).new("fields")
    REQUEST  = ResourceKind(Request).new("request")
    RESPONSE = ResourceKind(Response).new("response")
    OPTIONS  = ResourceKind(SharedFunctions::Options).new("request-options")

    # `result<_, error-code>` and `result<option<trailers>, error-code>`.
    private SENT     = Types::ResultType.new(nil, Codec::ERROR_TYPE)
    private TRAILERS = Types::ResultType.new(Types::OptionType.new(Types::OwnType.new(FIELDS.type)), Codec::ERROR_TYPE)

    def define(linker : Component::Linker) : Nil
      linker.interface("wasi:http/types@#{VERSION}") do |interface|
        definition = Bindings::Definition.new(interface)
        fields(definition)
        SharedFunctions.options(definition, OPTIONS, "get-", frozen: V.variant("immutable"))
        definition.func("[method]request-options.clone") { |call| OPTIONS.own(call.host, OPTIONS.get(call[0]).copy(frozen: false)) }
        request(definition)
        response(definition)
      end
      linker.interface("wasi:http/client@#{VERSION}") { |interface| exchange(Bindings::Definition.new(interface), "send") }
      # Components that answer requests may import what they export, to pass
      # requests on. There is nobody behind the host but the network.
      linker.interface("wasi:http/handler@#{VERSION}") { |interface| exchange(Bindings::Definition.new(interface), "handle") }
    end

    private def exchange(definition, name : String) : Nil
      definition.resource("request", REQUEST)
      definition.resource("response", RESPONSE)
      definition.waiting(name) do |call|
        V.ok(RESPONSE.own(call.host, Access.of(call.store).send(REQUEST.take(call[0]))))
      rescue ex : Error
        V.error(Codec.error(ex))
      end
    end

    private def fields(definition) : Nil
      report = ->(ex : FieldError) { V.variant(ex.kind.to_s.underscore.tr("_", "-")).as(Value) }
      SharedFunctions.fields(definition, FIELDS, "copy-all", &report)
      definition.func("[method]fields.get-and-delete") do |call|
        SharedFunctions.attempt(report) { V.list(FIELDS.get(call[0]).delete(call.string(1))) }
      end
    end

    private def request(definition) : Nil
      definition.resource("request", REQUEST)
      SharedFunctions.request_getters(definition, "request", "get-") { |call| REQUEST.get(call[0]) }
      SharedFunctions.request_setters(definition, "request") { |call| REQUEST.get(call[0]) }
      definition.func("[static]request.new") do |call|
        headers, body = outgoing(call)
        request = Request.new(headers, body)
        if options = call.option(3)
          request.timeouts = OPTIONS.take(options).timeouts
        end
        V.tuple(REQUEST.own(call.host, request), sent(call, request.transmission))
      end
      definition.func("[method]request.get-options") do |call|
        timeouts = REQUEST.get(call[0]).timeouts
        next V.none if timeouts == Timeouts.new
        V.some(OPTIONS.own(call.host, SharedFunctions::Options.of(timeouts)))
      end
      definition.func("[method]request.get-headers") { |call| FIELDS.own(call.host, REQUEST.get(call[0]).headers) }
      definition.func("[static]request.consume-body") do |call|
        request = REQUEST.take(call[0])
        incoming(call, request.body, request.transmission)
      end
    end

    private def response(definition) : Nil
      definition.resource("response", RESPONSE)
      SharedFunctions.status(definition, "response", "get-") { |call| RESPONSE.get(call[0]) }
      definition.func("[static]response.new") do |call|
        headers, body = outgoing(call)
        response = Response.new(200, headers, body)
        V.tuple(RESPONSE.own(call.host, response), sent(call, response.transmission))
      end
      definition.func("[method]response.get-headers") { |call| FIELDS.own(call.host, RESPONSE.get(call[0]).headers) }
      definition.func("[static]response.consume-body") do |call|
        response = RESPONSE.take(call[0])
        incoming(call, response.body, response.transmission)
      end
    end

    # Takes headers, content and trailers from the first three arguments. The
    # content is moved in the background, as fast as the body is read.
    private def outgoing(call : Bindings::Call) : {Fields, Body}
      headers = FIELDS.take(call[0]).freeze
      contents = call.option(1).as(Component::StreamReader?)
      trailers = call[2].as(Component::FutureReader)
      if contents && (body = ReceivedContent.reclaim(contents, trailers, headers))
        return {headers, Access.of(call.store).adopt(body)}
      end
      body = contents ? Access.of(call.store).outgoing_body(headers) : Body.new(length: 0_u64)
      GuestContent.new(call.host, call.store, contents, trailers).fill(body)
      {headers, body}
    end

    # A future that tells how sending went.
    private def sent(call : Bindings::Call, transmission : Transmission) : Value
      writer, future = call.store.future(SENT)
      call.host.transfer(call.store) do
        error = transmission.wait
        writer.write(error ? V.error(Codec.error(error)) : V.ok)
      ensure
        writer.close
      end
      future
    end

    # Hands a body to the guest, as a tuple of its content and a future with its
    # trailers. The second argument tells how handling the message went.
    private def incoming(call : Bindings::Call, body : Body, transmission : Transmission) : Value
      settle(call, call[1].as(Component::FutureReader), transmission)
      ReceivedContent.new(body).supply(call.host, call.store)
    end

    private def settle(call : Bindings::Call, result : Component::FutureReader, transmission : Transmission) : Nil
      call.host.transfer(call.store) do
        value = result.read.as(Component::Values::Result?)
        transmission.finish(value && value.error? ? Codec.to_error(value.payload.as(Value)) : nil)
      ensure
        result.close
      end
    end
  end
end
