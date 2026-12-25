require "socket"
require "vsock"
require "./message"

module Awsm::WASI::HTTP
  # Decides which requests a guest may send. By default none: allow hosts first.
  #
  # ```
  # policy = Awsm::WASI::HTTP::Policy.new
  # policy.allowed_hosts = ["api.example.com", "*.trusted.org"]
  # ```
  #
  # Independently of hosts, addresses that are not globally reachable are
  # refused after name resolution unless *allow_private_networks* is set.
  class Policy
    # Host names, IP addresses or ranges, `*.domain` for subdomains, or `*`.
    property allowed_hosts : Array(String)

    # Like *allowed_hosts*, and taking precedence.
    property denied_hosts : Array(String) = [] of String

    # Ports that may be connected to; nil for all.
    property allowed_ports : Array(Int32)? = [80, 443]

    property allowed_schemes : Array(String) = ["http", "https"]
    property? allow_private_networks : Bool = false

    property max_request_body : UInt64 = 64_u64 << 20
    property max_response_body : UInt64 = 64_u64 << 20

    # Requests one client may have in progress.
    property max_connections : Int32 = 64

    # Longest waits for connecting (including name resolution and TLS), for the
    # response head, and for any single read or write.
    property connect_timeout : Time::Span = 30.seconds
    property first_byte_timeout : Time::Span = 60.seconds
    property between_bytes_timeout : Time::Span = 60.seconds

    def initialize(@allowed_hosts : Array(String) = [] of String)
    end

    # Where a permitted request goes.
    record Target, host : String, port : Int32, tls : Bool

    # Raises `Error` unless the request may be sent.
    def check(request : Request) : Target
      scheme = request.scheme || "https"
      raise Error.new(:protocol_error) unless scheme.in?("http", "https")
      raise Error.new(:request_denied) unless allowed_schemes.includes?(scheme)
      authority = request.authority || raise Error.new(:request_uri_invalid)
      host, port = Syntax.split_authority(authority) || raise Error.new(:request_uri_invalid)
      port ||= scheme == "https" ? 443 : 80
      raise Error.new(:request_method_invalid) if request.method == "CONNECT"
      raise Error.new(:request_denied) unless allows_host?(host) && allowed_ports.try(&.includes?(port)) != false
      Target.new(host, port, tls: scheme == "https")
    end

    def allows_host?(host : String) : Bool
      denied_hosts.none? { |pattern| matches?(pattern, host) } && allowed_hosts.any? { |pattern| matches?(pattern, host) }
    end

    def allows_address?(address : ::Socket::IPAddress) : Bool
      return false if denied_hosts.any? { |pattern| matches?(pattern, address.address) }
      allow_private_networks? || AddressRanges.global?(address.address)
    end

    # Neither a trailing dot nor another way to write an IP address makes a
    # different host.
    private def matches?(pattern : String, host : String) : Bool
      return true if pattern == "*"
      if address = VSock::Middleware::CanonicalIP.parse?(host)
        return VSock::Middleware::CIDR.parse?(pattern).try(&.matches?(address)) || false
      end
      name = host.downcase.rchop('.')
      pattern = pattern.downcase.rchop('.')
      suffix = pattern.lchop?("*") || return name == pattern
      suffix.starts_with?('.') && name.size > suffix.size && name.ends_with?(suffix)
    end
  end

  # :nodoc:
  # Tells globally reachable addresses from all others, after the IANA special
  # purpose registries.
  module AddressRanges
    IPV4 = ranges %w(
      0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24
      192.88.99.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4)

    # Within 2000::/3. 2001::/23 and 2002::/16 include tunnels to IPv4 addresses.
    IPV6 = ranges %w(2001::/23 2001:db8::/32 2002::/16 3fff::/20)

    IPV6_GLOBAL = ranges %w(2000::/3)

    private def self.ranges(list : Array(String)) : Array(VSock::Middleware::CIDR)
      list.map { |range| VSock::Middleware::CIDR.parse?(range) || raise ArgumentError.new(range) }
    end

    def self.global?(text : String) : Bool
      address = VSock::Middleware::CanonicalIP.parse?(text.partition('%')[0]) || return false
      return IPV4.none?(&.matches?(address)) if address.v4?
      IPV6_GLOBAL.any?(&.matches?(address)) && IPV6.none?(&.matches?(address))
    end
  end
end
