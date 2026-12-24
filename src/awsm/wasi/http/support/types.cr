# Common types shared across WASI Preview 1, Preview 2, and Preview 3.
#
# Provides `StreamError` and the generic `Result(T, E)` type used by host
# implementations of `wasi:io/streams@0.2.0` and WASI 0.3 async interfaces.
#
# ```
# res = Awsm::WASI::Result(Int32, Awsm::WASI::StreamError).ok(42)
# res.unwrap # => 42
# ```
module Awsm::WASI
  # Stream error enumeration for `wasi:io/streams@0.2.0` and Preview 1 streams.
  #
  # Represents errors that can occur during I/O stream operations:
  # - `LastOperationFailed`: The last I/O operation failed (e.g., network error, disk full)
  # - `Closed`: The stream has been closed and cannot be used
  #
  # ```
  # err = Awsm::WASI::StreamError::Closed
  # err.closed? # => true
  # ```
  enum StreamError
    LastOperationFailed
    Closed
  end

  # Result type for fallible WASI operations.
  #
  # Represents either a success (`ok`) containing `T` or a failure (`err`)
  # containing `E`, mirroring the WIT `result<T, E>` type across WASI 0.2 and 0.3.
  #
  # ```
  # result = Awsm::WASI::Result(Int32, String).ok(42)
  # result.map { |x| x * 2 }.unwrap # => 84
  # ```
  struct Result(T, E)
    @tag : Symbol
    @ok_value : T?
    @err_value : E?

    private def initialize(@tag : Symbol, @ok_value : T?, @err_value : E?)
    end

    # Create a successful result containing a value
    #
    # ```
    # result = WASI::Result(Int32, String).ok(42)
    # result.ok? # => true
    # ```
    def self.ok(value : T)
      new(:ok, value, nil)
    end

    # Create an error result containing an error value
    #
    # ```
    # result = WASI::Result(Int32, String).err("failed")
    # result.err? # => true
    # ```
    def self.err(error : E)
      new(:err, nil, error)
    end

    # Check if the result is successful
    #
    # ```
    # WASI::Result(Int32, String).ok(42).ok? # => true
    # ```
    def ok?
      @tag == :ok
    end

    # Check if the result is an error
    #
    # ```
    # WASI::Result(Int32, String).err("fail").err? # => true
    # ```
    def err?
      @tag == :err
    end

    # Extract the success value, raising if the result is an error
    #
    # ```
    # WASI::Result(Int32, String).ok(42).unwrap      # => 42
    # WASI::Result(Int32, String).err("fail").unwrap # raises
    # ```
    def unwrap : T
      raise "Called unwrap on an error result" if err?
      @ok_value.not_nil!
    end

    # Extract the error value, raising if the result is successful
    #
    # ```
    # WASI::Result(Int32, String).err("fail").unwrap_err # => "fail"
    # WASI::Result(Int32, String).ok(42).unwrap_err      # raises
    # ```
    def unwrap_err : E
      raise "Called unwrap_err on an ok result" if ok?
      @err_value.not_nil!
    end

    # Transform the success value using a block
    #
    # If the result is an error, returns the error unchanged.
    #
    # ```
    # WASI::Result(Int32, String).ok(21).map { |x| x * 2 }      # => Result.ok(42)
    # WASI::Result(Int32, String).err("fail").map { |x| x * 2 } # => Result.err("fail")
    # ```
    def map(&block : T -> U) : Result(U, E) forall U
      if ok?
        Result(U, E).ok(yield unwrap)
      else
        Result(U, E).err(unwrap_err)
      end
    end

    # Transform the error value using a block
    #
    # If the result is successful, returns the value unchanged.
    #
    # ```
    # WASI::Result(Int32, String).err("fail").map_err { |e| e.upcase } # => Result.err("FAIL")
    # WASI::Result(Int32, String).ok(42).map_err { |e| e.upcase }      # => Result.ok(42)
    # ```
    def map_err(&block : E -> F) : Result(T, F) forall F
      if ok?
        Result(T, F).ok(unwrap)
      else
        Result(T, F).err(yield unwrap_err)
      end
    end
  end
end
