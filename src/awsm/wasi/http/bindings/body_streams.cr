require "../body"

module Awsm::WASI::HTTP
  # :nodoc:
  # Reads a body as a stream. The failure of the body is the cause of the
  # `SystemError` that reading raises.
  class BodyInput < Streams::Input
    def initialize(@body : Body)
    end

    def ready? : Bool
      @body.read_ready?
    end

    def signal : Signal?
      @body.signal
    end

    def try_read(slice : Bytes) : Int32?
      @body.try_read(slice)
    rescue ex : Error
      raise SystemError.new(ErrorCode::Io, ex.message || "body failed", ex)
    end

    # What follows the content is up to the owner of the body.
    def close : Nil
    end
  end

  # :nodoc:
  # Writes a body as a stream.
  class BodyOutput < Streams::Output
    def initialize(@body : Body)
    end

    def ready? : Bool
      @body.write_ready?
    end

    def signal : Signal?
      @body.signal
    end

    def room : UInt64
      room = @body.room
      # Nobody reads the rest, or the body is broken already.
      raise SystemError.new(ErrorCode::Pipe) if room == 0 && @body.write_ready?
      room.to_u64
    end

    def write(bytes : Bytes) : Nil
      @body.write(bytes)
    rescue ex : Error
      raise SystemError.new(ErrorCode::Io, ex.message || "body failed", ex)
    end

    # Bytes are on their way as soon as they are in the body.
    def flush : Nil
    end

    # The end of the stream is not yet the end of the body.
    def close : Nil
    end
  end
end
