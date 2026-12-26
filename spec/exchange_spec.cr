require "./spec_helper"

private PUBLIC  = "93.184.216.34"
private PRIVATE = "10.0.0.1"

# An in-memory network whose name resolution the specs control.
private class Resolver < VSock::TCP::Providers::DelegatingProvider
  getter lookups = [] of String
  getter connections = [] of String

  def initialize(inner : VSock::TCP::Provider, &@answer : Int32 -> Array(String))
    super(inner)
  end

  def resolve(hostname : String) : Array(Socket::IPAddress)
    @lookups << hostname
    @answer.call(@lookups.size).map { |address| Socket::IPAddress.new(address, 0) }
  end

  def connect(addr : Socket::IPAddress, timeout : Time::Span?) : IO
    @connections << addr.address
    super
  end
end

# The hosts a.test and b.test on one in-memory network.
private class World
  getter memory : VSock::TCP::Network = VSock::TCP.memory
  getter policy : H::Policy = H::Policy.new(["*.test"])
  getter resolver : Resolver

  def initialize(addresses : Array(String) = [PUBLIC])
    @resolver = Resolver.new(@memory.provider) { addresses }
  end

  def initialize(&block : Int32 -> Array(String))
    @resolver = Resolver.new(@memory.provider, &block)
  end

  def client : H::Client
    H::Client.new(policy, VSock::TCP::Network.new(resolver))
  end

  # Serves with `H::Server`.
  def serve(&block : H::Request -> H::Response) : H::Server
    server = H::Server.new(memory.server.new(PUBLIC, 80), &block)
    spawn { server.listen }
    server
  end

  # Answers one connection with raw bytes after reading a request head, and
  # sends what it received to the channel.
  def answer(*parts : String, hold : Bool = false) : Channel(String)
    listener = memory.server.new(PUBLIC, 80)
    received = Channel(String).new(1)
    spawn do
      socket = listener.accept
      head = String.build do |io|
        while (line = socket.gets) && !line.empty?
          io << line << '\n'
        end
      end
      received.send(head)
      parts.each do |part|
        socket << part
        socket.flush
        sleep 5.milliseconds
      end
      sleep 5.seconds if hold
      socket.close
    rescue IO::Error
      # The client hung up first.
    end
    received
  end

  # Answers two TLS connections, whether the client trusts them or not.
  def answer_tls(key : String, certificate : String) : Nil
    context = OpenSSL::SSL::Context::Server.new
    context.certificate_chain = certificate
    context.private_key = key
    listener = memory.server.new(PUBLIC, 443)
    spawn do
      2.times do
        secure = OpenSSL::SSL::Socket::Server.new(listener.accept, context, sync_close: true)
        while (line = secure.gets) && !line.empty?
        end
        secure << "HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nsecret"
        secure.close
      rescue OpenSSL::SSL::Error | IO::Error
      end
    end
  end

  # Answers one connection with bytes as they are.
  def answer_garbage(port : Int32) : Nil
    listener = memory.server.new(PUBLIC, port)
    spawn do
      socket = listener.accept
      socket << "HTTP/1.1 400 Bad Request\r\n\r\n"
      socket.close
    end
  end
end

private def text(response : H::Response) : String
  String.new(response.body.read_all)
end

private def fields(*entries : {String, String}) : H::Fields
  H::Fields.from_list(entries.map { |name, value| {name, value.to_slice} }.to_a)
end

# Answers without a network.
private class Stub < H::Client
  def send(request : H::Request) : H::Response
    raise H::Error.new(:destination_not_found) if request.path_with_query == "/none"
    H::Response.new(200, body: H::Body.of(request.body.read_all)).tap { request.transmission.finish }
  end
end

describe H::Access do
  it "asks a client that answers itself, after its policy" do
    access = H::Access.new(Stub.new(H::Policy.new(["a.test"]), VSock::TCP.memory))
    request = get("http://a.test/", "POST", body: H::Body.of("ping"))
    text(access.send(request)).should eq "ping"
    request.transmission.wait.should be_nil

    {"http://a.test/none" => H::ErrorKind::DestinationNotFound, "http://b.test/" => H::ErrorKind::RequestDenied}.each do |url, kind|
      request = get(url, "POST", body: H::Body.of("ping"))
      http_error(kind) { access.send(request) }
      request.transmission.wait.try(&.kind).should eq kind
      request.body.write_ready?.should be_true
      request.body.room.should eq 0
    end
  end
