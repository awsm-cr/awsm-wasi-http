require "./client"

module Awsm::WASI::HTTP
  # The HTTP requests a component may send. Attach it to the component's store,
  # next to its `Host`; without it every request is denied.
  #
  # ```
  # store.attach(Awsm::WASI::HTTP::Access.new(client))
  # ```
  class Access
    getter client : Client?

    def initialize(@client : Client? = nil)
    end

    # :nodoc:
    # Sends a request and waits for the response head. Raises `Error`.
    def send(request : Request) : Response
      check(request)
      @client.as(Client).send(request)
    rescue ex : Error
      request.refuse(ex)
      raise ex
    end

    # :nodoc:
    # Raises `Error` if the request cannot be sent, which it gives up on.
    def check(request : Request) : Nil
      client = @client || raise Error.new(:request_denied)
      client.check(request)
    rescue ex : Error
      request.refuse(ex)
      raise ex
    end

    # :nodoc:
    # The access that a call from a guest comes with.
    def self.of(store : Component::Store) : Access
      store.data?(Access) || new
    end

    # :nodoc:
    # A body for a message with *headers*, to be filled by a guest.
    def outgoing_body(headers : Fields) : Body
      declared = begin
        headers.content_length
      rescue FieldError
        # Reported when the message is sent.
        nil
      end
      Body.new(declared, max_request_body)
    end

    # :nodoc:
    # Applies the limits of `#outgoing_body` to a body that exists already.
    def adopt(body : Body) : Body
      max_request_body.try { |limit| body.restrict(limit) }
      body
    end

    private def max_request_body : UInt64?
      @client.try(&.policy.max_request_body)
    end
  end
end
