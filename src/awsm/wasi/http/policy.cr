require "socket"
require "uri"
require "./types/request"
require "./types/error_code"

module Awsm::Wasi::Http
  # Sandbox security policy governing outgoing WASI HTTP requests.
  #
  # Enforces host allowlists/denylists (exact and wildcard suffix patterns like
  # `"*.example.com"`), port and scheme restrictions, SSRF protection against
  # private/loopback/link-local IP addresses, and request/response header and body
  # size limits.
  #
  # ```
  # policy = Awsm::Wasi::Http::Policy.new(
  #   allowed_hosts: ["api.example.com", "*.trusted.org"],
  #   allowed_ports: [443],
  #   allowed_schemes: ["https"],
  #   allow_private_ips: false,
  # )
  # ```
  class Policy
    # Default allowed TCP ports (`80` and `443`).
    DEFAULT_ALLOWED_PORTS = [80, 443]

    # Default allowed URI schemes (`"http"` and `"https"`).
    DEFAULT_ALLOWED_SCHEMES = ["http", "https"]

    # Default maximum outgoing request body size (10 MiB).
    DEFAULT_MAX_REQUEST_BODY_BYTES = 10_u64 * 1024 * 1024

    # Default maximum incoming response body size (50 MiB).
    DEFAULT_MAX_RESPONSE_BODY_BYTES = 50_u64 * 1024 * 1024

    # Default maximum number of headers allowed on requests or responses.
    DEFAULT_MAX_HEADERS = 128

    # Default maximum total header section size in bytes (64 KiB).
    DEFAULT_MAX_HEADER_BYTES = 64 * 1024

    # Optional host allowlist (`nil` allows any non-denied host; an array restricts
    # requests to exact matches or wildcard suffixes like `"*.example.com"`).
    property allowed_hosts : Array(String)?

    # Host denylist (exact matches or wildcard suffixes like `"*.internal.local"`).
    # Denylist entries always take precedence over `allowed_hosts`.
    property denied_hosts : Array(String)

    # Allowed destination TCP ports (defaults to `[80, 443]`). `nil` allows any port.
    property allowed_ports : Array(Int32)?

    # Allowed lowercase URI schemes (defaults to `["http", "https"]`).
    property allowed_schemes : Array(String)

    # When `false` (the default), blocks requests targeting loopback, RFC 1918
    # private, link-local, CGNAT, multicast, unspecified, or `localhost` addresses.
    property allow_private_ips : Bool

    # Maximum outgoing request body size in bytes.
    property max_request_body_bytes : UInt64

    # Maximum incoming response body size in bytes.
    property max_response_body_bytes : UInt64

    # Maximum number of headers allowed.
    property max_headers : Int32

    # Maximum total header section size in bytes.
    property max_header_bytes : Int32

    # Creates a new sandbox `Policy` with secure defaults.
    #
    # ```
    # policy = Awsm::Wasi::Http::Policy.new(
    #   allowed_hosts: ["*.example.com"],
    #   allow_private_ips: false,
    # )
    # ```
    def initialize(
      @allowed_hosts : Array(String)? = nil,
      @denied_hosts : Array(String) = [] of String,
      @allowed_ports : Array(Int32)? = DEFAULT_ALLOWED_PORTS.dup,
      @allowed_schemes : Array(String) = DEFAULT_ALLOWED_SCHEMES.dup,
      @allow_private_ips : Bool = false,
      @max_request_body_bytes : UInt64 = DEFAULT_MAX_REQUEST_BODY_BYTES,
      @max_response_body_bytes : UInt64 = DEFAULT_MAX_RESPONSE_BODY_BYTES,
      @max_headers : Int32 = DEFAULT_MAX_HEADERS,
      @max_header_bytes : Int32 = DEFAULT_MAX_HEADER_BYTES,
    )
    end

    # Returns a permissive `Policy` suitable for local development and testing
    # (allows private IPs and any port).
    #
    # ```
    # policy = Awsm::Wasi::Http::Policy.permissive
    # policy.allow_private_ips # => true
    # ```
    def self.permissive : self
      new(
        allowed_hosts: nil,
        denied_hosts: [] of String,
        allowed_ports: nil,
        allowed_schemes: ["http", "https"],
        allow_private_ips: true,
      )
    end

    # Returns a deny-all `Policy` that rejects every outgoing HTTP request.
    #
    # ```
    # policy = Awsm::Wasi::Http::Policy.deny_all
    # ```
    def self.deny_all : self
      new(allowed_hosts: [] of String)
    end

    # Validates an `OutgoingRequest` against this policy before any network I/O.
    #
    # Returns `nil` if the request is permitted, or an `ErrorCode` describing the
    # policy violation.
    #
    # ```
    # policy = Awsm::Wasi::Http::Policy.new(allowed_hosts: ["api.example.com"])
    # req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://evil.example.net/")
    # err = policy.validate_request(req)
    # err.not_nil!.kind # => Awsm::Wasi::Http::ErrorCode::Kind::HttpRequestDenied
    # ```
    def validate_request(request : OutgoingRequest) : ErrorCode?
      scheme = request.scheme
      return ErrorCode.http_request_uri_invalid("Missing URI scheme") unless scheme

      scheme_str = scheme.to_s.downcase
      unless @allowed_schemes.any? { |s| s.downcase == scheme_str }
        return ErrorCode.http_request_denied("Scheme '#{scheme_str}' is not allowed by policy")
      end

      authority = request.authority
      return ErrorCode.http_request_uri_invalid("Missing request authority") if authority.nil? || authority.empty?

      uri = begin
        request.uri
      rescue ex : HttpError
        return ex.error_code
      end

      host = uri.host
      return ErrorCode.http_request_uri_invalid("Missing host in authority") if host.nil? || host.empty?

      port = uri.port || scheme.default_port
      if ports = @allowed_ports
        if port.nil? || !ports.includes?(port)
          return ErrorCode.http_request_denied("Port #{port.inspect} is not allowed by policy")
        end
      end

      if !@allow_private_ips && Policy.private_host?(host)
        return ErrorCode.destination_ip_prohibited("Host '#{host}' resolves to a private or loopback address")
      end

      unless host_allowed?(host)
        return ErrorCode.http_request_denied("Host '#{host}' is not allowed by policy")
      end

      if request.headers.size > @max_headers || request.headers.total_bytes > @max_header_bytes
        return ErrorCode.http_request_header_section_size(request.headers.total_bytes.to_u32)
      end

      body_size = request.body.size.to_u64
      if body_size > @max_request_body_bytes
        return ErrorCode.http_request_body_size(body_size)
      end

      nil
    end

    # Validates a DNS-resolved IP address string against SSRF private-IP rules.
    #
    # Returns `nil` if permitted, or `ErrorCode::Kind::DestinationIpProhibited` if
    # `allow_private_ips` is `false` and `ip` falls in a private/loopback/link-local range.
    #
    # ```
    # policy = Awsm::Wasi::Http::Policy.new(allow_private_ips: false)
    # policy.validate_resolved_ip("169.254.169.254").not_nil!.kind
    # # => Awsm::Wasi::Http::ErrorCode::Kind::DestinationIpProhibited
    # ```
    def validate_resolved_ip(ip : String) : ErrorCode?
      return nil if @allow_private_ips
      if Policy.private_ip?(ip)
        ErrorCode.destination_ip_prohibited("Resolved IP '#{ip}' is prohibited by sandbox policy")
      else
        nil
      end
    end

    # Checks whether `host` matches the configured `allowed_hosts` and `denied_hosts`.
    #
    # ```
    # policy = Awsm::Wasi::Http::Policy.new(
    #   allowed_hosts: ["*.example.com"],
    #   denied_hosts: ["secret.example.com"],
    # )
    # policy.host_allowed?("api.example.com")    # => true
    # policy.host_allowed?("secret.example.com") # => false
    # ```
    def host_allowed?(host : String) : Bool
      normalized = strip_ipv6_brackets(host).downcase
      return false if @denied_hosts.any? { |pat| Policy.host_matches?(normalized, pat) }

      if allow = @allowed_hosts
        return false if allow.empty?
        allow.any? { |pat| Policy.host_matches?(normalized, pat) }
      else
        true
      end
    end

    # Returns `true` if `host` matches `pattern` (exact case-insensitive match or
    # wildcard suffix like `"*.example.com"`).
    #
    # A wildcard pattern `"*.example.com"` matches `"api.example.com"` and
    # `"a.b.example.com"`, but does NOT match the apex `"example.com"` or `"notexample.com"`.
    #
    # ```
    # Awsm::Wasi::Http::Policy.host_matches?("api.example.com", "*.example.com") # => true
    # Awsm::Wasi::Http::Policy.host_matches?("example.com", "*.example.com")     # => false
    # ```
    def self.host_matches?(host : String, pattern : String) : Bool
      h = host.downcase
      p = pattern.downcase
      return true if h == p
      if p.starts_with?("*.")
        suffix = p[1..] # ".example.com"
        return h.ends_with?(suffix) && h.bytesize > suffix.bytesize
      end
      false
    end

    # Returns `true` if `host` is `"localhost"`, ends with `".localhost"`, or is a
    # private/loopback/link-local IP literal.
    #
    # ```
    # Awsm::Wasi::Http::Policy.private_host?("localhost")   # => true
    # Awsm::Wasi::Http::Policy.private_host?("127.0.0.1")   # => true
    # Awsm::Wasi::Http::Policy.private_host?("example.com") # => false
    # ```
    def self.private_host?(host : String) : Bool
      clean = host.strip
      clean = clean[1..-2] if clean.starts_with?('[') && clean.ends_with?(']')
      down = clean.downcase
      return true if down == "localhost" || down.ends_with?(".localhost")
      private_ip?(clean)
    end

    # Returns `true` if `ip` is an IPv4 or IPv6 literal in a non-public range
    # (loopback, RFC 1918 private, link-local / cloud metadata `169.254.0.0/16`,
    # CGNAT `100.64.0.0/10`, unspecified, multicast, reserved, IPv6 ULA/link-local,
    # or IPv4-mapped IPv6 targeting a private IPv4 address).
    #
    # ```
    # Awsm::Wasi::Http::Policy.private_ip?("10.0.0.1")        # => true
    # Awsm::Wasi::Http::Policy.private_ip?("169.254.169.254") # => true
    # Awsm::Wasi::Http::Policy.private_ip?("::1")             # => true
    # Awsm::Wasi::Http::Policy.private_ip?("93.184.216.34")   # => false
    # ```
    def self.private_ip?(ip : String) : Bool
      clean = ip.strip
      clean = clean[1..-2] if clean.starts_with?('[') && clean.ends_with?(']')
      # Strip IPv6 zone ID (e.g., fe80::1%en0)
      if idx = clean.index('%')
        clean = clean[0...idx]
      end

      if ipv4 = parse_ipv4(clean)
        return private_ipv4?(ipv4)
      end

      if ipv6 = parse_ipv6(clean)
        return private_ipv6?(ipv6)
      end

      false
    end

    private def strip_ipv6_brackets(host : String) : String
      if host.starts_with?('[') && host.ends_with?(']')
        host[1..-2]
      else
        host
      end
    end

    private def self.parse_ipv4(str : String) : StaticArray(UInt8, 4)?
      parts = str.split('.')
      return nil unless parts.size == 4
      octets = StaticArray(UInt8, 4).new(0_u8)
      parts.each_with_index do |part, idx|
        return nil if part.empty? || part.size > 3
        return nil unless part.each_char.all?(&.ascii_number?)
        val = part.to_i?
        return nil if val.nil? || val < 0 || val > 255
        octets[idx] = val.to_u8
      end
      octets
    end

    private def self.private_ipv4?(o : StaticArray(UInt8, 4)) : Bool
      a, b = o[0], o[1]
      return true if a == 0_u8                             # 0.0.0.0/8 (unspecified)
      return true if a == 10_u8                            # 10.0.0.0/8 (RFC 1918)
      return true if a == 100_u8 && b >= 64_u8 && b <= 127 # 100.64.0.0/10 (CGNAT)
      return true if a == 127_u8                           # 127.0.0.0/8 (loopback)
      return true if a == 169_u8 && b == 254_u8            # 169.254.0.0/16 (link-local / metadata)
      return true if a == 172_u8 && b >= 16_u8 && b <= 31  # 172.16.0.0/12 (RFC 1918)
      return true if a == 192_u8 && b == 168_u8            # 192.168.0.0/16 (RFC 1918)
      return true if a >= 224_u8                           # 224.0.0.0/4 multicast + 240.0.0.0/4 reserved
      false
    end

    private def self.parse_ipv6(str : String) : StaticArray(UInt16, 8)?
      return nil unless str.includes?(':')
      # Handle IPv4-mapped suffix like ::ffff:127.0.0.1
      work = str
      if last_colon = work.rindex(':')
        tail = work[(last_colon + 1)..]
        if tail.includes?('.')
          v4 = parse_ipv4(tail)
          return nil unless v4
          hi = ((v4[0].to_u16 << 8) | v4[1].to_u16).to_s(16)
          lo = ((v4[2].to_u16 << 8) | v4[3].to_u16).to_s(16)
          work = "#{work[0..last_colon]}#{hi}:#{lo}"
        end
      end

      groups = StaticArray(UInt16, 8).new(0_u16)
      if work.includes?("::")
        halves = work.split("::")
        return nil unless halves.size == 2
        left = halves[0].empty? ? [] of String : halves[0].split(':')
        right = halves[1].empty? ? [] of String : halves[1].split(':')
        return nil if left.size + right.size > 7
        left.each_with_index do |g, i|
          val = g.to_u16?(16)
          return nil unless val
          groups[i] = val
        end
        offset = 8 - right.size
        right.each_with_index do |g, i|
          val = g.to_u16?(16)
          return nil unless val
          groups[offset + i] = val
        end
      else
        parts = work.split(':')
        return nil unless parts.size == 8
        parts.each_with_index do |g, i|
          val = g.to_u16?(16)
          return nil unless val
          groups[i] = val
        end
      end
      groups
    end

    private def self.private_ipv6?(g : StaticArray(UInt16, 8)) : Bool
      # :: (unspecified) and ::1 (loopback)
      all_zero_prefix = g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0 && g[5] == 0
      return true if all_zero_prefix && g[6] == 0 && (g[7] == 0 || g[7] == 1)

      # IPv4-mapped IPv6 ::ffff:0:0/96
      if g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0 && g[5] == 0xffff_u16
        v4 = StaticArray(UInt8, 4).new(0_u8)
        v4[0] = (g[6] >> 8).to_u8
        v4[1] = (g[6] & 0xff).to_u8
        v4[2] = (g[7] >> 8).to_u8
        v4[3] = (g[7] & 0xff).to_u8
        return private_ipv4?(v4)
      end

      # fc00::/7 (Unique Local Address)
      return true if (g[0] & 0xfe00_u16) == 0xfc00_u16
      # fe80::/10 (Link-Local)
      return true if (g[0] & 0xffc0_u16) == 0xfe80_u16
      # ff00::/8 (Multicast)
      return true if (g[0] & 0xff00_u16) == 0xff00_u16

      false
    end
  end
end