end

describe H::Client do
  it "exchanges messages with a server, streaming both ways" do
    world = World.new
    world.serve do |request|
      {request.method, request.scheme, request.authority, request.path_with_query}.should eq({"POST", "http", "a.test", "/x?y=1"})
      request.headers.get("x-a").should eq ["1".to_slice, "2".to_slice]
      H::Response.new(201, fields({"x-b", "3"}), request.body)
    end
    body = H::Body.new
    request = get("http://a.test/x?y=1", "POST", fields({"x-a", "1"}, {"x-a", "2"}), body)
    response = world.client.send(request)
    response.status.should eq 201
    response.headers.get("x-b").should eq ["3".to_slice]

    # The first bytes come back before the last are sent.
    body.write("ping".to_slice)
    buffer = Bytes.new(100)
    String.new(buffer[0, response.body.read(buffer)]).should eq "ping"
    body.finish(fields({"x-sum", "42"}))
    text(response).should eq ""
    response.body.trailers.try(&.get("x-sum")).should eq ["42".to_slice]
    request.transmission.wait.should be_nil
  end

  it "sends an exact head" do
    world = World.new
    received = world.answer("HTTP/1.1 204 No Content\r\n\r\n")
    response = world.client.send(get("http://a.test?q"))
    received.receive.should eq "GET /?q HTTP/1.1\nHost: a.test\nConnection: close\n"
    response.status.should eq 204
    text(response).should eq ""
  end

  it "resolves once and connects to the checked address" do
    # The second answer would lead to a private address.
    world = World.new { |lookup| [lookup == 1 ? PUBLIC : PRIVATE] }
    world.answer("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
    text(world.client.send(get("http://a.test/"))).should eq "ok"
    world.resolver.lookups.should eq ["a.test"]
    world.resolver.connections.should eq [PUBLIC]
  end

  it "never connects to private addresses" do
    world = World.new([PRIVATE, "127.0.0.1", "::ffff:169.254.169.254"])
    http_error(:destination_ip_prohibited) { world.client.send(get("http://a.test/")) }
    world.policy.allowed_hosts = ["*"]
    {"10.0.0.1", "[::1]", "[::ffff:127.0.0.1]"}.each do |host|
      http_error(:destination_ip_prohibited) { world.client.send(get("http://#{host}/")) }
    end
    world.resolver.connections.should be_empty

    world = World.new([PRIVATE, PUBLIC])
    world.answer("HTTP/1.1 200 OK\r\n\r\n")
    world.client.send(get("http://a.test/")).status.should eq 200
    world.resolver.connections.should eq [PUBLIC]
  end

  it "reports failures before anything is sent" do
    world = World.new { |_| [] of String }
    request = get("http://a.test/")
    http_error(:dns_error) { world.client.send(request) }
    request.transmission.wait.try(&.kind).should eq H::ErrorKind::DNSError
    http_error(:connection_refused) { World.new.client.send(get("http://a.test/")) }
    http_error(:request_denied) { World.new.client.send(get("http://example.com/")) }
    http_error(:request_body_size) { World.new.client.send(get("http://a.test/", headers: fields({"content-length", "5"}))) }
    received = H::Fields.received(::HTTP::Headers{"Content-Length" => ["1", "2"]})
    http_error(:internal_error) { World.new.client.send(get("http://a.test/", headers: received)) }
  end

  it "checks requests without sending them" do
    client = World.new.client
    client.check(get("http://a.test/"))
    http_error(:request_denied) { client.check(get("http://example.com/")) }
    http_error(:request_body_size) { client.check(get("http://a.test/", headers: fields({"content-length", "5"}))) }
  end

  it "refuses malformed trailers" do
    world = World.new
    world.answer("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1\r\na\r\n0\r\nno colon\r\n\r\n")
    http_error(:protocol_error) { text(world.client.send(get("http://a.test/"))) }
  end

  it "recognizes a server that speaks another protocol by its first bytes" do
    world = World.new
    world.answer("\0\0\0\x04\0\0\0\0\0", hold: true)
    started = Time.instant
    http_error(:protocol_error) { world.client.send(get("http://a.test/")) }
    (Time.instant - started).should be < 2.seconds

    world = World.new
    world.answer("H", "TTP/1", ".1 200 OK\r\nContent-Length: 1\r\n\r\na")
    text(world.client.send(get("http://a.test/"))).should eq "a"
  end

  it "refuses responses whose end is ambiguous" do
    {
      "HTTP/1.1 200 OK\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\nab" => H::ErrorKind::ProtocolError,
      "HTTP/1.1 200 OK\r\nContent-Length: +1\r\n\r\na"                      => H::ErrorKind::ProtocolError,
      "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip, chunked\r\n\r\n"         => H::ErrorKind::ResponseTransferCoding,
      "HTTP/1.1 101 Switching Protocols\r\n\r\n"                            => H::ErrorKind::UpgradeFailed,
      "nonsense\r\n\r\n"                                                    => H::ErrorKind::ProtocolError,
      "HTTP/1.1 100 Continue\r\n\r\n" * 20                                  => H::ErrorKind::ProtocolError,
      ""                                                                    => H::ErrorKind::ConnectionTerminated,
    }.each do |answer, kind|
      world = World.new
      world.answer(answer)
      error = expect_raises(H::Error) { world.client.send(get("http://a.test/")) }
      {answer, error.kind}.should eq({answer, kind})
    end
  end

  it "follows the chunks of a response that announces lengths as well" do
    world = World.new
    world.answer("HTTP/1.1 200 OK\r\nContent-Length: 1\r\nContent-Length: 9\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nab\r\n0\r\n\r\n")
    response = world.client.send(get("http://a.test/"))
    response.headers.get("content-length").should eq ["1".to_slice, "9".to_slice]
    response.body.length.should be_nil
    text(response).should eq "ab"
  end

  it "skips interim responses" do
    world = World.new
    world.answer("HTTP/1.1 103 Early Hints\r\nLink: x\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\na")
    text(world.client.send(get("http://a.test/"))).should eq "a"
  end

  it "notices responses that are cut short" do
    {"Content-Length: 5\r\n\r\nab", "Transfer-Encoding: chunked\r\n\r\n5\r\nab"}.each do |rest|
      world = World.new
      world.answer("HTTP/1.1 200 OK\r\n#{rest}")
      http_error(:response_incomplete) { text(world.client.send(get("http://a.test/"))) }
    end
  end

  it "limits responses while they arrive" do
    world = World.new
    world.policy.max_response_body = 10
    world.answer("HTTP/1.1 200 OK\r\nContent-Length: 11\r\n\r\n")
    http_error(:response_body_size) { world.client.send(get("http://a.test/")) }

    world = World.new
    world.policy.max_response_body = 10
    world.answer("HTTP/1.1 200 OK\r\n\r\n", "x" * 6, "x" * 6, hold: true)
    http_error(:response_body_size) { text(world.client.send(get("http://a.test/"))) }

    world = World.new
    world.answer("HTTP/1.1 200 OK\r\nX: #{"x" * 100_000}\r\n\r\n")
    expect_raises(H::Error) { world.client.send(get("http://a.test/")) }
  end

  it "keeps compressed content as it is" do
    world = World.new
    world.answer("HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 3\r\n\r\nabc")
    response = world.client.send(get("http://a.test/"))
    response.headers.get("content-encoding").should eq ["gzip".to_slice]
    text(response).should eq "abc"
  end

  it "limits request bodies while they are sent" do
    world = World.new
    world.policy.max_request_body = 3
    http_error(:request_body_size) { world.client.send(get("http://a.test/", "POST", body: H::Body.of("long"))) }
  end

  it "gives up in time" do
    started = Time.instant
    world = World.new
    world.answer("", hold: true)
    request = get("http://a.test/")
    request.timeouts = H::Timeouts.new(first_byte: 30.milliseconds)
    http_error(:connection_read_timeout) { world.client.send(request) }

    # A trickle of bytes does not extend the deadline of the head.
    world = World.new
    world.answer("H", "T", "T", "P", "/", "1", ".", "1", " ", "2", hold: true)
    request = get("http://a.test/")
    request.timeouts = H::Timeouts.new(first_byte: 25.milliseconds)
    http_error(:connection_read_timeout) { world.client.send(request) }

    world = World.new
    world.answer("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nab", hold: true)
    request = get("http://a.test/")
    request.timeouts = H::Timeouts.new(between_bytes: 30.milliseconds)
    http_error(:connection_read_timeout) { text(world.client.send(request)) }

    world = World.new { |_| sleep 5.seconds; [PUBLIC] }
    request = get("http://a.test/")
    request.timeouts = H::Timeouts.new(connect: 30.milliseconds)
    http_error(:dns_timeout) { world.client.send(request) }
    (Time.instant - started).should be < 2.seconds
  end

  it "limits concurrent requests and frees them afterwards" do
    world = World.new
    world.policy.max_connections = 1
    client = world.client
    world.serve { |_| H::Response.new(200, body: H::Body.of("ok")) }
    first = client.send(get("http://a.test/"))
    http_error(:connection_limit_reached) { client.send(get("http://a.test/")) }
    first.body.close
    sleep 5.milliseconds
    text(client.send(get("http://a.test/"))).should eq "ok"
  end

  it "aborts when the request body fails" do
    world = World.new
    world.serve { |request| request.body.read_all; H::Response.new }
    body = H::Body.new
    body.write("partial".to_slice)
    spawn { sleep 5.milliseconds; body.fail(H::Error.new(:internal_error, "guest")) }
    request = get("http://a.test/", "POST", body: body)
    http_error(:internal_error) { world.client.send(request) }
    request.transmission.wait.try(&.kind).should eq H::ErrorKind::InternalError
  end

  it "verifies TLS certificates" do
    directory = File.tempname("awsm-tls")
    Dir.mkdir(directory)
    key, certificate = "#{directory}/key.pem", "#{directory}/cert.pem"
    begin
      Process.run("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", certificate,
                              "-days", "2", "-subj", "/CN=a.test", "-addext", "subjectAltName=DNS:a.test"]).success?.should be_true
      world = World.new
      world.answer_tls(key, certificate)
      http_error(:tls_certificate_error) { world.client.send(get("https://a.test/")) }

      trusting = OpenSSL::SSL::Context::Client.new
      trusting.ca_certificates = certificate
      client = H::Client.new(world.policy, VSock::TCP::Network.new(world.resolver), trusting)
      text(client.send(get("https://a.test/"))).should eq "secret"

      world = World.new
      world.answer_tls(key, certificate)
      client = H::Client.new(world.policy, VSock::TCP::Network.new(world.resolver), trusting)
      http_error(:tls_certificate_error) { client.send(get("https://b.test/")) }
    ensure
      File.delete?(key)
      File.delete?(certificate)
      Dir.delete(directory)
    end

    world = World.new
    world.answer_garbage(443)
    http_error(:tls_protocol_error) { world.client.send(get("https://a.test/")) }
  end
