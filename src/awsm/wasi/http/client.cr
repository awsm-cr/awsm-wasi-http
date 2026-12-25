require "./connector"
require "./wire"

module Awsm::WASI::HTTP
  # Sends the requests a `Policy` permits, over a `VSock` network.
  #
  # ```
  # policy = Awsm::WASI::HTTP::Policy.new(["example.com"])
  # client = Awsm::WASI::HTTP::Client.new(policy, VSock::TCP.system)
  # request = Awsm::WASI::HTTP::Request.new
  # request.authority = "example.com"
  # response = client.send(request)
  # response.body.read_all
  # ```
  #
  # A subclass can override `#send` to answer the requests of components itself,
  # after `#check` let them pass. It has to read or close the body and finish the
  # transmission of each request, or raise `Error`.
  class Client
    getter policy : Policy

    @active = Atomic(Int32).new(0)

    def initialize(@policy : Policy, network : VSock::TCP::Network, tls : OpenSSL::SSL::Context::Client = OpenSSL::SSL::Context::Client.new)
      @connector = Connector.new(@policy, network, tls)
    end

    # Sends a request and returns once the response head arrived. Both bodies
    # are streamed in the background; over TLS the request body is sent before
    # the response is read.
    #
    # Raises `Error` if the exchange fails. `Request#transmission` tells
    # whether the request itself was sent.
    def send(request : Request) : Response
      exchange(request)
    rescue ex
      error = translate(ex, :connection_timeout)
      request.refuse(error)
      raise error
    end

    # Raises `Error` if the request is malformed or not permitted, which `#send`
    # tells as well.
    def check(request : Request) : Nil
      @policy.check(request)
      check_length(request)
    end

    private def exchange(request : Request) : Response
      target = @policy.check(request)
      check_length(request)
      acquire
      begin
        connection = @connector.connect(target, shorter(request.timeouts.connect, @policy.connect_timeout))
        begin
          converse(connection, request)
        rescue ex
          connection.close
          raise ex
        end
      rescue ex
        release
        raise ex
      end
    end

    private def converse(connection : Connector::Connection, request : Request) : Response
      Wire.write_request_head(connection.io, request, request.authority.as(String))
      if connection.tls
        transmit(connection, request)
        request.transmission.wait.try { |error| raise error }
      else
        spawn(name: "awsm-http-send") { transmit(connection, request) }
      end
      connection.raw.deadline = Time.instant + shorter(request.timeouts.first_byte, @policy.first_byte_timeout)
      head = begin
        Wire.read_response_head(connection.io, request.method)
      rescue ex
        # A failed transmission closes the connection and is the actual cause.
        failure = request.transmission.finished? ? request.transmission.wait : nil
        raise failure || translate(ex, :connection_read_timeout)
      end
      connection.raw.deadline = nil
      connection.raw.idle = shorter(request.timeouts.between_bytes, @policy.between_bytes_timeout)
      respond(connection, head)
    end

    private def transmit(connection : Connector::Connection, request : Request) : Nil
      Wire.write_body(connection.io, request.body, chunked: request.body.length.nil?)
      request.transmission.finish
    rescue ex
      error = translate(ex, :connection_write_timeout)
      request.body.close
      # A server may answer without reading everything, so its response counts,
      # unless the guest itself gave up.
      request.transmission.finish(error)
      connection.close if ex.is_a?(Error)
    end

    private def respond(connection : Connector::Connection, head : ::HTTP::Client::Response) : Response
      headers = begin
        Fields.received(head.headers)
      rescue ex : FieldError
        raise Error.new(:response_header_section_size, cause: ex)
      end
      content = head.body_io?
      length = announced_length(content, headers)
      raise Error.new(:response_body_size, size: length) if length && length > @policy.max_response_body
      raise Error.new(:protocol_error) unless head.status_code < 600
      body = Body.new(length, @policy.max_response_body, too_long: :response_body_size, too_short: :response_incomplete)
      body.on_close { connection.close }
      spawn(name: "awsm-http-receive") { receive(connection, content, body) }
      Response.new(head.status_code, headers, body)
    end

    # A transfer coding, which is the only way to announce a length twice, counts
    # more than a length.
    private def announced_length(content : ::IO?, headers : Fields) : UInt64?
      return 0_u64 unless content
      headers.content_length unless content.is_a?(ChunkedReader)
    end

    private def receive(connection : Connector::Connection, content : ::IO?, body : Body) : Nil
      Wire.receive(content, body)
    rescue ex
      body.fail(ex.is_a?(FieldError) ? Error.new(:response_trailer_section_size, cause: ex) : translate(ex, :connection_read_timeout, :response_incomplete))
    ensure
      connection.close
      release
    end

    # The body must match a `content-length` the guest set.
    private def check_length(request : Request) : Nil
      declared = begin
        request.headers.content_length
      rescue ex : FieldError
        raise Error.new(:internal_error, "content-length is not one plain number", cause: ex)
      end
      length = request.body.length
      raise Error.new(:request_body_size, size: length) if declared && declared != length
      raise Error.new(:request_body_size, size: length) if length && length > @policy.max_request_body
    end

    private def translate(ex : Exception, timeout : ErrorKind, other : ErrorKind = :protocol_error) : Error
      case ex
      when Error              then ex
      when ::IO::TimeoutError then Error.new(timeout, cause: ex)
      when ::IO::EOFError     then Error.new(:response_incomplete, cause: ex)
      when ::IO::Error        then Error.new(:connection_terminated, cause: ex)
      when OpenSSL::Error     then Error.new(:tls_protocol_error, cause: ex)
      else                         Error.new(other, cause: ex)
      end
    end

    private def shorter(asked : Time::Span?, maximum : Time::Span) : Time::Span
      asked && asked < maximum ? asked : maximum
    end

    private def acquire : Nil
      if @active.add(1) >= @policy.max_connections
        release
        raise Error.new(:connection_limit_reached)
      end
    end

    private def release : Nil
      @active.sub(1)
    end
  end
end
