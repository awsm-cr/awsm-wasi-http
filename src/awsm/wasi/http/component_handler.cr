require "./linker"

module Awsm::WASI::HTTP
  # Answers requests with a component of the `wasi:http/service` (0.3) or
  # `wasi:http/proxy` (0.2) world. Every request gets an instance of its own, so
  # requests cannot see each other's data.
  #
  # ```
  # handler = Awsm::WASI::HTTP::ComponentHandler.new(linker, component)
  # server = Awsm::WASI::HTTP::Server.new(listener) { |request| handler.call(request) }
  # ```
  class ComponentHandler
    private SERVICE = "wasi:http/handler@#{Preview3::VERSION}#handle"
    private PROXY   = "wasi:http/incoming-handler@#{Preview2::VERSION}#handle"

    # Time a component has to finish its work once its response was sent.
    property grace_period : Time::Span = 5.seconds

    # *linker* must define what the component imports. *config* applies to all
    # requests, *limits* to each. *client* sends the component's own requests,
    # which are denied without one.
    def initialize(@linker : Component::Linker, @component : Component::CompiledComponent,
                   @config : Config = Config.new, @client : Client? = nil,
                   @limits : Runtime::ExecutionLimits = Runtime::ExecutionLimits.default)
    end

    # Returns the component's response, whose body may still be on its way.
    # Raises `Error` if the component reported one, and whatever else made it
    # fail. The response must be sent or closed, which ends the instance.
    def call(request : Request) : Response
      store = Component::Store.new(@limits)
      host = store.attach(Host.new(@config))
      store.attach(Access.new(@client))
      begin
        instance = @linker.instantiate(store, @component)
        if instance.func?(SERVICE)
          serve(instance, store, host, request)
        elsif instance.func?(PROXY)
          proxy(instance, store, host, request)
        else
          raise Component::LinkError.new("component does not export wasi:http/handler")
        end
      rescue ex
        finish(store, host)
        raise ex
      end
    end

    private def serve(instance, store, host, request) : Response
      result = instance.call(SERVICE, Preview3::REQUEST.own(host, request)).as(Component::Values::Result)
      raise Codec.to_error(result.payload.as(Component::Value)) if result.error?
      response = Preview3::RESPONSE.take(result.payload.as(Component::Value))
      spawn(name: "awsm-http-component") do
        response.transmission.wait
        # The component may want to know about it.
        host.settle(grace_period)
        finish(store, host)
      end
      response
    end

    # A 0.2 component produces the body before its function returns.
    private def proxy(instance, store, host, request) : Response
      outparam = Preview2::ResponseOutparam.new
      incoming = Preview2::INCOMING_REQUEST.own(host, Preview2::Message.new(request))
      parameter = Preview2::OUTPARAM.own(host, outparam)
      spawn(name: "awsm-http-component") do
        instance.call(PROXY, incoming, parameter)
        outparam.close
      rescue ex
        Server::Log.error(exception: ex) { "component failed" }
        outparam.set(ex)
      ensure
        # Breaks off a body that was not finished.
        finish(store, host)
      end
      outparam.wait
    end

    private def finish(store : Component::Store, host : Host) : Nil
      host.close
      store.close
    end
  end
end
