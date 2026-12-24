require "./types"
require "./resource_table"

# Shared WASI namespaces and common abstractions across Preview 1, 2, and 3.
#
# ```
# input = Awsm::WASI::IO::InputStream.new(STDIN)
# ```
module Awsm::WASI
  # WASI I/O streams interface.
  #
  # Provides input and output stream abstractions that wrap Crystal's `::IO` type
  # with WASI-specific error handling and semantics. These streams are fiber-aware
  # and automatically yield during blocking operations.
  #
  # Shared across WASI Preview 1 (`fd_read`/`fd_write`) and Preview 2 (`wasi:io/streams@0.2.0`).
  #
  # ## Blocking vs Non-Blocking
  #
  # - Regular `read`/`write` methods may return partial data
  # - `blocking_read`/`blocking_write` ensure all requested data is processed
  #
  # ## Usage
  #
  # ```
  # input = Awsm::WASI::IO::InputStream.new(STDIN)
  # output = Awsm::WASI::IO::OutputStream.new(STDOUT)
  #
  # # Read up to 1024 bytes
  # result = input.read(1024_u64)
  # if result.ok?
  #   data = result.unwrap
  # end
  #
  # # Write data
  # output.write("Hello, WASI!".to_slice)
  # output.flush
  # ```
  module IO
    # Input stream resource for reading data.
    #
    # Wraps a Crystal `::IO` object and provides WASI-compatible read operations
    # with `Result(Bytes, StreamError)` error handling. Maps to `wasi:io/streams@0.2.0`
    # `input-stream` semantics and Preview 1 standard input streams.
    #
    # ```
    # stream = Awsm::WASI::IO::InputStream.new(IO::Memory.new("hello"))
    # data = stream.read(5_u64).unwrap
    # ```
    class InputStream
      getter io : ::IO

      # Creates a new input stream wrapping the given Crystal `::IO` object.
      #
      # - `io`: Underlying readable `::IO` instance.
      #
      # ```
      # stream = Awsm::WASI::IO::InputStream.new(STDIN)
      # ```
      def initialize(@io : ::IO)
      end

      # Read up to `max_bytes` from the stream
      #
      # This method may return fewer bytes than requested if:
      # - End of stream is reached
      # - Fewer bytes are currently available (for non-blocking I/O)
      #
      # The operation automatically yields to other fibers during blocking I/O.
      #
      # ```
      # result = stream.read(1024_u64)
      # if result.ok?
      #   data = result.unwrap
      #   puts "Read #{data.size} bytes"
      # end
      # ```
      def read(max_bytes : UInt64) : Result(Bytes, StreamError)
        buffer = Bytes.new(max_bytes)
        begin
          bytes_read = @io.read(buffer)
          Result(Bytes, StreamError).ok(buffer[0, bytes_read])
        rescue ex : ::IO::Error
          Result(Bytes, StreamError).err(StreamError::LastOperationFailed)
        rescue ex
          Result(Bytes, StreamError).err(StreamError::LastOperationFailed)
        end
      end

      # Read exactly `length` bytes from the stream
      #
      # Unlike `read`, this method blocks until all requested bytes are read
      # or an error occurs. It will fail with `StreamError::Closed` if EOF
      # is reached before reading all bytes.
      #
      # The operation automatically yields to other fibers during blocking I/O.
      #
      # ```
      # # Read exactly 100 bytes
      # result = stream.blocking_read(100_u64)
      # if result.ok?
      #   data = result.unwrap
      #   data.size # => 100
      # end
      # ```
      def blocking_read(length : UInt64) : Result(Bytes, StreamError)
        buffer = Bytes.new(length)
        begin
          @io.read_fully(buffer)
          Result(Bytes, StreamError).ok(buffer)
        rescue ex : ::IO::EOFError
          Result(Bytes, StreamError).err(StreamError::Closed)
        rescue ex : ::IO::Error
          Result(Bytes, StreamError).err(StreamError::LastOperationFailed)
        rescue ex
          Result(Bytes, StreamError).err(StreamError::LastOperationFailed)
        end
      end

      # Skip up to `length` bytes in the stream
      #
      # Advances the stream position without reading the data into memory.
      # Returns the actual number of bytes skipped, which may be less than
      # requested if EOF is reached.
      #
      # ```
      # # Skip 1000 bytes
      # result = stream.skip(1000_u64)
      # if result.ok?
      #   skipped = result.unwrap
      #   puts "Skipped #{skipped} bytes"
      # end
      # ```
      def skip(length : UInt64) : Result(UInt64, StreamError)
        begin
          skipped = @io.skip(length.to_i64)
          if skipped
            Result(UInt64, StreamError).ok(skipped.to_u64)
          else
            Result(UInt64, StreamError).ok(0_u64)
          end
        rescue ex : ::IO::Error
          Result(UInt64, StreamError).err(StreamError::LastOperationFailed)
        rescue ex
          Result(UInt64, StreamError).err(StreamError::LastOperationFailed)
        end
      end

      # Close the underlying I/O stream
      #
      # After closing, further operations on this stream will fail.
      # It's safe to call `close` multiple times.
      #
      # ```
      # stream.close
      # ```
      def close
        @io.close unless @io.closed?
      end

      # Check if the stream has been closed
      #
      # ```
      # stream.closed? # => false
      # stream.close
      # stream.closed? # => true
      # ```
      def closed? : Bool
        @io.closed?
      end
    end

    # Output stream resource for writing data.
    #
    # Wraps a Crystal `::IO` object and provides WASI-compatible write operations
    # with `Result(UInt64, StreamError)` error handling. Maps to `wasi:io/streams@0.2.0`
    # `output-stream` semantics and Preview 1 standard output/error streams.
    #
    # ```
    # buf = IO::Memory.new
    # stream = Awsm::WASI::IO::OutputStream.new(buf)
    # stream.write("hello".to_slice)
    # ```
    class OutputStream
      getter io : ::IO

      # Creates a new output stream wrapping the given Crystal `::IO` object.
      #
      # - `io`: Underlying writable `::IO` instance.
      #
      # ```
      # stream = Awsm::WASI::IO::OutputStream.new(STDOUT)
      # ```
      def initialize(@io : ::IO)
      end

      # Write data to the stream
      #
      # Writes the provided bytes to the stream and returns the number
      # of bytes written. The operation automatically yields to other
      # fibers during blocking I/O.
      #
      # ```
      # data = "Hello, WASI!".to_slice
      # result = stream.write(data)
      # if result.ok?
      #   bytes_written = result.unwrap
      #   puts "Wrote #{bytes_written} bytes"
      # end
      # ```
      def write(data : Bytes) : Result(UInt64, StreamError)
        begin
          @io.write(data)
          Result(UInt64, StreamError).ok(data.size.to_u64)
        rescue ex : ::IO::Error
          Result(UInt64, StreamError).err(StreamError::LastOperationFailed)
        rescue ex
          Result(UInt64, StreamError).err(StreamError::LastOperationFailed)
        end
      end

      # Write all data to the stream, blocking until complete
      #
      # Unlike `write`, this method ensures all bytes are written and
      # also flushes the stream afterward. It blocks until the operation
      # completes or an error occurs.
      #
      # ```
      # data = "Hello, WASI!".to_slice
      # result = stream.blocking_write(data)
      # # All data is written and flushed
      # ```
      def blocking_write(data : Bytes) : Result(UInt64, StreamError)
        begin
          @io.write(data)
          @io.flush
          Result(UInt64, StreamError).ok(data.size.to_u64)
        rescue ex : ::IO::Error
          Result(UInt64, StreamError).err(StreamError::LastOperationFailed)
        rescue ex
          Result(UInt64, StreamError).err(StreamError::LastOperationFailed)
        end
      end

      # Flush any buffered data to the underlying I/O
      #
      # Ensures that all buffered data is written to the destination.
      # This is important for interactive output or when you want to
      # ensure data is persisted.
      #
      # ```
      # stream.write("data".to_slice)
      # stream.flush # Ensure data is actually written
      # ```
      def flush : Result(Nil, StreamError)
        begin
          @io.flush
          Result(Nil, StreamError).ok(nil)
        rescue ex : ::IO::Error
          Result(Nil, StreamError).err(StreamError::LastOperationFailed)
        rescue ex
          Result(Nil, StreamError).err(StreamError::LastOperationFailed)
        end
      end

      # Close the underlying I/O stream
      #
      # After closing, further operations on this stream will fail.
      # It's safe to call `close` multiple times.
      #
      # ```
      # stream.close
      # ```
      def close
        @io.close unless @io.closed?
      end

      # Check if the stream has been closed
      #
      # ```
      # stream.closed? # => false
      # stream.close
      # stream.closed? # => true
      # ```
      def closed? : Bool
        @io.closed?
      end
    end

    # Alias for OutputStream, used for error streams (typically stderr)
    #
    # ```
    # error_stream = WASI::IO::ErrorStream.new(STDERR)
    # ```
    alias ErrorStream = OutputStream
  end
end