end

describe H::Server do
  # Sends raw bytes and returns everything that comes back.
  it "refuses malformed and ambiguous requests" do
    world = World.new
    calls = 0
    server = world.serve { |request| calls += 1; H::Response.new(200, body: H::Body.of(request.path_with_query.to_s)) }
    server.max_request_body = 5
    ask = ->(raw : String) do
      socket = world.memory.socket.new(PUBLIC, 80)
      socket << raw
      socket.flush
      socket.gets_to_end
    end
    {
      "GET / HTTP/1.1\r\n\r\n",
      "GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n",
      "GET / HTTP/1.1\r\nHost: a/b\r\n\r\n",
      "GET / HTTP/1.1\r\nHost: user@a\r\n\r\n",
      "GET http://user@a/ HTTP/1.1\r\nHost: a\r\n\r\n",
      "POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n",
      "POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\nab",
      "nonsense\r\n\r\n",
    }.each { |raw| {raw, ask.call(raw).lines.first?}.should eq({raw, "HTTP/1.1 400 Bad Request"}) }
    ask.call("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 6\r\n\r\nabcdef").should start_with "HTTP/1.1 413 "
    calls.should eq 0

    ask.call("GET http://a.test/x?y HTTP/1.1\r\nHost: b\r\n\r\n").should eq "HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 4\r\n\r\n/x?y"
    ask.call("HEAD /x HTTP/1.1\r\nHost: b\r\n\r\n").should eq "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n"
    ask.call("POST /x HTTP/1.1\r\nHost: b\r\nExpect: 100-continue\r\nContent-Length: 1\r\n\r\na").should start_with "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK"
    server.local_address.address.should eq PUBLIC
    server.max_connections.should eq 256
    server.close
  end

  it "sends interim responses before the final one" do
    world = World.new
    failures = [] of H::ErrorKind
    server = world.serve do |request|
      {101, 200, 99}.each { |status| failures << expect_raises(H::Error) { request.inform(status) }.kind }
      request.inform(103, fields({"link", "x"}))
      H::Response.new(204)
    end
    socket = world.memory.socket.new(PUBLIC, 80)
    socket << "GET / HTTP/1.1\r\nHost: a\r\n\r\n"
    socket.flush
    socket.gets_to_end.should start_with "HTTP/1.1 103 \r\nlink: x\r\n\r\nHTTP/1.1 204 No Content\r\n"
    failures.should eq [H::ErrorKind::InternalError, H::ErrorKind::ProtocolError, H::ErrorKind::ProtocolError]
    server.close
    http_error(:internal_error) { get("http://a.test/").inform(103) }
  end

  it "tells the author of an interim response that it cannot be the last" do
    world = World.new
    transmission = nil
    world.serve { |_| H::Response.new(103).tap { |response| transmission = response.transmission } }
    world.client.send(get("http://a.test/")).status.should eq 500
    transmission.not_nil!.wait.not_nil!.kind.should eq H::ErrorKind::ProtocolError
  end

  it "does not disguise a failed response as a complete one" do
    world = World.new
    failure = nil
    world.serve do |request|
      raise "bug" if request.path_with_query == "/raise"
      next H::Response.new(200, fields({"content-length", "9"}), H::Body.of("a")) if request.path_with_query == "/length"
      body = H::Body.new
      body.write("partial".to_slice)
      spawn { sleep 5.milliseconds; body.fail(H::Error.new(:internal_error)) }
      response = H::Response.new(200, body: body)
      spawn { failure = response.transmission.wait }
      response
    end
    client = world.client
    http_error(:response_incomplete) { text(client.send(get("http://a.test/"))) }
    sleep 5.milliseconds
    failure.try(&.kind).should eq H::ErrorKind::InternalError
    client.send(get("http://a.test/raise")).status.should eq 500
    client.send(get("http://a.test/length")).status.should eq 500
  end

  it "drops clients that send their head too slowly" do
    world = World.new
    server = world.serve { |_| H::Response.new }
    server.head_timeout = 20.milliseconds
    server.idle_timeout = 1.second
    socket = world.memory.socket.new(PUBLIC, 80)
    socket << "GET / HT"
    socket.flush
    started = Time.instant
    socket.gets_to_end.should eq ""
    (Time.instant - started).should be < 1.second
  end

  it "drops clients that send or receive too slowly" do
    world = World.new
    outcomes = Channel(H::Error?).new
    server = world.serve do |request|
      request.body.read_all
      outcomes.send(nil)
      H::Response.new
    rescue ex : H::Error
      outcomes.send(ex)
      H::Response.new
    end
    server.minimum_rate.should eq 240
    # Every byte comes in time, but earns next to nothing.
    server.idle_timeout = 200.milliseconds
    server.minimum_rate = 1_000_000
    socket = world.memory.socket.new(PUBLIC, 80)
    socket << "POST / HTTP/1.1\r\nHost: a.test\r\nContent-Length: 100000\r\n\r\n"
    spawn do
      loop do
        socket << "a"
        socket.flush
        sleep 5.milliseconds
      end
    rescue IO::Error
    end
    outcomes.receive.should be_a(H::Error)
    socket.close

    # Somebody who reads as slowly does not get everything.
    server = H::Server.new(world.memory.server.new(PUBLIC, 81)) { |_| H::Response.new(200, body: H::Body.of("a" * 10_000_000)) }
    server.idle_timeout = 200.milliseconds
    server.minimum_rate = 1_000_000_000
    spawn { server.listen }
    socket = world.memory.socket.new(PUBLIC, 81)
    socket << "GET / HTTP/1.1\r\nHost: a.test\r\n\r\n"
    socket.flush
    received = 0
    buffer = Bytes.new(1000)
    while (count = (socket.read(buffer) rescue 0)) > 0
      received += count
      sleep 1.millisecond
    end
    received.should be < 10_000_000
  end

  it "serves fast clients for longer than a slow one may keep it waiting" do
    world = World.new
    server = world.serve { |request| H::Response.new(200, body: request.body) }
    server.idle_timeout = 5.seconds
    content = "a" * 3_000_000
    text(world.client.send(get("http://a.test/", "POST", body: H::Body.of(content)))).size.should eq content.size
  end
end
