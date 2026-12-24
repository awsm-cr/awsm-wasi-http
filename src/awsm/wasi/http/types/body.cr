require "atomic"
require "sync/rw_lock"
require "awsm-component-runtime"
require "awsm-wasi"
require "./fields"
require "./error_code"

module Awsm::Wasi::Http
  # Streaming or buffered HTTP incoming body (`wasi:http/types` `incoming-body`).
  #
  # Backed by either an `Awsm::Component::AsyncRuntime::AsyncStream(UInt8)`, a
  # `Bytes` slice, or a Crystal `::IO`, with optional trailing `Fields` exposed
  # via an `AsyncFuture(Fields?)` (`future-trailers`).
  #
  # Per the WASI HTTP specification, `#stream` and `#to_input_stream` may only be
  # acquired once; calling them a second time raises an error.
  #
  # ```
  # body = Awsm::Wasi::Http::IncomingBody.from_string("hello world")
  # String.new(body.read_all) # => "hello world"
  # ```
  class IncomingBody
    @stream : Awsm::Component::AsyncRuntime::AsyncStream(UInt8)
    @trailers_future : Awsm::Component::AsyncRuntime::AsyncFuture(Fields?)
    @stream_taken : Atomic(Bool)
    @finished : Atomic(Bool)

    # Creates a new `IncomingBody` backed by `stream` and an optional `trailers_future`.
    #
    # ```
    # s = Awsm::Component::AsyncRuntime::AsyncStream.from_bytes("hi".to_slice)
    # body = Awsm::Wasi::Http::IncomingBody.new(s)
    # String.new(body.read_all) # => "hi"
    # ```
    def initialize(
      @stream : Awsm::Component::AsyncRuntime::AsyncStream(UInt8),
      trailers_future : Awsm::Component::AsyncRuntime::AsyncFuture(Fields?)? = nil,
    )
      if trailers_future
        @trailers_future = trailers_future
      else
        fut = Awsm::Component::AsyncRuntime::AsyncFuture(Fields?).new
        fut.resolve(nil)
        @trailers_future = fut
      end
      @stream_taken = Atomic(Bool).new(false)
      @finished = Atomic(Bool).new(false)
    end

    # Creates an empty `IncomingBody` with no bytes and no trailers.
    #
    # ```
    # body = Awsm::Wasi::Http::IncomingBody.empty
    # body.read_all.empty? # => true
    # ```
    def self.empty : self
      from_bytes(Bytes.empty)
    end

    # Creates an `IncomingBody` backed by `bytes` and optional immutable `trailers`.
    #
    # ```
    # body = Awsm::Wasi::Http::IncomingBody.from_bytes(Bytes[1, 2, 3])
    # body.read_all # => Bytes[1, 2, 3]
    # ```
    def self.from_bytes(bytes : Bytes, trailers : Fields? = nil) : self
      fut = Awsm::Component::AsyncRuntime::AsyncFuture(Fields?).new
      trailers.try(&.freeze!)
      fut.resolve(trailers)
      new(Awsm::Component::AsyncRuntime::AsyncStream.from_bytes(bytes), fut)
    end

    # Creates an `IncomingBody` backed by a UTF-8 `String` and optional `trailers`.
    #
    # ```
    # body = Awsm::Wasi::Http::IncomingBody.from_string("payload")
    # String.new(body.read_all) # => "payload"
    # ```
    def self.from_string(str : String, trailers : Fields? = nil) : self
      from_bytes(str.to_slice.dup, trailers)
    end

    # Creates an `IncomingBody` by reading all bytes from `io` (or up to `max_bytes`).
    #
    # Raises `HttpError` (`ErrorCode::Kind::HttpRequestBodySize`) if `io` produces
    # more than `max_bytes`.
    #
    # ```
    # body = Awsm::Wasi::Http::IncomingBody.from_io(IO::Memory.new("streamed"))
    # String.new(body.read_all) # => "streamed"
    # ```
    def self.from_io(io : ::IO, trailers : Fields? = nil, max_bytes : UInt64? = nil) : self
      buf = IO::Memory.new
      chunk = Bytes.new(8192)
      total = 0_u64
      while (n = io.read(chunk)) > 0
        total += n.to_u64
        if limit = max_bytes
          if total > limit
            raise HttpError.new(ErrorCode.http_request_body_size(total))
          end
        end
        buf.write(chunk[0, n])
      end
      from_bytes(buf.to_slice, trailers)
    end

    # Returns `true` if the underlying stream has already been acquired via `#stream`
    # or `#to_input_stream`.
    #
    # ```
    # body = Awsm::Wasi::Http::IncomingBody.from_string("ok")
    # body.stream_taken? # => false
    # body.stream
    # body.stream_taken? # => true
    # ```
    def stream_taken? : Bool
      @stream_taken.get
    end

    # Returns `true` if `#finish` has been called on this body.
    #
    # ```
    # body = Awsm::Wasi::Http::IncomingBody.empty
    # body.finished? # => false
    # body.finish
    # body.finished? # => true
    # ```
    def finished? : Bool
      @finished.get
    end

    # Acquires the underlying WASI 0.3 `AsyncStream(UInt8)` for reading body bytes.
    #
    # May only be called once per `IncomingBody`; subsequent calls raise.
    #
    # ```
    # body = Awsm::Wasi::Http::IncomingBody.from_string("abc")
    # s = body.stream
    # String.new(s.collect_bytes) # => "abc"
    # ```
    def stream : Awsm::Component::AsyncRuntime::AsyncStream(UInt8)
      old, swapped = @stream_taken.compare_and_set(false, true)
      raise "IncomingBody stream has already been taken" unless swapped
      @stream
    end

    # Acquires a WASI 0.2 `Awsm::WASI::IO::InputStream` reading from this body.
    #
    # May only be called once per `IncomingBody`; subsequent calls raise.
    #
    # ```
    # body = Awsm::Wasi::Http::IncomingBody.from_string("hello")
    # input = body.to_input_stream
    # String.new(input.read(5_u64).unwrap) # => "hello"
    # ```
    def to_input_stream : Awsm::WASI::IO::InputStream
      s = stream
      Awsm::WASI::IO::InputStream.new(IO::Memory.new(s.collect_bytes))
    end

    # Reads and collects all bytes from this body, optionally enforcing `max_bytes`.
    #
    # Raises `HttpError` (`ErrorCode::Kind::HttpResponseBodySize`) if the body
    # exceeds `max_bytes`.
    #
    # ```
    # body = Awsm::Wasi::Http::IncomingBody.from_string("data")
    # String.new(body.read_all) # => "data"
    # ```
    def read_all(max_bytes : UInt64? = nil) : Bytes
      s = stream
      if limit = max_bytes
        io = IO::Memory.new
        total = 0_u64
        loop do
          batch = s.read_batch(4096)
          break if batch.empty?
          total += batch.size.to_u64
          if total > limit
            s.close_readable
            raise HttpError.new(ErrorCode.http_response_body_size(total))
          end
          batch.each { |b| io.write_byte(b) }
        end
        io.to_slice
      else
        s.collect_bytes
      end
    end

    # Finalizes the `IncomingBody` and returns the `AsyncFuture(Fields?)` for
    # optional trailing HTTP headers (`wasi:http/types` `incoming-body.finish`).
    #
    # ```
    # trailers = Awsm::Wasi::Http::Fields.new
    # trailers.append_string("x-checksum", "sha256=abc")
    # body = Awsm::Wasi::Http::IncomingBody.from_string("ok", trailers: trailers)
    # body.finish.await.not_nil!.get_strings("x-checksum") # => ["sha256=abc"]
    # ```
    def finish : Awsm::Component::AsyncRuntime::AsyncFuture(Fields?)
      @finished.set(true)
      @trailers_future
    end

    # Convenience helper that awaits and returns the optional trailing `Fields`.
    #
    # ```
    # body = Awsm::Wasi::Http::IncomingBody.empty
    # body.trailers # => nil
    # ```
    def trailers : Fields?
      finish.await
    end
  end

  # Streaming or buffered HTTP outgoing body (`wasi:http/types` `outgoing-body`).
  #
  # Allows producers to write chunks either directly via `#write`, via a WASI 0.2
  # `Awsm::WASI::IO::OutputStream` (`#to_output_stream`), or via a WASI 0.3
  # `AsyncStream(UInt8)` (`#stream`), then seal the body with optional trailing
  # `Fields` via `#finish`.
  #
  # Thread-safe via `Sync::RWLock` and `Atomic(Bool)`.
  #
  # ```
  # body = Awsm::Wasi::Http::OutgoingBody.new
  # body.write("hello ")
  # body.write("world")
  # body.finish
  # String.new(body.bytes) # => "hello world"
  # ```
  class OutgoingBody
    @buffer : IO::Memory
    @lock : Sync::RWLock
    @finished : Atomic(Bool)
    @stream_taken : Atomic(Bool)
    @async_stream : Awsm::Component::AsyncRuntime::AsyncStream(UInt8)?
    @trailers : Fields?
    @max_bytes : UInt64?

    # Returns the optional maximum body size limit in bytes.
    getter max_bytes : UInt64?

    # Creates a new `OutgoingBody` with an optional `max_bytes` limit.
    #
    # ```
    # body = Awsm::Wasi::Http::OutgoingBody.new(max_bytes: 1024_u64)
    # body.finished? # => false
    # ```
    def initialize(@max_bytes : UInt64? = nil)
      @buffer = IO::Memory.new
      @lock = Sync::RWLock.new
      @finished = Atomic(Bool).new(false)
      @stream_taken = Atomic(Bool).new(false)
      @async_stream = nil
      @trailers = nil
    end

    # Returns `true` if `#finish` has been called on this body.
    #
    # ```
    # body = Awsm::Wasi::Http::OutgoingBody.new
    # body.finish
    # body.finished? # => true
    # ```
    def finished? : Bool
      @finished.get
    end

    # Returns `true` if a stream handle has already been acquired via `#stream` or
    # `#to_output_stream`.
    #
    # ```
    # body = Awsm::Wasi::Http::OutgoingBody.new
    # body.stream_taken? # => false
    # ```
    def stream_taken? : Bool
      @stream_taken.get
    end

    # Appends raw `data` bytes to this outgoing body.
    #
    # Raises `HttpError` if the body is already finished or if writing `data` would
    # exceed `max_bytes`.
    #
    # ```
    # body = Awsm::Wasi::Http::OutgoingBody.new
    # body.write(Bytes[65, 66, 67])
    # String.new(body.bytes) # => "ABC"
    # ```
    def write(data : Bytes) : Nil
      raise "Cannot write to finished OutgoingBody" if @finished.get
      @lock.write do
        new_size = @buffer.size.to_u64 + data.size.to_u64
        if limit = @max_bytes
          if new_size > limit
            raise HttpError.new(ErrorCode.http_request_body_size(new_size))
          end
        end
        @buffer.write(data)
      end
    end

    # Appends a UTF-8 `String` to this outgoing body.
    #
    # ```
    # body = Awsm::Wasi::Http::OutgoingBody.new
    # body.write("hello")
    # String.new(body.bytes) # => "hello"
    # ```
    def write(str : String) : Nil
      write(str.to_slice)
    end

    # Acquires a WASI 0.2 `Awsm::WASI::IO::OutputStream` writing directly to this body.
    #
    # May only be called once per `OutgoingBody`; subsequent calls raise.
    #
    # ```
    # body = Awsm::Wasi::Http::OutgoingBody.new
    # out = body.to_output_stream
    # out.write("streamed".to_slice)
    # body.finish
    # String.new(body.bytes) # => "streamed"
    # ```
    def to_output_stream : Awsm::WASI::IO::OutputStream
      _, swapped = @stream_taken.compare_and_set(false, true)
      raise "OutgoingBody stream has already been taken" unless swapped
      Awsm::WASI::IO::OutputStream.new(@buffer)
    end

    # Acquires a WASI 0.3 `AsyncStream(UInt8)` for asynchronous streaming writes.
    #
    # May only be called once per `OutgoingBody`; subsequent calls raise.
    # Any bytes written to the returned stream are drained into this body when
    # `#finish` or `#bytes` is called.
    #
    # ```
    # body = Awsm::Wasi::Http::OutgoingBody.new
    # stream = body.stream
    # spawn do
    #   stream.write_batch("async".to_slice)
    #   stream.close_writable
    # end
    # body.finish
    # String.new(body.bytes) # => "async"
    # ```
    def stream(capacity : Int32 = 4096) : Awsm::Component::AsyncRuntime::AsyncStream(UInt8)
      _, swapped = @stream_taken.compare_and_set(false, true)
      raise "OutgoingBody stream has already been taken" unless swapped
      s = Awsm::Component::AsyncRuntime::AsyncStream(UInt8).new(capacity)
      @lock.write { @async_stream = s }
      s
    end

    # Finalizes the outgoing body with optional trailing `Fields` (`wasi:http/types`
    # `outgoing-body.finish`).
    #
    # Drains any pending bytes from an acquired WASI 0.3 `AsyncStream` and freezes
    # the provided `trailers`. Raises if already finished.
    #
    # ```
    # body = Awsm::Wasi::Http::OutgoingBody.new
    # body.write("payload")
    # trailers = Awsm::Wasi::Http::Fields.new
    # trailers.append_string("x-done", "1")
    # body.finish(trailers)
    # body.trailers.not_nil!.get_strings("x-done") # => ["1"]
    # ```
    def finish(trailers : Fields? = nil) : Nil
      _, swapped = @finished.compare_and_set(false, true)
      raise "OutgoingBody has already been finished" unless swapped
      drain_async_stream!
      @lock.write do
        trailers.try(&.freeze!)
        @trailers = trailers
      end
    end

    # Returns all bytes written to this body.
    #
    # If an `AsyncStream` was acquired, drains any remaining buffered bytes first.
    #
    # ```
    # body = Awsm::Wasi::Http::OutgoingBody.new
    # body.write("ok")
    # String.new(body.bytes) # => "ok"
    # ```
    def bytes : Bytes
      drain_async_stream!
      @lock.read do
        @buffer.to_slice.dup
      end
    end

    # Returns the current byte length of buffered data in this body.
    #
    # ```
    # body = Awsm::Wasi::Http::OutgoingBody.new
    # body.write("1234")
    # body.size # => 4
    # ```
    def size : Int32
      @lock.read { @buffer.size }
    end

    # Returns the optional trailing `Fields` supplied to `#finish`, or `nil`.
    #
    # ```
    # body = Awsm::Wasi::Http::OutgoingBody.new
    # body.finish
    # body.trailers # => nil
    # ```
    def trailers : Fields?
      @lock.read { @trailers }
    end

    private def drain_async_stream! : Nil
      s = @lock.read { @async_stream }
      return unless s
      collected = s.collect_bytes
      return if collected.empty?
      @lock.write do
        new_size = @buffer.size.to_u64 + collected.size.to_u64
        if limit = @max_bytes
          if new_size > limit
            raise HttpError.new(ErrorCode.http_request_body_size(new_size))
          end
        end
        @buffer.write(collected)
      end
    end
  end
end
