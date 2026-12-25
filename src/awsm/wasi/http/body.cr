require "sync/rw_lock"
require "awsm-wasi"
require "./error"
require "./fields"

module Awsm::WASI::HTTP
  # The content of a message on its way from a producer to a consumer.
  #
  # Holds at most `CAPACITY` bytes: a producer waits for the consumer. Both sides
  # may use it from any fiber.
  class Body
    CAPACITY = 65_536

    # Notified on every change.
    getter signal : Signal = Signal.new

    @length : UInt64?
    @limit : UInt64?

    # *too_long* and *too_short* are reported when the producer writes more than
    # *length* or *limit*, or less than *length*.
    def initialize(@length : UInt64? = nil, @limit : UInt64? = nil,
                   @too_long : ErrorKind = :request_body_size, @too_short : ErrorKind = :request_body_size)
      @lock = Sync::RWLock.new
      @chunks = Deque(Bytes).new
      @buffered = 0
      @written = 0_u64
      @consumed = 0_u64
      @holds = 0
      @finished = false
      @closed = false
      @overrun = false
      @awaited = Atomic(Bool).new(false)
      @error = nil.as(Error?)
      @trailers = nil.as(Fields?)
      @on_close = nil.as((-> Nil)?)
    end

    # The exact size of what is left to read, if it is known in advance.
    def length : UInt64?
      signal.wait_until { @lock.read { @holds == 0 } } unless @length.nil?
      @lock.read { @length.try { |length| length - @consumed } }
    end

    # Fails writes that make the body longer than *limit*, also if more was
    # allowed so far.
    def restrict(limit : UInt64) : Nil
      @lock.write { @limit = Math.min(limit, @limit || limit) }
    end

    # A finished body holding *content*.
    def self.of(content : String | Bytes) : Body
      bytes = content.to_slice
      body = new(length: bytes.size.to_u64)
      body.fill(bytes)
      body.finish
      body
    end

    # Bytes that can be written without waiting; 0 once writing is pointless.
    def room : Int32
      @lock.read { writable? ? CAPACITY - @buffered : 0 }
    end

    # Whether a write would return without waiting.
    def write_ready? : Bool
      @lock.read { !writable? || @buffered < CAPACITY }
    end

    # Writes everything, waiting for the consumer as needed. Returns false if
    # the consumer is gone. Raises `Error` if the body failed or grows too long;
    # nothing of the write that is too much gets through.
    def write(bytes : Bytes) : Bool
      until bytes.empty?
        signal.wait_until { write_ready? }
        written = try_write(bytes) || return false
        bytes += written
      end
      true
    end

    # Writes what fits and returns its size, or nil if the consumer is gone.
    def try_write(bytes : Bytes) : Int32?
      count = @lock.write do
        @error.try { |error| raise error }
        return nil if @closed
        raise Error.new(:internal_error, "body was already finished") if @finished
        check_size(bytes)
        accepted = Math.min(bytes.size, CAPACITY - @buffered)
        push(bytes[0, accepted])
        accepted
      end
      signal.notify
      count
    rescue ex : Error
      fail(ex)
      raise ex
    end

    # Marks the end. Raises `Error` if the body is shorter than announced, which
    # makes it fail, or longer.
    def finish(trailers : Fields? = nil) : Nil
      @lock.write do
        @error.try { |error| raise error } if @overrun
        return if @finished || @closed || @error
        if (length = @length) && @written < length
          @error = Error.new(@too_short, size: @written)
        else
          @trailers = trailers
          @finished = true
        end
      end
      signal.notify
      @error.try { |error| raise error }
    end

    # Ends the body with an error for the consumer.
    def fail(error : Error) : Nil
      @lock.write { @error ||= error unless @finished || @closed }
      signal.notify
    end

    # Waits until the consumer asks for content, so that it need not be produced
    # before. Returns false if the consumer is gone.
    def wait_for_reader : Bool
      signal.wait_until { @awaited.get || @lock.read { @closed } }
      !@lock.read { @closed }
    end

    # Whether a read would return without waiting.
    def read_ready? : Bool
      expect_content
      @lock.read { @holds == 0 && (@buffered > 0 || @finished || @closed || !@error.nil?) }
    end

    # Reads at least one byte, waiting for it. Returns 0 at the end.
    # Raises `Error` if the body failed.
    def read(slice : Bytes) : Int32
      signal.wait_until { read_ready? }
      try_read(slice) || 0
    end

    # Like `#read`, but returns nil instead of waiting.
    def try_read(slice : Bytes) : Int32?
      chunk = peek || return nil
      count = Math.min(slice.size, chunk.size)
      slice.copy_from(chunk[0, count])
      skip(count)
      count
    end

    # Some of what `#read` returns next, without waiting for it: nothing at the
    # end, and nil if it is not there yet. Raises `Error` if the body failed.
    def peek : Bytes?
      expect_content
      @lock.read do
        next nil if @holds > 0
        chunk = @chunks.first?
        next chunk if chunk
        @error.try { |error| raise error }
        @finished || @closed ? Bytes.empty : nil
      end
    end

    # Takes *count* bytes of what `#peek` returned.
    def skip(count : Int32) : Nil
      return if count == 0
      @lock.write do
        # The body may have been closed since.
        chunk = @chunks.first? || next
        count == chunk.size ? @chunks.shift : (@chunks[0] = chunk + count)
        @buffered -= count
        @consumed += count
      end
      signal.notify
    end

    # :nodoc:
    # Makes readers wait until `#release`, because somebody else still has to
    # `#skip` what they must not get.
    def hold : Nil
      @lock.write { @holds += 1 }
    end

    # :nodoc:
    def release : Nil
      @lock.write { @holds -= 1 }
      signal.notify
    end

    # Reads everything that is left.
    def read_all : Bytes
      content = ::IO::Memory.new
      buffer = Bytes.new(CAPACITY)
      while (count = read(buffer)) > 0
        content.write(buffer[0, count])
      end
      content.to_slice
    end

    # Whether the producer succeeded and everything was read.
    def ended? : Bool
      @lock.read { @finished && @buffered == 0 }
    end

    # Waits for the producer to end and returns its trailers.
    # Raises `Error` if the body failed.
    def trailers : Fields?
      expect_content
      signal.wait_until { @lock.read { @finished || @closed || !@error.nil? } }
      @error.try { |error| raise error }
      @trailers
    end

    # Drops the rest: the consumer is not interested any more.
    def close : Nil
      on_close = @lock.write do
        return if @closed
        @closed = true
        @chunks.clear
        @buffered = 0
        @on_close
      end
      signal.notify
      on_close.try(&.call)
    end

    # :nodoc:
    # Called when the consumer closes the body.
    def on_close(&block : ->) : Nil
      closed = @lock.write do
        @on_close = block
        @closed
      end
      block.call if closed
    end

    protected def fill(bytes : Bytes) : Nil
      push(bytes)
    end

    private def expect_content : Nil
      signal.notify unless @awaited.swap(true)
    end

    private def writable? : Bool
      !@finished && !@closed && @error.nil?
    end

    # Fails if the whole write goes too far, also if only a part of it fits now.
    private def check_size(bytes : Bytes) : Nil
      total = @written + bytes.size
      return if {@length, @limit}.none? { |maximum| maximum && total > maximum }
      @overrun = true
      raise Error.new(@too_long, size: total)
    end

    private def push(bytes : Bytes) : Nil
      return if bytes.empty?
      @written += bytes.size
      @chunks << bytes.dup
      @buffered += bytes.size
    end
  end
end
