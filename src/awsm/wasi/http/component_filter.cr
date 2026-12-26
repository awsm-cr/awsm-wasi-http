require "./component_run"

module Awsm::WASI::HTTP
  # Lets a component of the `wasi:http/filter` world (0.3) see and change the
  # requests to a handler, and its responses. WASI marks this world as unstable.
  #
  # ```
  # filter = Awsm::WASI::HTTP::ComponentFilter.new(linker, component)
  # server = Awsm::WASI::HTTP::Server.new(listener) do |request|
  #   filter.call(request) { |filtered| handler.call(filtered) }
  # end
  # ```
  #
  # The request and the response get an instance each, so that the first takes no
  # memory while the handler works on its answer.
  class ComponentFilter
    private REQUEST  = "wasi:http/filter-handler@#{Preview3::VERSION}#handle-request"
    private RESPONSE = "wasi:http/filter-handler@#{Preview3::VERSION}#handle-response"

    # Time an instance has to finish its work once it is not needed any more.
    property grace_period : Time::Span = 5.seconds

    # Longest time that each of the two instances may exist, including the time
    # it takes to send the body of its response, unless that is the handler's. nil
    # allows any.
    property time_limit : Time::Span? = ComponentRun::TIME_LIMIT

    # Memory that all instances may take together, like that of
    # `ComponentHandler#memory_budget`.
    property memory_budget : Runtime::MemoryBudget? = ComponentRun.memory_budget

    # Takes the same as `ComponentHandler.new`.
    def initialize(@linker : Component::Linker, @component : Component::CompiledComponent,
                   @config : Config = Config.new, @client : Client? = nil,
                   @limits : Runtime::ExecutionLimits = Runtime::ExecutionLimits.default)
    end

    # Yields the request that the component makes of *request*, and returns what
    # it makes of the response. If the component answers the request itself,
    # nothing is yielded and its answer is returned as it is.
    #
    # Raises `Error` if the component reported one, and whatever else made it or
    # the block fail. The response must be sent or closed.
    def call(request : Request, & : Request -> Response) : Response
      answered = Latch.new
      instance, action = run(REQUEST, answered) { |host| Preview3::REQUEST.own(host, request) }
      name, message = Component.interpret(REQUEST) do
        variant = action.as(Component::Values::Variant)
        {variant.name, variant.payload.as(Component::Value)}
      end
      if name == "respond"
        response = Preview3::RESPONSE.take(message)
        instance.limit(response.body)
      else
        forwarded = Preview3::REQUEST.take(message)
        begin
          origin = yield forwarded
        rescue ex
          forwarded.close
          raise ex
        end
        response = respond(origin, answered)
      end
      spawn(name: "awsm-http-filter") do
        response.transmission.wait
        answered.open
      end
      response
    rescue ex
      answered.try(&.open)
      raise ex
    end

    private def respond(origin : Response, answered : Latch) : Response
      body = origin.body
      instance, result = run(RESPONSE, answered) { |host| Preview3::RESPONSE.own(host, origin) }
      Preview3::RESPONSE.take(result).tap do |response|
        instance.limit(response.body) unless response.body.same?(body)
      end
    rescue ex
      origin.close
      raise ex
    end

    # Calls one of the functions with what the block returns. Returns the instance and
    # the value of its `ok`.
    private def run(name : String, answered : Latch, & : Host -> Component::Resource) : {ComponentRun, Component::Value}
      run = ComponentRun.new(@limits, @config, @client, time_limit, memory_budget)
      begin
        instance = @linker.instantiate(run.store, @component)
        raise Component::LinkError.new("component does not export wasi:http/filter-handler") unless instance.func?(name)
        returned = instance.call(name, yield run.host)
        payload = Component.interpret(name) do
          result = returned.as(Component::Values::Result)
          result.payload.as(Component::Value).tap { |value| raise Codec.to_error(value) if result.error? }
        end
        run.finish_when_idle(answered, grace_period)
        {run, payload}
      rescue ex
        run.finish
        raise ex
      end
    end
  end
end
