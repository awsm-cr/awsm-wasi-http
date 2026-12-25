require "http/headers"
require "./error"
require "./syntax"

module Awsm::WASI::HTTP
  # :nodoc:
  # Decodes content in the chunked transfer coding (RFC 9112, section 7.1).
  #
  # Unlike the reader of the standard library, it tells malformed content, for
  # which it raises `Error` or `FieldError`, from a connection that ends early, for which it
  # raises `IO::EOFError`.
  class ChunkedReader < ::IO
    # The longest line with a chunk's size or a trailer.
    private MAX_LINE = 16_384

    private MAX_TRAILERS = 65_536

    # What follows the content, once that was read.
    getter trailers = ::HTTP::Headers.new

    def initialize(@io : ::IO)
      @left = 0_u64
      @started = false
      @ended = false
    end

    def read(slice : Bytes) : Int32
      return 0 if slice.empty?
      start_chunk if @left == 0 && !@ended
      return 0 if @ended
      count = @io.read(slice[0, Math.min(slice.size.to_u64, @left).to_i32])
      raise ::IO::EOFError.new if count == 0
      @left -= count
      count
    end

    def write(slice : Bytes) : NoReturn
      raise ::IO::Error.new("cannot write to received content")
    end

    private def start_chunk : Nil
      malformed unless !@started || line.empty?
      @started = true
      size = line.partition(';')[0].rstrip(" \t")
      malformed if size.empty? || size.size > 16 || !size.each_char.all?(&.ascii_number?(16))
      @left = size.to_u64(16)
      return unless @left == 0
      read_trailers
      @ended = true
    end

    private def read_trailers : Nil
      total = 0
      until (text = line).empty?
        total += text.bytesize
        raise FieldError.new(:size_exceeded) if total > MAX_TRAILERS
        name, colon, value = text.partition(':')
        value = value.strip(" \t")
        malformed unless !colon.empty? && Syntax.token?(name) && Syntax.field_value?(value.to_slice)
        @trailers.add(name, value)
      end
    end

    private def line : String
      text = @io.gets('\n', MAX_LINE) || raise ::IO::EOFError.new
      unless text.ends_with?("\r\n")
        raise ::IO::EOFError.new if text.bytesize < MAX_LINE && !text.ends_with?('\n')
        malformed
      end
      text.rchop("\r\n")
    end

    private def malformed : NoReturn
      raise HTTP::Error.new(:protocol_error, "malformed chunked content")
    end
  end
end
