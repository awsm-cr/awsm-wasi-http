require "./component_run"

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

    # Longest time that a request may take from its arrival to the end of its
    # response, after which the component is stopped and the body of its response
    # breaks off. nil allows any, which lets a few clients or a stuck component occupy a server for good.
    property time_limit : Time::Span? = ComponentRun::TIME_LIMIT

    # Memory that the instances of all requests may take together, 2 GiB unless
    # changed. When there is none left, requests fail. nil allows any. May be
    # shared with other handlers and filters.
    property memory_budget : Runtime::MemoryBudget? = ComponentRun.memory_budget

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
      run = ComponentRun.new(@limits, @config, @client, time_limit, memory_budget)
      begin
        instance = @linker.instantiate(run.store, @component)
        if instance.func?(SERVICE)
          serve(instance, run, request)
        elsif instance.func?(PROXY)
          proxy(instance, run, request)
        else
          raise Component::LinkError.new("component does not export wasi:http/handler")
        end
      rescue ex
        run.finish
        raise ex
      end
    end

    private def serve(instance : Component::Instance, run : ComponentRun, request : Request) : Response
      returned = instance.call(SERVICE, Preview3::REQUEST.own(run.host, request))
      response = Component.interpret(SERVICE) do
        result = returned.as(Component::Values::Result)
        raise Codec.to_error(result.payload.as(Component::Value)) if result.error?
        Preview3::RESPONSE.take(result.payload.as(Component::Value))
      end
      run.limit(response.body)
      run.finish_after(response.transmission, grace_period)
      response
    end

    # A 0.2 component produces the body before its function returns.
    private def proxy(instance : Component::Instance, run : ComponentRun, request : Request) : Response
      outparam = Preview2::ResponseOutparam.new(request)
      incoming = Preview2::INCOMING_REQUEST.own(run.host, Preview2::Message.new(request))
      parameter = Preview2::OUTPARAM.own(run.host, outparam)
      spawn(name: "awsm-http-component") do
        instance.call(PROXY, incoming, parameter)
        outparam.close
      rescue ex
        Server::Log.error(exception: ex) { "component failed" }
        outparam.set(ex)
      ensure
        # Breaks off a body that was not finished.
        run.finish
      end
      outparam.wait
    end
  end
end
