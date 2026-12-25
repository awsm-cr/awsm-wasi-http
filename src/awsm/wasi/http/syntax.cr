module Awsm::WASI::HTTP
  # :nodoc:
  # Character classes of RFC 9110 and RFC 3986.
  module Syntax
    extend self

    # A method or field name.
    def token?(text : String) : Bool
      !text.empty? && text.each_byte.all? { |byte| alphanumeric?(byte) || "!#$%&'*+-.^_`|~".to_slice.includes?(byte) }
    end

    def field_value?(value : Bytes) : Bool
      value.all? { |byte| byte == 0x09 || (byte >= 0x20 && byte != 0x7f) }
    end

    def scheme?(text : String) : Bool
      first = text.byte_at?(0) || return false
      first.unsafe_chr.ascii_letter? && text.each_byte.all? { |byte| alphanumeric?(byte) || "+-.".to_slice.includes?(byte) }
    end

    # A path with an optional query. Raw UTF-8 is accepted, as it is common in
    # practice.
    def path_with_query?(text : String) : Bool
      {'/', '?'}.any? { |start| text.starts_with?(start) } && text.each_byte.all? { |byte| byte > 0x20 && !byte.unsafe_chr.in?('\u007f', '#', '<', '>', '`') }
    end

    private AUTHORITY = %r{\A(?:[-\w.~%!$&'()*+,;=:]*@)?(?:\[[0-9A-Fa-f:.]+\]|[-\w.~%!$&'()*+,;=]+)(?::([0-9]{0,5}))?\z}

    # Any authority RFC 3986 allows, including ones no request is sent to, as
    # with user information.
    def authority?(text : String) : Bool
      return false unless text.bytesize <= 4096 && text.ascii_only?
      match = text.match(AUTHORITY) || return false
      port = match[1]?
      port.nil? || port.empty? || port.to_i <= 65_535
    end

    # Whether a received request may name this server like that.
    def host?(text : String) : Bool
      authority?(text) && !text.includes?('@') && !text.ends_with?(':')
    end

    # Splits `host[:port]`. The host is lower-cased and an IPv6 address loses
    # its brackets. Returns nil for anything else, including user information.
    def split_authority(text : String) : {String, Int32?}?
      if text.starts_with?('[')
        host, bracket, rest = text[1..].partition(']')
        return nil if bracket.empty? || !::Socket::IPAddress.valid_v6?(host)
      else
        host = text.partition(':')[0]
        rest = text[host.size..]
        return nil unless host_name?(host)
      end
      return {host.downcase, nil} if rest.empty? || rest == ":"
      digits = rest.lchop?(':') || return nil
      return nil unless digits.size <= 5 && digits.each_char.all?(&.ascii_number?)
      port = digits.to_i
      port <= 65_535 ? {host.downcase, port} : nil
    end

    private def host_name?(text : String) : Bool
      return false if text.empty? || text.bytesize > 254
      text.each_byte.all? { |byte| alphanumeric?(byte) || "-._".to_slice.includes?(byte) } &&
        text.rchop('.').split('.').none?(&.empty?)
    end

    private def alphanumeric?(byte : UInt8) : Bool
      byte < 0x80 && byte.unsafe_chr.ascii_alphanumeric?
    end
  end
end
