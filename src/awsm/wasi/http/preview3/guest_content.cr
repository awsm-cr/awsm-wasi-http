require "../bindings/shared"

module Awsm::WASI::HTTP::Preview3
  # :nodoc:
  # Content and trailers that a guest produces for a message.
  class GuestContent
    @result : Component::Values::Result?

    def initialize(@host : Host, @store : Component::Store, @contents : Component::StreamReader?, @trailers : Component::FutureReader)
      @trailers_read = Latch.new
    end

    # Moves everything to *body* in the background, as fast as that is read.
    # Takes nothing from the guest before somebody wants the content.
    def fill(body : Body) : Nil
      @host.transfer(@store) do
        move(body) if body.wait_for_reader
      rescue ex : Component::LockedDown
        body.fail(Error.new(:internal_error, "the component failed"))
        raise ex
      rescue Error
        # The body keeps the error for its reader.
      ensure
        @contents.try(&.close)
        @trailers.close
      end
    end

    private def move(body : Body) : Nil
      read_trailers
      contents = @contents
      while bytes = contents.try(&.read_bytes(Streams::CHUNK))
        return unless body.write(bytes)
      end
      contents.try(&.close)
      @trailers_read.block
      result = @result
      return body.fail(Error.new(:internal_error, "no trailers were provided")) unless result
      payload = result.payload
      return body.fail(Codec.to_error(payload.as(Value))) if result.error?
      body.finish(payload.as(Component::Values::Option).value.try { |fields| FIELDS.take(fields) })
    end

    # Guests may provide trailers and wait until they are taken before they end
    # the content.
    private def read_trailers : Nil
      @host.transfer(@store) do
        @result = @trailers.read.as(Component::Values::Result?)
      ensure
        @trailers_read.open
      end
    end
  end
end
