require "./linker"

module Awsm::WASI::HTTP
  # :nodoc:
  # What the instance that handles one message runs in.
  class ComponentRun
    # Longest time that an instance may exist, unless somebody decides otherwise.
    TIME_LIMIT = 30.seconds

    # What all instances may take, unless somebody decides otherwise.
    def self.memory_budget : Runtime::MemoryBudget
      Runtime::MemoryBudget.new(2_u64 << 30)
    end

    getter store : Component::Store
    getter host : Host

    # Whether nobody needs the instance any more.
    @spare : Atomic(Bool)

    @answer : Body?

    # The instance is stopped after *time_limit*, whatever it does.
    def initialize(limits : Runtime::ExecutionLimits, config : Config, client : Client?, time_limit : Time::Span?, memory_budget : Runtime::MemoryBudget? = nil)
      @store = Component::Store.new(limits, memory_budget, thread_context: config.thread_context)
      @host = @store.attach(Host.new(config))
      @store.attach(Access.new(client))
      @finished = Atomic(Bool).new(false)
      @spare = Atomic(Bool).new(false)
      @end = Latch.new
      @lock = Sync::RWLock.new
      @expired = false
      time_limit.try { |limit| stop_after(limit) }
    end

    # Applies the time limit to the body of the answer as well, which may be one that
    # the instance only passes on.
    def limit(answer : Body) : Nil
      expired = @lock.write do
        @answer = answer
        @expired
      end
      expire(answer) if expired
    end

    private def expire(answer : Body) : Nil
      answer.fail(Error.new(:response_timeout))
    end

    # Ends the instance unless that happened already.
    def finish : Nil
      return if @finished.swap(true)
      @end.open
      @host.close
      @store.close
    end

    # Ends the instance once a message it made was sent, which it may want to
    # learn about within *grace*.
    def finish_after(transmission : Transmission, grace : Time::Span) : Nil
      spawn(name: "awsm-http-component") do
        transmission.wait
        @host.settle(grace)
        finish
      end
    end

    # Ends the instance once it has nothing left to pass on, but not before
    # *grace*, or once *done* is ready.
    def finish_when_idle(done : Pollable, grace : Time::Span) : Nil
      spawn(name: "awsm-http-component") do
        @host.settle(done)
        @spare.set(true)
        Pollable.wait([done, DeadlinePollable.new(Time.instant + grace)] of Pollable)
        @host.settle(grace)
        finish
      end
    end

    private def stop_after(limit : Time::Span) : Nil
      deadline = DeadlinePollable.new(Time.instant + limit)
      spawn(name: "awsm-http-limit") do
        Pollable.wait([@end, deadline] of Pollable)
        next if @end.ready?
        Server::Log.warn { "component stopped: it took longer than #{limit}" } unless @spare.get
        # A component gives way at these only. Closes the host last, whose
        # resources a running component uses.
        @lock.write { @expired = true; @answer }.try { |answer| expire(answer) }
        @store.core.interrupt
        @host.stop
        @store.close
        finish
      end
    end
  end
end
