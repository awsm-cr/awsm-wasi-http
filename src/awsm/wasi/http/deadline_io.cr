module Awsm::WASI::HTTP
  # :nodoc:
  # A socket whose reads and writes give up in time: each after *idle*, and
  # reads no later than *deadline* while it is set.
  class DeadlineIO < ::IO
    include ::IO::Buffered

    property deadline : Time::Instant?
    property idle : Time::Span

    def initialize(@socket : VSock::TCP::Socket, @idle : Time::Span)
      @socket.write_timeout = @idle
      # The socket has a buffer for that.
      self.sync = true
    end

    def unbuffered_read(slice : Bytes) : Int32
      @socket.read_timeout = remaining
      @socket.read(slice)
    end

    def unbuffered_write(slice : Bytes) : Nil
      @socket.write(slice)
    end

    def unbuffered_flush : Nil
      @socket.flush
    end

    def unbuffered_rewind : Nil
      @socket.rewind
    end

    def unbuffered_close : Nil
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
