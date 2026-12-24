require "./spec_helper"
require "http/server"

describe Awsm::Wasi::Http::CrystalHandler do
  it "mounts a WASI IncomingHandler directly in Crystal HTTP::Server and serves DefaultTransport requests" do
    wasi_handler = Awsm::Wasi::Http::CrystalHandler.new do |req, outparam|
      body = String.new(req.consume.read_all)
      headers = Awsm::Wasi::Http::Fields.new
      headers.set_string("x-wasi-path", req.path_with_query || "/")
      outparam.set_response(
        Awsm::Wasi::Http::OutgoingResponse.text("served:#{req.method}:#{body}", status: 201_u16, headers: headers)
      )
    end

    server = HTTP::Server.new([wasi_handler])
    addr = server.bind_tcp("127.0.0.1", 0)
    spawn { server.listen }
    Fiber.yield

    begin
      outgoing = Awsm::Wasi::Http::OutgoingHandler.new(
        policy: Awsm::Wasi::Http::Policy.permissive,
        transport: Awsm::Wasi::Http::DefaultTransport.new,
      )

      req = Awsm::Wasi::Http::OutgoingRequest.from_uri(
        "http://127.0.0.1:#{addr.port}/greet?who=awsm",
        method: Awsm::Wasi::Http::Method.post,
      )
      req.body.write("hi")
      req.body.finish

      resp = outgoing.handle_sync(req).unwrap
      resp.status.should eq(201_u16)
      resp.headers.get_strings("x-wasi-path").should eq(["/greet?who=awsm"])
      String.new(resp.consume.read_all).should eq("served:POST:hi")
    ensure
      server.close
    end
  end

  it "maps ErrorCode failures from IncomingHandler to HTTP error status codes" do
    wasi_handler = Awsm::Wasi::Http::CrystalHandler.new do |_req, outparam|
      outparam.set_error(Awsm::Wasi::Http::ErrorCode.http_request_denied("forbidden by guest"))
    end

    req = HTTP::Request.new("GET", "/secret")
    io = IO::Memory.new
    resp = HTTP::Server::Response.new(io)
    ctx = HTTP::Server::Context.new(req, resp)
    wasi_handler.call(ctx)
    resp.close

    raw = io.to_s
    raw.should contain("HTTP/1.1 403 Forbidden")
    raw.should contain("forbidden by guest")
  end
end
