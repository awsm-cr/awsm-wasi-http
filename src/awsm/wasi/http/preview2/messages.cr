require "../bindings/body_streams"
require "../message"

module Awsm::WASI::HTTP::Preview2
  # A request or response whose body can be taken once.
  # :nodoc:
  class Message(T)
    getter content : T
    @body_taken = false

    def initialize(@content : T)
    end

    def take_body : Body?
      return nil if @body_taken
      @body_taken = true
      @content.body
    end

    # The message as it is sent: it is empty if nobody asked for the body.
    def sealed : T
      @content.body = Body.new(length: 0_u64).tap(&.finish) unless @body_taken
      @content
    end

    # The body belongs to whoever took it.
    def close : Nil
      @content.close unless @body_taken
    end
  end

  # Remembers whether the stream of a body, which is its child, still exists.
  # :nodoc:
  module StreamOwner
    @streamed = false
    @streaming = false

    private def start_streaming : Bool
      return false if @streamed
      @streamed = @streaming = true
    end

    private def check_finished : Nil
      raise ::Awsm::Error::Trap.new("the stream of the body must be dropped first") if @streaming
    end
  end

  # :nodoc:
  class IncomingBody
    include StreamOwner

    def initialize(@body : Body)
    end

    def stream : WASI::Preview2::InputStream?
      return nil unless start_streaming
      WASI::Preview2::InputStream.new(BodyInput.new(@body)) { @streaming = false }
    end

    # Skips the rest and waits for the trailers.
    def finish : FutureTrailers
      check_finished
      FutureTrailers.new(@body)
    end

    def close : Nil
      @body.close
    end
  end

  # :nodoc:
  class OutgoingBody
    include StreamOwner

    def initialize(@body : Body)
    end

    def stream : WASI::Preview2::OutputStream?
      return nil unless start_streaming
      output = Streams::OutputView.new(BodyOutput.new(@body)) { @streaming = false }
      WASI::Preview2::OutputStream.new(output)
    end

    # Raises `Error` if the body is shorter than announced.
    def finish(trailers : Fields?) : Nil
      check_finished
      @body.finish(trailers)
    end

    # A body that is dropped before it is finished counts as broken.
    def close : Nil
      @body.fail(Error.new(:internal_error, "the body was not finished"))
    end
  end
end
