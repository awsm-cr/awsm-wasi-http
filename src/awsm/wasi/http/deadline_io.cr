module Awsm::WASI::HTTP
  # A socket whose reads and writes give up in time: each after *idle*, and
  # reads no later than *deadline* while it is set.
  # :nodoc:
  class DeadlineIO < ::IO
    property deadline : Time::Instant?
    property idle : Time::Span

    def initialize(@socket : VSock::TCP::Socket, @idle : Time::Span)
      @socket.write_timeout = @idle
    end

    def read(slice : Bytes) : Int32
      @socket.read_timeout = remaining
      @socket.read(slice)
    end

    def write(slice : Bytes) : Nil
      @socket.write(slice)
    end

    def flush : Nil
      @socket.flush
    end

    def close : Nil
      @socket.close
    end

    def closed? : Bool
      @socket.closed?
    end

    private def remaining : Time::Span
      deadline = @deadline || return @idle
      left = deadline - Time.instant
      raise ::IO::TimeoutError.new("deadline reached") unless left.positive?
      left
    end
  end
end
