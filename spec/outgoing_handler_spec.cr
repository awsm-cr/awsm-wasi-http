require "./spec_helper"

describe Awsm::Wasi::Http::OutgoingHandler do
  it "executes permitted requests via StubTransport for both 0.2 and 0.3 APIs" do
    stub = Awsm::Wasi::Http::StubTransport.new
    stub.stub("GET", "api.example.com", "/hello", status: 200_u16, body: "world")
    stub.stub("POST", "api.example.com", "/echo") do |req, _opts|
      Awsm::Wasi::Http::Transport::SendResult.ok(
        Awsm::Wasi::Http::IncomingResponse.new(
          status: 201_u16,
          body: Awsm::Wasi::Http::IncomingBody.from_bytes(req.body.bytes),
        )
      )
    end

    policy = Awsm::Wasi::Http::Policy.new(allowed_hosts: ["api.example.com"])
    handler = Awsm::Wasi::Http::OutgoingHandler.new(policy: policy, transport: stub)

    # WASI 0.2 future-based handle
    req1 = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://api.example.com/hello")
    resp1 = handler.handle(req1).await.unwrap
    resp1.status.should eq(200_u16)
    String.new(resp1.consume.read_all).should eq("world")

    # WASI 0.3 async stream-based handle_async
    req2 = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://api.example.com/echo", method: Awsm::Wasi::Http::Method.post)
    req2.body.write("streaming payload")
    req2.body.finish
    resp2 = handler.handle_async(req2).await.unwrap
    resp2.status.should eq(201_u16)
    String.new(resp2.consume.stream.collect_bytes).should eq("streaming payload")

    stub.recorded_requests.size.should eq(2)
  end

  it "rejects disallowed requests before touching the transport" do
    stub = Awsm::Wasi::Http::StubTransport.new
    policy = Awsm::Wasi::Http::Policy.new(allowed_hosts: ["api.example.com"])
    handler = Awsm::Wasi::Http::OutgoingHandler.new(policy: policy, transport: stub)

    blocked = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://127.0.0.1/secret")
    res = handler.handle(blocked).await
    res.err?.should be_true
    res.unwrap_err.kind.should eq(Awsm::Wasi::Http::ErrorCode::Kind::DestinationIpProhibited)
    stub.recorded_requests.empty?.should be_true
  end

  it "enforces RequestOptions timeout cooperatively" do
    slow_stub = Awsm::Wasi::Http::StubTransport.new do |_req, _opts|
      sleep 200.milliseconds
      Awsm::Wasi::Http::Transport::SendResult.ok(
        Awsm::Wasi::Http::IncomingResponse.new(status: 200_u16)
      )
    end

    handler = Awsm::Wasi::Http::OutgoingHandler.new(
      policy: Awsm::Wasi::Http::Policy.permissive,
      transport: slow_stub,
    )

    opts = Awsm::Wasi::Http::RequestOptions.new
    opts.first_byte_timeout = 20.milliseconds

    req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://api.example.com/slow")
    res = handler.handle_sync(req, opts)
    res.err?.should be_true
    res.unwrap_err.kind.should eq(Awsm::Wasi::Http::ErrorCode::Kind::HttpResponseTimeout)
  end

  it "handles concurrent requests safely under multi-threading" do
    stub = Awsm::Wasi::Http::StubTransport.new do |req, _opts|
      Awsm::Wasi::Http::Transport::SendResult.ok(
        Awsm::Wasi::Http::IncomingResponse.new(
          status: 200_u16,
          body: Awsm::Wasi::Http::IncomingBody.from_string("ok:#{req.path_with_query}"),
        )
      )
    end

    handler = Awsm::Wasi::Http::OutgoingHandler.new(
      policy: Awsm::Wasi::Http::Policy.new(allowed_hosts: ["api.example.com"]),
      transport: stub,
    )

    futures = (0...16).map do |i|
      req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://api.example.com/item/#{i}")
      handler.handle_async(req)
    end

    futures.each_with_index do |fut, i|
      resp = fut.await.unwrap
      String.new(resp.consume.read_all).should eq("ok:/item/#{i}")
    end
    stub.recorded_requests.size.should eq(16)
  end
end
