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

    # The exact size, if it is known in advance.
    getter length : UInt64?

    # *too_long* and *too_short* are reported when the producer writes more than
    # *length* or *limit*, or less than *length*.
    def initialize(@length : UInt64? = nil, @limit : UInt64? = nil,
                   @too_long : ErrorKind = :request_body_size, @too_short : ErrorKind = :request_body_size)
      @lock = Sync::RWLock.new
      @chunks = Deque(Bytes).new
      @buffered = 0
      @written = 0_u64
      @finished = false
      @closed = false
      @error = nil.as(Error?)
      @trailers = nil.as(Fields?)
      @on_close = nil.as((-> Nil)?)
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
    # the consumer is gone. Raises `Error` if the body failed or grows too long.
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

    # Marks the end. Fails the body and raises `Error` if it is shorter than
    # announced.
    def finish(trailers : Fields? = nil) : Nil
      @lock.write do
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

    # Whether a read would return without waiting.
    def read_ready? : Bool
      @lock.read { @buffered > 0 || @finished || @closed || !@error.nil? }
    end

    # Reads at least one byte, waiting for it. Returns 0 at the end.
    # Raises `Error` if the body failed.
    def read(slice : Bytes) : Int32
      signal.wait_until { read_ready? }
      try_read(slice) || 0
    end

    # Like `#read`, but returns nil instead of waiting.
    def try_read(slice : Bytes) : Int32?
      count = @lock.write do
        chunk = @chunks.first?
        unless chunk
          @error.try { |error| raise error }
          return @finished || @closed ? 0 : nil
        end
        taken = Math.min(slice.size, chunk.size)
        slice.copy_from(chunk[0, taken])
        taken == chunk.size ? @chunks.shift : (@chunks[0] = chunk + taken)
        @buffered -= taken
        taken
      end
      signal.notify
      count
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

    private def writable? : Bool
      !@finished && !@closed && @error.nil?
    end

    private def push(bytes : Bytes) : Nil
      return if bytes.empty?
      total = @written + bytes.size
      if {@length, @limit}.any? { |maximum| maximum && total > maximum }
        raise Error.new(@too_long, size: total)
      end
      @written = total
      @chunks << bytes.dup
      @buffered += bytes.size
    end
  end
end
