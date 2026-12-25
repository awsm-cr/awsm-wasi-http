require "http/headers"
require "./error"
require "./syntax"

module Awsm::WASI::HTTP
  # Headers or trailers: an ordered list of names and byte values.
  #
  # Names compare without case and keep that of their first use. Every change is checked for
  # syntax, forbidden names and size, and raises `FieldError`. There can only be one
  # `content-length`, except in received messages.
  class Fields
    # Names the host controls, since they decide where a message goes, where it
    # ends, or concern a single connection.
    FORBIDDEN = Set{"connection", "host", "http2-settings", "keep-alive", "proxy-authenticate",
                    "proxy-authorization", "proxy-connection", "transfer-encoding", "upgrade"}

    MAX_COUNT =    128
    MAX_BYTES = 65_536

    alias Entry = {String, Bytes}

    @entries = [] of Entry
    @bytes = 0

    getter? frozen = false

    def initialize
    end

    # Raises `FieldError` like `#append`.
    def self.from_list(entries : Enumerable(Entry)) : Fields
      fields = new
      entries.each { |name, value| fields.append(name, value) }
      fields
    end

    # Copies received headers, leaving out the forbidden ones.
    # Raises `FieldError` if they are too large.
    def self.received(headers : ::HTTP::Headers) : Fields
      fields = new
      headers.each do |name, values|
        next if FORBIDDEN.includes?(name.downcase)
        values.each { |value| fields.add(name, value.to_slice) }
      end
      fields.freeze
    end

    # Rejects all further changes.
    def freeze : self
      @frozen = true
      self
    end

    # A mutable copy.
    def clone : Fields
      copy = Fields.new
      each { |name, value| copy.add(name, value) }
      copy
    end

    def get(name : String) : Array(Bytes)
      @entries.compact_map { |entry| entry[1] if same?(entry, name) }
    end

    def has?(name : String) : Bool
      @entries.any? { |entry| same?(entry, name) }
    end

    # Replaces all values of *name*.
    def set(name : String, values : Array(Bytes)) : Nil
      check(name)
      raise FieldError.new(:invalid_syntax) unless values.all? { |value| Syntax.field_value?(value) }
      check_length(values) if length?(name)
      entries = @entries.reject { |entry| same?(entry, name) }
      replace(entries.concat(values.map { |value| {name, value.dup} }))
    end

    def append(name : String, value : Bytes) : Nil
      check(name)
      check_length(get(name) << value) if length?(name)
      add(name, value)
    end

    # Like `#append`, also if this makes the length of the content unclear. That
    # was up to whoever sent the message, and rules out sending it on.
    protected def add(name : String, value : Bytes) : Nil
      check(name)
      raise FieldError.new(:invalid_syntax) unless Syntax.field_value?(value)
      size = @bytes + size_of(name, value)
      raise FieldError.new(:size_exceeded) if @entries.size >= MAX_COUNT || size > MAX_BYTES
      known = @entries.find { |entry| same?(entry, name) }
      @entries << {known ? known[0] : name, value.dup}
      @bytes = size
    end

    # Deletes all values of *name* and returns them.
    def delete(name : String) : Array(Bytes)
      check(name)
      removed = get(name)
      replace(@entries.reject { |entry| same?(entry, name) }) unless removed.empty?
      removed
    end

    def each(& : Entry ->) : Nil
      @entries.each { |entry| yield entry }
    end

    def to_a : Array(Entry)
      @entries.dup
    end

    def size : Int32
      @entries.size
    end

    # The declared `content-length`. Raises `FieldError` unless it is absent or
    # one plain number.
    def content_length : UInt64?
      check_length(get("content-length"))
    end

    private def length?(name : String) : Bool
      name.compare("content-length", case_insensitive: true) == 0
    end

    private def check_length(values : Array(Bytes)) : UInt64?
      return nil if values.empty?
      text = String.new(values[0])
      plain = values.size == 1 && !text.empty? && text.each_char.all?(&.ascii_number?)
      (text.to_u64? if plain) || raise FieldError.new(:invalid_syntax)
    end

    private def check(name : String) : Nil
      raise FieldError.new(:immutable) if frozen?
      raise FieldError.new(:invalid_syntax) unless Syntax.token?(name)
      raise FieldError.new(:forbidden) if FORBIDDEN.includes?(name.downcase)
    end

    private def replace(entries : Array(Entry)) : Nil
      size = entries.sum(0_i64) { |entry| size_of(*entry).to_i64 }
      raise FieldError.new(:size_exceeded) if entries.size > MAX_COUNT || size > MAX_BYTES
      @entries = entries
      @bytes = size.to_i32
    end

    private def size_of(name : String, value : Bytes) : Int32
      raise FieldError.new(:size_exceeded) if name.bytesize > MAX_BYTES || value.size > MAX_BYTES
      name.bytesize + value.size
    end

    private def same?(entry : Entry, name : String) : Bool
      entry[0].compare(name, case_insensitive: true) == 0
    end
  end
end
