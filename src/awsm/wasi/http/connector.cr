require "openssl"
require "./deadline_io"
require "./policy"

module Awsm::WASI::HTTP
  # Opens connections to permitted targets.
  # :nodoc:
  class Connector
    # An open connection. *raw* carries deadlines, also when *io* is encrypted.
    record Connection, io : ::IO, raw : DeadlineIO, tls : Bool do
      def close : Nil
        raw.close
      rescue ::IO::Error
      end
    end

    def initialize(@policy : Policy, @network : VSock::TCP::Network, @tls : OpenSSL::SSL::Context::Client)
    end

    # Resolves the host once, and connects only to addresses that were checked.
    def connect(target : Policy::Target, limit : Time::Span) : Connection
      deadline = Time.instant + limit
      addresses = resolve(target, deadline)
      raise Error.new(:dns_error, "NXDOMAIN") if addresses.empty?
      permitted = addresses.select { |address| @policy.allows_address?(address) }
      raise Error.new(:destination_ip_prohibited) if permitted.empty?
      secure(target, open(permitted, deadline), deadline)
    end

    private def resolve(target : Policy::Target, deadline : Time::Instant) : Array(::Socket::IPAddress)
      if ::Socket::IPAddress.valid?(target.host)
        return [::Socket::IPAddress.new(target.host, target.port)]
      end
      result = Channel(Array(::Socket::IPAddress) | Exception).new(1)
      spawn(name: "awsm-http-resolve") do
        result.send(@network.provider.resolve(target.host))
      rescue ex
        result.send(ex)
      end
      select
      when answer = result.receive
        raise Error.new(:dns_error, cause: answer) if answer.is_a?(Exception)
        answer.map { |address| ::Socket::IPAddress.new(address.address, target.port) }
      when timeout(left(deadline, :dns_timeout))
        raise Error.new(:dns_timeout)
      end
    end

    private def open(addresses : Array(::Socket::IPAddress), deadline : Time::Instant) : DeadlineIO
      failure = Error.new(:destination_unavailable)
      addresses.each do |address|
        socket = @network.socket.new(address.family)
        begin
          socket.connect(address, left(deadline, :connection_timeout))
          return DeadlineIO.new(socket, @policy.between_bytes_timeout)
        rescue ex : ::IO::Error | VSock::Middleware::ConnectionDenied
          socket.close
          failure = connect_error(ex)
        end
      end
      raise failure
    end

    private def connect_error(ex : Exception) : Error
      kind = case ex
             when ::IO::TimeoutError                  then ErrorKind::ConnectionTimeout
             when VSock::Middleware::ConnectionDenied then ErrorKind::RequestDenied
             else
               case SystemError.wrap(ex).code
               when .connection_refused?                      then ErrorKind::ConnectionRefused
               when .timed_out?                               then ErrorKind::ConnectionTimeout
               when .host_unreachable?, .network_unreachable? then ErrorKind::DestinationIPUnroutable
               else                                                ErrorKind::DestinationUnavailable
               end
             end
      Error.new(kind, cause: ex)
    end

    private def secure(target : Policy::Target, raw : DeadlineIO, deadline : Time::Instant) : Connection
      return Connection.new(raw, raw, tls: false) unless target.tls
      raw.deadline = deadline
      begin
        Connection.new(OpenSSL::SSL::Socket::Client.new(raw, @tls, sync_close: true, hostname: target.host), raw, tls: true)
      rescue ex : ::IO::TimeoutError
        raise Error.new(:connection_timeout, cause: ex)
      rescue ex : OpenSSL::Error
        raw.close
        kind = ex.message.try(&.includes?("certificate verify failed")) ? ErrorKind::TLSCertificateError : ErrorKind::TLSProtocolError
        raise Error.new(kind, cause: ex)
      rescue ex : ::IO::Error
        raise Error.new(:tls_protocol_error, cause: ex)
      end
    rescue ex : Error
      raw.close
      raise ex
    end

    private def left(deadline : Time::Instant, kind : ErrorKind) : Time::Span
      left = deadline - Time.instant
      raise Error.new(kind) unless left.positive?
      left
    end
  end
end
