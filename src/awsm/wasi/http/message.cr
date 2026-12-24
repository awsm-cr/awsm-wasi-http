require "./body"
require "./fields"
require "./syntax"

module Awsm::WASI::HTTP
  # Timeouts a guest asks for. They can only shorten those of the `Policy`.
  struct Timeouts
    property connect : Time::Span?
    property first_byte : Time::Span?
    property between_bytes : Time::Span?

    def initialize(@connect = nil, @first_byte = nil, @between_bytes = nil)
    end
  end

  # The outcome of sending a message, which may outlast the exchange itself.
  class Transmission
    # Notified when the transmission finished.
    getter signal : Signal = Signal.new

    @outcome = Atomic(Int32).new(0)
    @error : Error?

    def finished? : Bool
      @outcome.get == 2
    end

    # Waits for the end and returns the error that caused it, if any.
    def wait : Error?
      signal.wait_until { finished? }
      @error
    end

    # :nodoc:
    # Only the first outcome counts.
    def finish(error : Error? = nil) : Nil
      return unless @outcome.compare_and_set(0, 1)[1]
      @error = error
      @outcome.set(2)
      signal.notify
    end
  end

  # An HTTP request, sent or received.
  class Request
    getter method : String = "GET"
    getter scheme : String?
    getter authority : String?
    getter path_with_query : String?
    getter headers : Fields
    property body : Body
    property timeouts : Timeouts = Timeouts.new
    getter transmission : Transmission = Transmission.new

    def initialize(@headers : Fields = Fields.new, @body : Body = Body.of(""))
    end

    # The setters raise `ArgumentError` for values that are not valid syntax.
    def method=(value : String)
      raise ArgumentError.new("invalid method") unless Syntax.token?(value)
      @method = value
    end

    def scheme=(value : String?)
      raise ArgumentError.new("invalid scheme") unless value.nil? || Syntax.scheme?(value)
      known = value.try(&.downcase)
      @scheme = known.in?("http", "https") ? known : value
    end

    def authority=(value : String?)
      raise ArgumentError.new("invalid authority") unless value.nil? || Syntax.authority?(value)
      @authority = value
    end

    def path_with_query=(value : String?)
      value = "/" if value == ""
      raise ArgumentError.new("invalid path") unless value.nil? || Syntax.path_with_query?(value)
      @path_with_query = value
    end

    # Gives up on a request that was not sent, or whose rest is not wanted.
    def close : Nil
      body.close
      transmission.finish(Error.new(:internal_error, "the request was not sent"))
    end
  end

  # An HTTP response, sent or received.
  class Response
    getter status : Int32
    getter headers : Fields
    property body : Body
    getter transmission : Transmission = Transmission.new

    def initialize(status : Int32 = 200, @headers : Fields = Fields.new, @body : Body = Body.of(""))
      @status = 200
      self.status = status
    end

    # Raises `ArgumentError` unless *value* has three digits.
    def status=(value : Int32)
      raise ArgumentError.new("invalid status") unless 100 <= value <= 599
      @status = value
    end

    # Gives up on a response that was not sent, or whose rest is not wanted.
    def close : Nil
      body.close
      transmission.finish(Error.new(:internal_error, "the response was not sent"))
    end
  end
end
