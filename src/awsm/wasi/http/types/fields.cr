require "http/headers"

module Awsm::Wasi::Http
  # Error raised when manipulating `Fields` violates WASI HTTP header rules.
  #
  # Maps directly to the WIT `header-error` variant (`invalid-syntax`, `forbidden`,
  # `immutable`, and host-enforced `size-exceeded`).
  #
  # ```
  # begin
  #   fields = Awsm::Wasi::Http::Fields.new(immutable: true)
  #   fields.append_string("x-test", "1")
  # rescue ex : Awsm::Wasi::Http::HeaderError
  #   ex.kind # => Awsm::Wasi::Http::HeaderError::Kind::Immutable
  # end
  # ```
  class HeaderError < Exception
    # Category of header validation or mutation error.
    #
    # ```
    # Awsm::Wasi::Http::HeaderError::Kind::Immutable
    # ```
    enum Kind
      # Header name or value contains invalid HTTP syntax.
      InvalidSyntax
      # Header name is forbidden by the WASI HTTP specification or host policy.
      Forbidden
      # Attempted to mutate an immutable `Fields` instance.
      Immutable
      # Adding or setting a header would exceed configured count or byte size limits.
      SizeExceeded
    end

    # Returns the `Kind` of header error.
    getter kind : Kind

    # Creates a new `HeaderError` with the given `kind` and `message`.
    #
    # ```
    # err = Awsm::Wasi::Http::HeaderError.new(
    #   Awsm::Wasi::Http::HeaderError::Kind::Forbidden,
    #   "Header 'connection' is forbidden"
    # )
    # ```
    def initialize(@kind : Kind, message : String)
      super(message)
    end
  end

  # Case-insensitive multi-map of HTTP headers or trailers (`wasi:http/types` `fields`).
  #
  # Preserves insertion order across entries, stores raw byte values (`Bytes`),
  # validates RFC 9110 header name/value syntax, blocks forbidden hop-by-hop headers,
  # enforces optional immutability and size limits, and converts cleanly to and from
  # Crystal's standard `HTTP::Headers`.
  #
  # ```
  # fields = Awsm::Wasi::Http::Fields.new
  # fields.append_string("Content-Type", "application/json")
  # fields.has?("content-type")        # => true
  # fields.get_strings("CONTENT-TYPE") # => ["application/json"]
  # ```
  class Fields
    # Default set of lowercase HTTP header names forbidden by `wasi:http`.
    DEFAULT_FORBIDDEN_HEADERS = Set(String){
      "connection",
      "keep-alive",
      "proxy-authenticate",
      "proxy-authorization",
      "proxy-connection",
      "transfer-encoding",
      "upgrade",
    }

    # Default maximum number of header entries permitted in a single `Fields` container.
    DEFAULT_MAX_ENTRIES = 128

    # Default maximum total bytes (names + values) permitted in a single `Fields` container.
    DEFAULT_MAX_TOTAL_BYTES = 64 * 1024

    @entries : Array({String, Bytes})
    @immutable : Bool
    @max_entries : Int32
    @max_total_bytes : Int32
    @forbidden_headers : Set(String)
    @total_bytes : Int32

    # Returns the maximum number of header entries allowed in this container.
    getter max_entries : Int32

    # Returns the maximum total byte size (sum of header name and value lengths) allowed.
    getter max_total_bytes : Int32

    # Returns the current total byte size of all stored header names and values.
    getter total_bytes : Int32

    # Creates a new `Fields` container.
    #
    # - `immutable`: When `true`, all mutating operations raise `HeaderError` (`Kind::Immutable`).
    # - `max_entries`: Maximum number of header entries allowed.
    # - `max_total_bytes`: Maximum total bytes across all header names and values.
    # - `forbidden_headers`: Set of lowercase header names rejected by `set`/`append`.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new(max_entries: 64)
    # fields.empty? # => true
    # ```
    def initialize(
      @immutable : Bool = false,
      @max_entries : Int32 = DEFAULT_MAX_ENTRIES,
      @max_total_bytes : Int32 = DEFAULT_MAX_TOTAL_BYTES,
      @forbidden_headers : Set(String) = DEFAULT_FORBIDDEN_HEADERS,
    )
      @entries = [] of {String, Bytes}
      @total_bytes = 0
    end

    # Constructs a `Fields` container from an array of `{name, value}` pairs.
    #
    # Validates every entry against syntax, forbidden headers, and size limits.
    # If `immutable` is `true`, the returned container is frozen after population.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.from_list([
    #   {"x-request-id", "abc123".to_slice},
    # ])
    # fields.get_strings("x-request-id") # => ["abc123"]
    # ```
    def self.from_list(
      entries : Array({String, Bytes}),
      immutable : Bool = false,
      max_entries : Int32 = DEFAULT_MAX_ENTRIES,
      max_total_bytes : Int32 = DEFAULT_MAX_TOTAL_BYTES,
      forbidden_headers : Set(String) = DEFAULT_FORBIDDEN_HEADERS,
    ) : self
      fields = new(
        immutable: false,
        max_entries: max_entries,
        max_total_bytes: max_total_bytes,
        forbidden_headers: forbidden_headers,
      )
      entries.each do |name, value|
        fields.append(name, value)
      end
      fields.freeze! if immutable
      fields
    end

    # Constructs a `Fields` container from Crystal's `HTTP::Headers`.
    #
    # By default, hop-by-hop headers are skipped when `skip_forbidden` is `true`
    # so incoming Crystal `HTTP::Server` or `HTTP::Client` headers convert cleanly.
    #
    # ```
    # headers = HTTP::Headers{"Content-Type" => "text/plain", "X-Tag" => ["a", "b"]}
    # fields = Awsm::Wasi::Http::Fields.from_http_headers(headers)
    # fields.get_strings("x-tag") # => ["a", "b"]
    # ```
    def self.from_http_headers(
      headers : HTTP::Headers,
      immutable : Bool = false,
      skip_forbidden : Bool = true,
      max_entries : Int32 = DEFAULT_MAX_ENTRIES,
      max_total_bytes : Int32 = DEFAULT_MAX_TOTAL_BYTES,
    ) : self
      fields = new(
        immutable: false,
        max_entries: max_entries,
        max_total_bytes: max_total_bytes,
      )
      headers.each do |name, values|
        next if skip_forbidden && DEFAULT_FORBIDDEN_HEADERS.includes?(name.downcase)
        values.each do |val|
          fields.append(name, val.to_slice.dup)
        end
      end
      fields.freeze! if immutable
      fields
    end

    # Returns `true` if this `Fields` container is immutable.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.immutable? # => false
    # fields.freeze!
    # fields.immutable? # => true
    # ```
    def immutable? : Bool
      @immutable
    end

    # Marks this `Fields` container as immutable and returns `self`.
    #
    # Subsequent calls to `set`, `append`, or `delete` will raise `HeaderError`
    # with `HeaderError::Kind::Immutable`.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.append_string("x-version", "1")
    # fields.freeze!
    # ```
    def freeze! : self
      @immutable = true
      self
    end

    # Returns all values associated with `name` (matched case-insensitively) as `Array(Bytes)`.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.append_string("Accept", "text/html")
    # fields.get("accept").map { |b| String.new(b) } # => ["text/html"]
    # ```
    def get(name : String) : Array(Bytes)
      down = name.downcase
      result = [] of Bytes
      @entries.each do |k, v|
        result << v.dup if k == down
      end
      result
    end

    # Returns all values associated with `name` (matched case-insensitively) decoded as `Array(String)`.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.append_string("X-Item", "one")
    # fields.append_string("x-item", "two")
    # fields.get_strings("X-ITEM") # => ["one", "two"]
    # ```
    def get_strings(name : String) : Array(String)
      get(name).map { |b| String.new(b) }
    end

    # Returns `true` if at least one entry exists for `name` (matched case-insensitively).
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.append_string("X-Trace", "1")
    # fields.has?("x-trace") # => true
    # ```
    def has?(name : String) : Bool
      down = name.downcase
      @entries.any? { |k, _| k == down }
    end

    # Replaces all existing values for `name` with `values`.
    #
    # Raises `HeaderError` if immutable, invalid syntax, forbidden header, or size limits exceeded.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.set("x-mode", ["fast".to_slice])
    # fields.get_strings("x-mode") # => ["fast"]
    # ```
    def set(name : String, values : Array(Bytes)) : Nil
      ensure_mutable!
      normalized = validate_name!(name)
      values.each { |v| validate_value!(v) }

      removed_count = 0
      removed_bytes = 0
      @entries.each do |k, v|
        if k == normalized
          removed_count += 1
          removed_bytes += k.bytesize + v.size
        end
      end

      added_count = values.size
      added_bytes = values.sum { |v| normalized.bytesize + v.size }

      new_count = @entries.size - removed_count + added_count
      new_bytes = @total_bytes - removed_bytes + added_bytes
      check_limits!(new_count, new_bytes)

      @entries.reject! { |k, _| k == normalized }
      values.each do |v|
        @entries << {normalized, v.dup}
      end
      @total_bytes = new_bytes
    end

    # Replaces all existing values for `name` with a single UTF-8 string `value`.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.set_string("Content-Type", "application/json")
    # ```
    def set_string(name : String, value : String) : Nil
      set(name, [value.to_slice])
    end

    # Appends a raw `value` byte slice under `name`.
    #
    # Raises `HeaderError` if immutable, invalid syntax, forbidden header, or size limits exceeded.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.append("x-tag", "alpha".to_slice)
    # ```
    def append(name : String, value : Bytes) : Nil
      ensure_mutable!
      normalized = validate_name!(name)
      validate_value!(value)

      new_count = @entries.size + 1
      new_bytes = @total_bytes + normalized.bytesize + value.size
      check_limits!(new_count, new_bytes)

      @entries << {normalized, value.dup}
      @total_bytes = new_bytes
    end

    # Appends a UTF-8 string `value` under `name`.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.append_string("Cache-Control", "no-cache")
    # ```
    def append_string(name : String, value : String) : Nil
      append(name, value.to_slice)
    end

    # Deletes all entries matching `name` (case-insensitively).
    #
    # Raises `HeaderError` if immutable, invalid syntax, or forbidden header.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.append_string("X-Temp", "1")
    # fields.delete("x-temp")
    # fields.has?("x-temp") # => false
    # ```
    def delete(name : String) : Nil
      ensure_mutable!
      normalized = validate_name!(name)

      removed_bytes = 0
      @entries.reject! do |k, v|
        if k == normalized
          removed_bytes += k.bytesize + v.size
          true
        else
          false
        end
      end
      @total_bytes -= removed_bytes
    end

    # Returns a copy of all `{name, value}` pairs in insertion order.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.append_string("x-a", "1")
    # fields.entries.size # => 1
    # ```
    def entries : Array({String, Bytes})
      @entries.map { |k, v| {k, v.dup} }
    end

    # Returns the number of header entries stored in this container.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.size # => 0
    # ```
    def size : Int32
      @entries.size
    end

    # Returns `true` if there are no header entries stored.
    #
    # ```
    # Awsm::Wasi::Http::Fields.new.empty? # => true
    # ```
    def empty? : Bool
      @entries.empty?
    end

    # Creates a mutable deep copy of this `Fields` container (`wasi:http/types` `fields.clone`).
    #
    # Per the WASI HTTP specification, cloning an immutable `Fields` produces a
    # mutable copy with identical entries.
    #
    # ```
    # orig = Awsm::Wasi::Http::Fields.new
    # orig.append_string("x-id", "42")
    # orig.freeze!
    # copy = orig.clone
    # copy.immutable? # => false
    # ```
    def clone : Fields
      copy = Fields.new(
        immutable: false,
        max_entries: @max_entries,
        max_total_bytes: @max_total_bytes,
        forbidden_headers: @forbidden_headers,
      )
      @entries.each do |k, v|
        copy.append(k, v)
      end
      copy
    end

    # Converts this `Fields` container into a Crystal `HTTP::Headers`.
    #
    # ```
    # fields = Awsm::Wasi::Http::Fields.new
    # fields.append_string("content-type", "text/plain")
    # headers = fields.to_http_headers
    # headers["Content-Type"] # => "text/plain"
    # ```
    def to_http_headers : HTTP::Headers
      headers = HTTP::Headers.new
      @entries.each do |k, v|
        headers.add(k, String.new(v))
      end
      headers
    end

    private def ensure_mutable! : Nil
      if @immutable
        raise HeaderError.new(HeaderError::Kind::Immutable, "Cannot modify immutable Fields")
      end
    end

    private def validate_name!(name : String) : String
      unless Method.valid_token?(name)
        raise HeaderError.new(HeaderError::Kind::InvalidSyntax, "Invalid header name: #{name.inspect}")
      end
      normalized = name.downcase
      if @forbidden_headers.includes?(normalized)
        raise HeaderError.new(HeaderError::Kind::Forbidden, "Header #{name.inspect} is forbidden")
      end
      normalized
    end

    private def validate_value!(value : Bytes) : Nil
      value.each do |b|
        # Reject NUL, CR, LF, and non-HTAB control characters (RFC 9110 field-value)
        if b == 0_u8 || b == '\r'.ord || b == '\n'.ord || (b < 0x20_u8 && b != '\t'.ord) || b == 0x7f_u8
          raise HeaderError.new(HeaderError::Kind::InvalidSyntax, "Invalid byte 0x#{b.to_s(16)} in header value")
        end
      end
    end

    private def check_limits!(new_count : Int32, new_bytes : Int32) : Nil
      if new_count > @max_entries
        raise HeaderError.new(
          HeaderError::Kind::SizeExceeded,
          "Header count #{new_count} exceeds limit #{@max_entries}"
        )
      end
      if new_bytes > @max_total_bytes
        raise HeaderError.new(
          HeaderError::Kind::SizeExceeded,
          "Header section size #{new_bytes} bytes exceeds limit #{@max_total_bytes} bytes"
        )
      end
    end
  end
end
