module Awsm::Wasi::Http
  # URI scheme defined by `wasi:http/types@0.2.0` and `wasi:http/types@0.3.0`.
  #
  # Represents `http`, `https`, or an arbitrary custom URI scheme via `Scheme.other`.
  #
  # ```
  # scheme = Awsm::Wasi::Http::Scheme.https
  # scheme.to_s         # => "https"
  # scheme.default_port # => 443
  # ```
  struct Scheme
    # Discriminant identifying the URI scheme variant.
    #
    # ```
    # Awsm::Wasi::Http::Scheme.http.kind # => Awsm::Wasi::Http::Scheme::Kind::Http
    # ```
    enum Kind
      # Plaintext `http` scheme.
      Http
      # TLS-encrypted `https` scheme.
      Https
      # Non-standard URI scheme.
      Other
    end

    # Returns the `Kind` discriminant for this URI scheme.
    getter kind : Kind

    # Returns the custom scheme string when `kind` is `Kind::Other`, or `nil` for `http`/`https`.
    getter other : String?

    # Creates a new `Scheme` with the given `kind` and optional `other` scheme name.
    #
    # Raises `ArgumentError` if `kind` is `Kind::Other` and `other` is not a valid
    # RFC 3986 scheme (`ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )`).
    #
    # ```
    # s = Awsm::Wasi::Http::Scheme.new(Awsm::Wasi::Http::Scheme::Kind::Https)
    # s.https? # => true
    # ```
    def initialize(@kind : Kind, @other : String? = nil)
      if @kind.other?
        val = @other
        raise ArgumentError.new("Custom URI scheme cannot be empty") if val.nil? || val.empty?
        unless Scheme.valid_scheme?(val)
          raise ArgumentError.new("Invalid URI scheme: #{val.inspect}")
        end
      end
    end

    # Returns the `http` scheme.
    #
    # ```
    # Awsm::Wasi::Http::Scheme.http.to_s # => "http"
    # ```
    def self.http : self
      new(Kind::Http)
    end

    # Returns the `https` scheme.
    #
    # ```
    # Awsm::Wasi::Http::Scheme.https.to_s # => "https"
    # ```
    def self.https : self
      new(Kind::Https)
    end

    # Returns a custom scheme for `name`.
    #
    # Raises `ArgumentError` if `name` is not a valid RFC 3986 scheme.
    #
    # ```
    # Awsm::Wasi::Http::Scheme.other("ws").to_s # => "ws"
    # ```
    def self.other(name : String) : self
      new(Kind::Other, name)
    end

    # Parses a scheme string case-insensitively into a `Scheme`.
    #
    # `"http"` and `"https"` map to `Scheme.http` and `Scheme.https`; all other valid
    # RFC 3986 schemes map to `Scheme.other`.
    #
    # ```
    # Awsm::Wasi::Http::Scheme.parse("HTTPS") # => Scheme.https
    # Awsm::Wasi::Http::Scheme.parse("wss")   # => Scheme.other("wss")
    # ```
    def self.parse(str : String) : self
      case str.downcase
      when "http"  then http
      when "https" then https
      else              other(str)
      end
    end

    # Returns `true` if this scheme is `http`.
    #
    # ```
    # Awsm::Wasi::Http::Scheme.http.http? # => true
    # ```
    def http? : Bool
      @kind.http?
    end

    # Returns `true` if this scheme is `https`.
    #
    # ```
    # Awsm::Wasi::Http::Scheme.https.https? # => true
    # ```
    def https? : Bool
      @kind.https?
    end

    # Returns `true` if this scheme is a custom `Other` scheme.
    #
    # ```
    # Awsm::Wasi::Http::Scheme.other("ws").other? # => true
    # ```
    def other? : Bool
      @kind.other?
    end

    # Returns the default TCP port for this scheme (`80` for `http`, `443` for `https`,
    # or `nil` for custom schemes).
    #
    # ```
    # Awsm::Wasi::Http::Scheme.http.default_port  # => 80
    # Awsm::Wasi::Http::Scheme.https.default_port # => 443
    # ```
    def default_port : Int32?
      case @kind
      when .http?  then 80
      when .https? then 443
      else              nil
      end
    end

    # Writes the lowercase scheme string to `io`.
    #
    # ```
    # Awsm::Wasi::Http::Scheme.https.to_s # => "https"
    # ```
    def to_s(io : IO) : Nil
      case @kind
      when .http?  then io << "http"
      when .https? then io << "https"
      when .other? then io << @other.not_nil!
      end
    end

    # :nodoc:
    def self.valid_scheme?(str : String) : Bool
      return false if str.empty?
      first = str.byte_at(0)
      return false unless (first >= 'a'.ord && first <= 'z'.ord) || (first >= 'A'.ord && first <= 'Z'.ord)
      str.each_byte do |b|
        ok = (b >= 'a'.ord && b <= 'z'.ord) ||
             (b >= 'A'.ord && b <= 'Z'.ord) ||
             (b >= '0'.ord && b <= '9'.ord) ||
             b == '+'.ord || b == '-'.ord || b == '.'.ord
        return false unless ok
      end
      true
    end
  end
end
