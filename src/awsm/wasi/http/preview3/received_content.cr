require "../bindings/body_streams"
require "../bindings/shared"

module Awsm::WASI::HTTP::Preview3
  # :nodoc:
  # A body that the host hands to a guest.
  #
  # A guest that passes it on, as proxies do, gives it back to the host, which
  # then uses the body itself rather than copies through the guest's stream.
  # Otherwise a guest could pile up any number of copies.
  class ReceivedContent < Component::StreamOrigin
    # Content dropped after the guest stopped reading, in order to get to the
    # trailers.
    private MAX_SKIPPED = Body::CAPACITY

    private enum Owner
      Guest
      # The guest gave it back.
      Host
      # It was used up.
      Nobody
    end

    protected getter body : Body

    def initialize(@body : Body)
      @owner = Atomic(Owner).new(Owner::Guest)
      @ended = false
    end

    # The body behind a stream and a future that `#supply` made, without what the
    # guest already read. Returns nil if they are others, or if the length that
    # *headers* declare has to be checked.
    def self.reclaim(contents : Component::StreamReader, trailers : Component::FutureReader, headers : Fields) : Body?
      source = contents.origin.as?(ReceivedContent)
      return nil unless source && source.same?(trailers.origin) && !headers.has?("content-length")
      source.reclaim.tap do |body|
        next unless body
        contents.close
        trailers.close
      end
    end

    # Returns a tuple of a stream with the content and a future with the trailers.
    # The body is closed after use.
    def supply(host : Host, store : Component::Store) : Value
      writer, content = store.stream(Types::U8)
      outcome, trailers = store.future(TRAILERS)
      writer.origin = outcome.origin = self
      abandoned = Latch.new
      writer.on_reader_gone { abandoned.open }
      host.transfer(store) do
        result = deliver(host, writer, abandoned)
        # The guest may rely on this order.
        writer.close
        outcome.write(result) if result
      ensure
        writer.close
        outcome.close
        @owner.compare_and_set(Owner::Guest, Owner::Nobody)[1] ? @body.close : @body.release
      end
      V.tuple(content, trailers)
    end

    # Takes the body from the guest. It can be read once the transfer to the guest
    # knows how much arrived there.
    protected def reclaim : Body?
      @body.hold
      return @body if @owner.compare_and_set(Owner::Guest, Owner::Host)[1]
      @body.release
      nil
    end

    # Returns the trailers, or nil if the host has the body again.
    private def deliver(host : Host, writer : Component::StreamWriter, abandoned : Latch) : Value?
      Transfers.supply(writer, BodyInput.new(@body), abandoned) { move(writer) }
      return nil if @owner.get.host?
      skip
      V.ok(V.option(@body.trailers.try { |fields| FIELDS.own(host, fields.freeze) }))
    rescue ex : Error
      V.error(Codec.error(ex))
    end

    # Returns whether there may be more to move.
    private def move(writer : Component::StreamWriter) : Bool
      chunk = @body.peek || return true
      return !(@ended = true) if chunk.empty?
      count = writer.write_some(chunk) || return false
      @body.skip(count)
      true
    end

    private def skip : Nil
      buffer = Bytes.new(Streams::CHUNK)
      skipped = 0
      until @ended
        count = @body.read(buffer)
        @ended = count == 0
        skipped += count
        raise Error.new(:response_incomplete) if skipped > MAX_SKIPPED
      end
    end
  end
end
