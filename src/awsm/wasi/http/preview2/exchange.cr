require "../message"

module Awsm::WASI::HTTP::Preview2
  # :nodoc:
  # A result that a guest waits for and takes once.
  abstract class Future(T)
    getter task : Task(T)
    @claimed = false

    def initialize(&work : -> T)
      @task = Task(T).new(&work)
    end

    # Whether the result was not taken before.
    def claim : Bool
      return false if @claimed
      @claimed = true
    end
  end

  # :nodoc:
  class FutureTrailers < Future(Fields?)
    def initialize(@body : Body)
      super() do
        buffer = Bytes.new(16_384)
        while body.read(buffer) > 0
        end
        body.trailers
      end
    end

    def close : Nil
      @body.close
    end
  end

  # :nodoc:
  class FutureResponse < Future(Response)
    # Drops the response, even if it is yet to come.
    def close : Nil
      return if @claimed
      task = @task
      spawn(name: "awsm-http-discard") do
        task.result.close
      rescue Error
        # There is no response.
      end
    end
  end

  # :nodoc:
  # Where a component puts its response.
  class ResponseOutparam
    @outcome : Response | Exception | Nil

    def initialize(@request : Request)
      @ready = Latch.new
    end

    delegate inform, to: @request

    # Only the first outcome counts.
    def set(outcome : Response | Exception) : Nil
      return if @ready.ready?
      @outcome = outcome
      @ready.open
    end

    # Waits for the response. Raises what the component reported instead.
    def wait : Response
      @ready.block
      case outcome = @outcome
      when Response  then outcome
      when Exception then raise outcome
      else                raise Error.new(:internal_error, "no response")
      end
    end

    def close : Nil
      set(Error.new(:internal_error, "the component set no response"))
    end
  end
end
