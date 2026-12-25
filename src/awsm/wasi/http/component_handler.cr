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

    # Longest time that a request may take from its arrival to the end of its
    # response, after which the component is stopped. nil allows any. It takes
    # effect when the component waits or calls the host; only an instruction limit
    # stops one that does neither.
    property time_limit : Time::Span?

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
      run = Run.new(@limits, @config, @client)
      time_limit.try { |limit| run.stop_after(limit) }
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

    # What one request's instance runs in.
    private class Run
      getter store : Component::Store
      getter host : Host

      def initialize(limits : Runtime::ExecutionLimits, config : Config, client : Client?)
        @store = Component::Store.new(limits)
        @host = @store.attach(Host.new(config))
        @store.attach(Access.new(client))
        @finished = Atomic(Bool).new(false)
        @end = Latch.new
      end

      # Ends the instance unless that happened already.
      def finish : Nil
        return if @finished.swap(true)
        @end.open
        @host.close
        @store.close
      end

      def stop_after(limit : Time::Span) : Nil
        deadline = DeadlinePollable.new(Time.instant + limit)
        spawn(name: "awsm-http-limit") do
          Pollable.wait([@end, deadline] of Pollable)
          next if @end.ready?
          Server::Log.warn { "component stopped: it took longer than #{limit}" }
          # Closes the host last, whose resources a running component uses.
          @host.stop
          @store.close
          finish
        end
      end
    end

    private def serve(instance : Component::Instance, run : Run, request : Request) : Response
      result = instance.call(SERVICE, Preview3::REQUEST.own(run.host, request)).as(Component::Values::Result)
      raise Codec.to_error(result.payload.as(Component::Value)) if result.error?
      response = Preview3::RESPONSE.take(result.payload.as(Component::Value))
      spawn(name: "awsm-http-component") do
        response.transmission.wait
        # The component may want to know about it.
        run.host.settle(grace_period)
        run.finish
      end
      response
    end

    # A 0.2 component produces the body before its function returns.
    private def proxy(instance : Component::Instance, run : Run, request : Request) : Response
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
