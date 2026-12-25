require "http/client/response"
require "http/request"
require "http/content"
require "./chunked_reader"
require "./message"

module Awsm::WASI::HTTP
  # :nodoc:
  # HTTP/1.1 messages on a connection.
  module Wire
    extend self

    # Interim responses tolerated before the final one.
    MAX_INTERIM = 8

    # What responses start with.
    private VERSION = "HTTP/1."

    def write_request_head(io : ::IO, request : Request, authority : String) : Nil
      path = request.path_with_query || "/"
      path = "/#{path}" if path.starts_with?('?')
      io << request.method << ' ' << path << " HTTP/1.1\r\nHost: " << authority << "\r\nConnection: close\r\n"
      write_fields(io, request.headers)
      if request.body.length.nil?
        io << "Transfer-Encoding: chunked\r\n"
      elsif !request.headers.has?("content-length") && (request.body.length != 0 || request.method.in?("POST", "PUT", "PATCH"))
        io << "Content-Length: " << request.body.length << "\r\n"
      end
      io << "\r\n"
      io.flush
    end

    # *chunked* tells how a body of unknown length ends: by itself, or with the
    # connection.
    def write_response_head(io : ::IO, response : Response, chunked : Bool, content : Bool) : Nil
      io << "HTTP/1.1 " << response.status << ' ' << ::HTTP::Status.new(response.status).description << "\r\nConnection: close\r\n"
      write_fields(io, response.headers)
      if content && chunked
        io << "Transfer-Encoding: chunked\r\n"
      elsif content && response.body.length && !response.headers.has?("content-length")
        io << "Content-Length: " << response.body.length << "\r\n"
      end
      io << "\r\n"
      io.flush
    end

    # An interim response, which another one follows.
    def write_interim_response(io : ::IO, status : Int32, headers : Fields) : Nil
      io << "HTTP/1.1 " << status << ' ' << ::HTTP::Status.new(status).description << "\r\n"
      write_fields(io, headers)
      io << "\r\n"
      io.flush
    end

    # Sends the body as it is produced. Raises `Error` if it fails.
    def write_body(io : ::IO, body : Body, chunked : Bool) : Nil
      buffer = Bytes.new(16_384)
      while (count = body.read(buffer)) > 0
        io << count.to_s(16) << "\r\n" if chunked
        io.write(buffer[0, count])
        io << "\r\n" if chunked
        io.flush
      end
      trailers = body.trailers
      return unless chunked
      io << "0\r\n"
      write_fields(io, trailers) if trailers
      io << "\r\n"
      io.flush
    end

    private def write_fields(io : ::IO, fields : Fields) : Nil
      fields.each do |name, value|
        io << name << ": "
        io.write(value)
        io << "\r\n"
      end
    end

    # Reads a request's head, or returns nil if there is none.
    # Raises `Error` if it is malformed.
    def read_request_head(io : ::IO) : ::HTTP::Request?
      request = begin
        ::HTTP::Request.from_io(io)
      rescue ex : ::IO::Error
        raise ex
      rescue ex
        raise Error.new(:protocol_error, cause: ex)
      end
      raise Error.new(:protocol_error) if request.is_a?(::HTTP::Status)
      if request
        check_framing(request.headers)
        request.body = decodable(io, request.body)
      end
      request
    end

    # Reads the final response's head. Its `body_io?` then yields the content.
    def read_response_head(io : ::IO, method : String) : ::HTTP::Client::Response
      (MAX_INTERIM + 1).times do
        response = parse(io, method)
        raise Error.new(:upgrade_failed) if response.status_code == 101
        next if response.status_code < 200
        check_framing(response.headers, chunked_first: true)
        return response
      end
      raise Error.new(:protocol_error)
    end

    # The status line and fields are read here rather than with
    # `HTTP::Client::Response.from_io?`, which does not tell why it refused them.
    private def parse(io : ::IO, method : String) : ::HTTP::Client::Response
      raise Error.new(:protocol_error) unless version?(io.peek)
      line = io.gets(4096, chomp: true) || raise Error.new(:connection_terminated)
      match = line.match(/\A(HTTP\/1\.[01]) ([1-9][0-9]{2})(?: |\z)/) || raise Error.new(:protocol_error)
      status = ::HTTP::Status.new(match[2].to_i)
      bodiless = status.informational? || status.no_content? || status.not_modified? || method == "HEAD"
      kind = bodiless ? ::HTTP::BodyType::Prohibited : ::HTTP::BodyType::Mandatory
      refusal = ::HTTP.parse_headers_and_body(io, body_type: kind, decompress: false) do |headers, body|
        return ::HTTP::Client::Response.new(status, nil, headers, nil, match[1], decodable(io, body))
      end
      case refusal
      when nil                               then raise Error.new(:connection_terminated)
      when .not_implemented?                 then raise Error.new(:response_transfer_coding)
      when .request_header_fields_too_large? then raise Error.new(:response_header_section_size)
      else                                        raise Error.new(:protocol_error)
      end
    rescue ex : ::IO::Error | Error
      raise ex
    rescue ex
      # The standard library raises plain exceptions for malformed messages.
      raise Error.new(:protocol_error, cause: ex)
    end

    # Whether what is there of a response can become one. A server that speaks
    # something else, like HTTP/2, may never end the first line.
    private def version?(start : Bytes?) : Bool
      return true unless start
      size = Math.min(start.size, VERSION.bytesize)
      start[0, size] == VERSION.to_slice[0, size]
    end

    private def decodable(io : ::IO, content : ::IO?) : ::IO?
      content.is_a?(::HTTP::ChunkedContent) ? ChunkedReader.new(io) : content
    end

    # A message whose end is ambiguous is refused. Being chunked may overrule
    # announced lengths though where nothing follows the message, so that
    # disagreement about its end does no harm.
    private def check_framing(headers : ::HTTP::Headers, chunked_first : Bool = false) : Nil
      lengths = headers.get?("content-length")
      if coding = headers.get?("transfer-encoding")
        raise Error.new(:protocol_error) if lengths && !chunked_first
        raise Error.new(:response_transfer_coding, coding.join(", ")) unless coding.size == 1 && coding[0].compare("chunked", case_insensitive: true) == 0
      elsif lengths
        text = lengths[0]
        plain = lengths.size == 1 && !text.empty? && text.each_char.all?(&.ascii_number?) && text.to_u64?
        raise Error.new(:protocol_error) unless plain
      end
    end

    # Copies received content into *body*, with its trailers.
    # Raises `Error` if it is cut short or too long.
    def receive(io : ::IO?, body : Body) : Nil
      return body.finish unless io
      buffer = Bytes.new(16_384)
      while (count = io.read(buffer)) > 0
        return unless body.write(buffer[0, count])
      end
      trailers = io.is_a?(ChunkedReader) && !io.trailers.empty? ? Fields.received(io.trailers) : nil
      body.finish(trailers)
    end
  end
end
