module Awsm::WASI::HTTP
  # :nodoc:
  # A socket whose reads and writes give up in time: each after *idle*, and
  # reads no later than *deadline* while it is set. With a *minimum_rate*, those
  # in one direction may wait for *idle* altogether, and every byte earns some of
  # that back.
  class DeadlineIO < ::IO
    include ::IO::Buffered

    property deadline : Time::Instant?
    property idle : Time::Span

    # Bytes that are written at once. Writing more could wait many times.
    private PIECE = 16_384

    # The time that the peer may still keep one direction waiting.
    private class Patience
      @waited = Time::Span.zero

      def initialize(@minimum_rate : Int32?)
      end

      # Yields how long to wait at most, which is *longest* unless the peer was
      # slow before. The block returns how much was moved.
      def spend(longest : Time::Span, & : Time::Span -> Int32) : Int32
        rate = @minimum_rate || return yield longest
        raise ::IO::TimeoutError.new("the peer is too slow") unless @waited < longest
        started = Time.instant
        count = yield longest - @waited
        @waited = Math.max(Time::Span.zero, @waited + (Time.instant - started) - (count / rate).seconds)
        count
      end
    end

    # *minimum_rate* is in bytes per second.
    def initialize(@socket : VSock::TCP::Socket, @idle : Time::Span, minimum_rate : Int32? = nil)
      @reading = Patience.new(minimum_rate)
      @writing = Patience.new(minimum_rate)
      # The socket has a buffer for that.
      self.sync = true
    end

    def unbuffered_read(slice : Bytes) : Int32
      @reading.spend(@idle) do |longest|
        @socket.read_timeout = remaining(longest)
        @socket.read(slice)
      end
    end

    def unbuffered_write(slice : Bytes) : Nil
      until slice.empty?
        piece = slice[0, Math.min(slice.size, PIECE)]
        @writing.spend(@idle) do |longest|
          @socket.write_timeout = longest
          @socket.write(piece)
          piece.size
        end
        slice += piece.size
      end
    end

    def unbuffered_flush : Nil
      @writing.spend(@idle) do |longest|
        @socket.write_timeout = longest
        @socket.flush
        0
      end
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

    private def remaining(longest : Time::Span) : Time::Span
      deadline = @deadline || return longest
      left = deadline - Time.instant
      raise ::IO::TimeoutError.new("deadline reached") unless left.positive?
      Math.min(left, longest)
    end
  end
end
