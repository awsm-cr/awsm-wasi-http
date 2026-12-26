require "log"
require "./deadline_io"
require "./message"
require "./wire"

module Awsm::WASI::HTTP
  # Answers HTTP/1.1 requests with a block, streaming bodies in both directions.
  # Every connection carries one request.
  #
  # ```
  # listener = VSock::TCP.system.server.new("127.0.0.1", 8080)
  # server = Awsm::WASI::HTTP::Server.new(listener) do |request|
  #   Awsm::WASI::HTTP::Response.new(200, body: request.body)
  # end
  # server.listen
  # ```
  class Server
    Log = ::Log.for(self)

    # Largest request body accepted.
    property max_request_body : UInt64 = 64_u64 << 20

    # Requests handled at the same time; others wait to be accepted.
    getter max_connections : Int32

    # Longest waits for a request's head, and for any other read or write.
    property head_timeout : Time::Span = 10.seconds
    property idle_timeout : Time::Span = 60.seconds

    # Bytes per second that a client must send and receive at least. Slower ones
    # may keep the server waiting for `#idle_timeout` altogether, in each
    # direction, before their connection is closed. So a client that sends a byte
    # now and then cannot occupy a connection for long. Only time spent waiting
    # for the client counts. nil allows any rate.
    property minimum_rate : Int32? = 240

    def initialize(@listener : VSock::TCP::Server, @max_connections : Int32 = 256, &@block : Request -> Response)
      @slots = Channel(Nil).new(@max_connections)
      @closed = Atomic(Bool).new(false)
    end

    # Where clients can connect to.
    def local_address : ::Socket::IPAddress
      @listener.local_address
    end

    # Serves until `#close` is called.
    def listen : Nil
      until @closed.get
        @slots.send(nil)
        if socket = accept
          start(socket)
        else
          @slots.receive
        end
      end
    end

    private def start(socket : VSock::TCP::Socket) : Nil
      spawn(name: "awsm-http-serve") do
        serve(socket)
      ensure
        @slots.receive
      end
    end

    # Stops accepting. Requests in progress are finished.
    def close : Nil
      @listener.close unless @closed.swap(true)
    end

    private def accept : VSock::TCP::Socket?
      @listener.accept
    rescue ex : ::IO::Error
      return nil if @closed.get
      Log.warn(exception: ex) { "accept failed" }
      sleep 10.milliseconds
      nil
    end

    private def serve(socket : VSock::TCP::Socket) : Nil
      io = DeadlineIO.new(socket, idle_timeout, minimum_rate)
      io.deadline = Time.instant + head_timeout
      begin
        head = Wire.read_request_head(io) || return
        request = build(head) || return refuse(io, 400)
      rescue ex : Error
        return refuse(io, 400)
      end
      io.deadline = nil
      if (length = request.body.length) && length > max_request_body
        return refuse(io, 413)
      end
      respond(io, head, request)
    rescue ex : ::IO::Error
      Log.debug(exception: ex) { "connection failed" }
    ensure
      request.try(&.body.close)
      socket.close
    end

    private def respond(io : DeadlineIO, head : ::HTTP::Request, request : Request) : Nil
      receive(io, head, request.body)
      request.informer = informer(io) unless head.version == "HTTP/1.0"
      begin
        response = @block.call(request)
        problem = if response.status < 200
                    Error.new(:protocol_error, "interim responses need another one to follow")
                  elsif !declared_length_correct?(response, request)
                    Error.new(:response_body_size)
                  end
        if problem
          response.transmission.finish(problem)
          raise problem
        end
      rescue ex
        Log.error(exception: ex) { "request failed" }
        response.try(&.body.close)
        return refuse(io, 500)
      end
      send(io, head, response)
    end

    private def informer(io : DeadlineIO) : Proc(Int32, Fields, Nil)
      ->(status : Int32, headers : Fields) do
        Wire.write_interim_response(io, status, headers)
    rescue ex : ::IO::Error
      raise Error.new(:connection_terminated, cause: ex)
      end
    end

    # Starts filling the request body, first inviting a client that asks to.
    private def receive(io : DeadlineIO, head : ::HTTP::Request, body : Body) : Nil
      content = head.body
      if content && head.headers["Expect"]?.try(&.compare("100-continue", case_insensitive: true)) == 0
        content.expects_continue = false if content.is_a?(::HTTP::Content)
        io << "HTTP/1.1 100 Continue\r\n\r\n"
        io.flush
      end
      spawn(name: "awsm-http-receive") do
        Wire.receive(content, body)
      rescue ex
        body.fail(case ex
        when Error      then ex
        when FieldError then Error.new(:request_trailer_section_size, cause: ex)
        else                 Error.new(:connection_terminated, cause: ex)
        end)
      end
    end

    # Fails without ending the body properly, so the client notices.
    private def send(io : DeadlineIO, head : ::HTTP::Request, response : Response) : Nil
      content = head.method != "HEAD" && !response.status.in?(204, 304)
      chunked = response.body.length.nil? && head.version != "HTTP/1.0"
      Wire.write_response_head(io, response, chunked, content)
      Wire.write_body(io, response.body, chunked) if content
      response.transmission.finish
    rescue ex
      error = ex.is_a?(Error) ? ex : Error.new(:connection_terminated, cause: ex)
      Log.debug(exception: ex) { "response failed" }
      response.transmission.finish(error)
    ensure
      response.body.close
    end

    private def declared_length_correct?(response : Response, request : Request) : Bool
      declared = response.headers.content_length
      declared.nil? || request.method == "HEAD" || declared == response.body.length
    rescue FieldError
      false
    end

    # Returns nil for a request that cannot be represented.
    private def build(head : ::HTTP::Request) : Request?
      hosts = head.headers.get?("Host") || [] of String
      return nil if hosts.size > 1 || (hosts.empty? && head.version != "HTTP/1.0")
      headers = Fields.received(head.headers)
      length = head.body ? headers.content_length : 0_u64
      request = Request.new(headers, Body.new(length, max_request_body))
      request.method = head.method
      request.scheme = "http"
      host = hosts.first?.presence
      return nil unless host.nil? || Syntax.host?(host)
      if absolute = head.resource.match(%r{\Ahttps?://([^/?#]+)(.*)\z}i)
        return nil unless Syntax.host?(absolute[1])
        request.authority = absolute[1]
        request.path_with_query = absolute[2]
      else
        request.authority = host
        request.path_with_query = head.resource
      end
      request
    rescue FieldError | ArgumentError
      nil
    end

    private def refuse(io : DeadlineIO, status : Int32) : Nil
      response = Response.new(status)
      Wire.write_response_head(io, response, chunked: false, content: true)
    end
  end
end
