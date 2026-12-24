module Awsm::Wasi::Http
  # HTTP request method defined by `wasi:http/types@0.2.0` and `wasi:http/types@0.3.0`.
  #
  # Represents all standard RFC 9110 HTTP methods as well as arbitrary extension
  # methods via `Method.other`.
  #
  # ```
  # method = Awsm::Wasi::Http::Method.get
  # method.to_s # => "GET"
  #
  # custom = Awsm::Wasi::Http::Method.other("PURGE")
  # custom.other? # => true
  # custom.to_s   # => "PURGE"
  # ```
  struct Method
    # Discriminant identifying the HTTP method variant.
    #
    # ```
    # Awsm::Wasi::Http::Method.post.kind # => Awsm::Wasi::Http::Method::Kind::Post
    # ```
    enum Kind
      # HTTP `GET` method.
      Get
      # HTTP `HEAD` method.
      Head
      # HTTP `POST` method.
      Post
      # HTTP `PUT` method.
      Put
      # HTTP `DELETE` method.
      Delete
      # HTTP `CONNECT` method.
      Connect
      # HTTP `OPTIONS` method.
      Options
      # HTTP `TRACE` method.
      Trace
      # HTTP `PATCH` method.
      Patch
      # Non-standard extension HTTP method.
      Other
    end

    # Returns the `Kind` discriminant for this HTTP method.
    getter kind : Kind

    # Returns the custom method token when `kind` is `Kind::Other`, or `nil` for standard methods.
    getter other : String?

    # Creates a new `Method` with the given `kind` and optional `other` token.
    #
    # Raises `ArgumentError` if `kind` is `Kind::Other` and `other` is empty or contains
    # invalid RFC 9110 token characters.
    #
    # ```
    # m = Awsm::Wasi::Http::Method.new(Awsm::Wasi::Http::Method::Kind::Get)
    # m.to_s # => "GET"
    # ```
    def initialize(@kind : Kind, @other : String? = nil)
      if @kind.other?
        token = @other
        raise ArgumentError.new("Custom HTTP method cannot be empty") if token.nil? || token.empty?
        unless Method.valid_token?(token)
          raise ArgumentError.new("Invalid HTTP method token: #{token.inspect}")
        end
      end
    end

    # Returns the `GET` HTTP method.
    #
    # ```
    # Awsm::Wasi::Http::Method.get.to_s # => "GET"
    # ```
    def self.get : self
      new(Kind::Get)
    end

    # Returns the `HEAD` HTTP method.
    #
    # ```
    # Awsm::Wasi::Http::Method.head.to_s # => "HEAD"
    # ```
    def self.head : self
      new(Kind::Head)
    end

    # Returns the `POST` HTTP method.
    #
    # ```
    # Awsm::Wasi::Http::Method.post.to_s # => "POST"
    # ```
    def self.post : self
      new(Kind::Post)
    end

    # Returns the `PUT` HTTP method.
    #
    # ```
    # Awsm::Wasi::Http::Method.put.to_s # => "PUT"
    # ```
    def self.put : self
      new(Kind::Put)
    end

    # Returns the `DELETE` HTTP method.
    #
    # ```
    # Awsm::Wasi::Http::Method.delete.to_s # => "DELETE"
    # ```
    def self.delete : self
      new(Kind::Delete)
    end

    # Returns the `CONNECT` HTTP method.
    #
    # ```
    # Awsm::Wasi::Http::Method.connect.to_s # => "CONNECT"
    # ```
    def self.connect : self
      new(Kind::Connect)
    end

    # Returns the `OPTIONS` HTTP method.
    #
    # ```
    # Awsm::Wasi::Http::Method.options.to_s # => "OPTIONS"
    # ```
    def self.options : self
      new(Kind::Options)
    end

    # Returns the `TRACE` HTTP method.
    #
    # ```
    # Awsm::Wasi::Http::Method.trace.to_s # => "TRACE"
    # ```
    def self.trace : self
      new(Kind::Trace)
    end

    # Returns the `PATCH` HTTP method.
    #
    # ```
    # Awsm::Wasi::Http::Method.patch.to_s # => "PATCH"
    # ```
    def self.patch : self
      new(Kind::Patch)
    end

    # Returns a custom extension HTTP method for `token`.
    #
    # Raises `ArgumentError` if `token` is not a valid RFC 9110 HTTP token.
    #
    # ```
    # Awsm::Wasi::Http::Method.other("PROPFIND").to_s # => "PROPFIND"
    # ```
    def self.other(token : String) : self
      new(Kind::Other, token)
    end

    # Parses an HTTP method string into a `Method`.
    #
    # Standard methods are matched case-insensitively (`"get"` -> `Method.get`);
    # any other valid HTTP token becomes `Method.other(str)`.
    # Raises `ArgumentError` if `str` is empty or invalid.
    #
    # ```
    # Awsm::Wasi::Http::Method.parse("POST")  # => Method.post
    # Awsm::Wasi::Http::Method.parse("PURGE") # => Method.other("PURGE")
    # ```
    def self.parse(str : String) : self
      case str.upcase
      when "GET"     then get
      when "HEAD"    then head
      when "POST"    then post
      when "PUT"     then put
      when "DELETE"  then delete
      when "CONNECT" then connect
      when "OPTIONS" then options
      when "TRACE"   then trace
      when "PATCH"   then patch
      else                other(str)
      end
    end

    # Returns `true` if this method is `GET`.
    #
    # ```
    # Awsm::Wasi::Http::Method.get.get? # => true
    # ```
    def get? : Bool
      @kind.get?
    end

    # Returns `true` if this method is `HEAD`.
    #
    # ```
    # Awsm::Wasi::Http::Method.head.head? # => true
    # ```
    def head? : Bool
      @kind.head?
    end

    # Returns `true` if this method is `POST`.
    #
    # ```
    # Awsm::Wasi::Http::Method.post.post? # => true
    # ```
    def post? : Bool
      @kind.post?
    end

    # Returns `true` if this method is `PUT`.
    #
    # ```
    # Awsm::Wasi::Http::Method.put.put? # => true
    # ```
    def put? : Bool
      @kind.put?
    end

    # Returns `true` if this method is `DELETE`.
    #
    # ```
    # Awsm::Wasi::Http::Method.delete.delete? # => true
    # ```
    def delete? : Bool
      @kind.delete?
    end

    # Returns `true` if this method is `CONNECT`.
    #
    # ```
    # Awsm::Wasi::Http::Method.connect.connect? # => true
    # ```
    def connect? : Bool
      @kind.connect?
    end

    # Returns `true` if this method is `OPTIONS`.
    #
    # ```
    # Awsm::Wasi::Http::Method.options.options? # => true
    # ```
    def options? : Bool
      @kind.options?
    end

    # Returns `true` if this method is `TRACE`.
    #
    # ```
    # Awsm::Wasi::Http::Method.trace.trace? # => true
    # ```
    def trace? : Bool
      @kind.trace?
    end

    # Returns `true` if this method is `PATCH`.
    #
    # ```
    # Awsm::Wasi::Http::Method.patch.patch? # => true
    # ```
    def patch? : Bool
      @kind.patch?
    end

    # Returns `true` if this method is a custom `Other` extension method.
    #
    # ```
    # Awsm::Wasi::Http::Method.other("MKCOL").other? # => true
    # ```
    def other? : Bool
      @kind.other?
    end

    # Writes the wire-format HTTP method string to `io`.
    #
    # ```
    # Awsm::Wasi::Http::Method.delete.to_s # => "DELETE"
    # ```
    def to_s(io : IO) : Nil
      case @kind
      when .get?     then io << "GET"
      when .head?    then io << "HEAD"
      when .post?    then io << "POST"
      when .put?     then io << "PUT"
      when .delete?  then io << "DELETE"
      when .connect? then io << "CONNECT"
      when .options? then io << "OPTIONS"
      when .trace?   then io << "TRACE"
      when .patch?   then io << "PATCH"
      when .other?   then io << @other.not_nil!
      end
    end

    # :nodoc:
    def self.valid_token?(token : String) : Bool
      return false if token.empty?
      token.each_byte do |b|
        return false unless tchar?(b)
      end
      true
    end

    private def self.tchar?(b : UInt8) : Bool
      (b >= 'a'.ord && b <= 'z'.ord) ||
        (b >= 'A'.ord && b <= 'Z'.ord) ||
        (b >= '0'.ord && b <= '9'.ord) ||
        b == '!'.ord || b == '#'.ord || b == '$'.ord || b == '%'.ord ||
        b == '&'.ord || b == '\''.ord || b == '*'.ord || b == '+'.ord ||
        b == '-'.ord || b == '.'.ord || b == '^'.ord || b == '_'.ord ||
        b == '`'.ord || b == '|'.ord || b == '~'.ord
    end
  end
end
