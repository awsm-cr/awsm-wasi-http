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

    # Sends a request and waits for the response head. Raises `Error`.
    # :nodoc:
    def send(request : Request) : Response
      if client = @client
        return client.send(request)
      end
      error = Error.new(:request_denied)
      request.body.close
      request.transmission.finish(error)
      raise error
    end

    # The access that a call from a guest comes with.
    # :nodoc:
    def self.of(store : Component::Store) : Access
      store.data?(Access) || new
    end

    # A body for a message with *headers*, to be filled by a guest.
    # :nodoc:
    def outgoing_body(headers : Fields) : Body
      declared = begin
        headers.content_length
      rescue FieldError
        # Reported when the message is sent.
        nil
      end
      Body.new(declared, @client.try(&.policy.max_request_body))
    end
  end
end
