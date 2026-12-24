require "./spec_helper"

describe Awsm::Wasi::Http::LinkerExtension do
  it "registers wasi:http@0.2.0 and wasi:http@0.3.0 interfaces on ComponentLinker" do
    linker = Awsm::Component::ComponentLinker.new
    stub = Awsm::Wasi::Http::StubTransport.new
    stub.stub("GET", "api.example.com", "/v1/ping", status: 200_u16, body: "pong")

    state = Awsm::Wasi::Http::HostState.new(
      outgoing_handler: Awsm::Wasi::Http::OutgoingHandler.new(
        policy: Awsm::Wasi::Http::Policy.new(allowed_hosts: ["api.example.com"]),
        transport: stub,
      )
    )

    registry = Awsm::Wasi::Http.register(linker, state)

    linker.has?("wasi:http/types@0.2.0").should be_true
    linker.has?("wasi:http/outgoing-handler@0.2.0").should be_true
    linker.has?("wasi:http/types@0.3.0").should be_true
    linker.has?("wasi:http/handler@0.3.0").should be_true

    # Execute full WASI 0.2 outgoing request lifecycle via registered host functions
    fields_h = registry.call("wasi:http/types@0.2.0#[constructor]fields").as(UInt32)
    registry.call("wasi:http/types@0.2.0#[method]fields.append", [
      fields_h.as(Awsm::Wasi::Http::HostValue),
      "x-client".as(Awsm::Wasi::Http::HostValue),
      "awsm".to_slice.as(Awsm::Wasi::Http::HostValue),
    ])

    req_h = registry.call("wasi:http/types@0.2.0#[constructor]outgoing-request", [
      fields_h.as(Awsm::Wasi::Http::HostValue),
    ]).as(UInt32)
    registry.call("wasi:http/types@0.2.0#[method]outgoing-request.set-scheme", [
      req_h.as(Awsm::Wasi::Http::HostValue),
      Awsm::Wasi::Http::Scheme.https.as(Awsm::Wasi::Http::HostValue),
    ])
    registry.call("wasi:http/types@0.2.0#[method]outgoing-request.set-authority", [
      req_h.as(Awsm::Wasi::Http::HostValue),
      "api.example.com".as(Awsm::Wasi::Http::HostValue),
    ])
    registry.call("wasi:http/types@0.2.0#[method]outgoing-request.set-path-with-query", [
      req_h.as(Awsm::Wasi::Http::HostValue),
      "/v1/ping".as(Awsm::Wasi::Http::HostValue),
    ])

    fut_res = registry.call("wasi:http/outgoing-handler@0.2.0#handle", [
      req_h.as(Awsm::Wasi::Http::HostValue),
    ]).as(Awsm::WASI::Result(UInt32, Awsm::Wasi::Http::ErrorCode))
    fut_h = fut_res.unwrap

    resp_res = registry.call("wasi:http/types@0.2.0#[method]future-incoming-response.get", [
      fut_h.as(Awsm::Wasi::Http::HostValue),
    ]).as(Awsm::WASI::Result(UInt32, Awsm::Wasi::Http::ErrorCode))
    resp_h = resp_res.unwrap

    status = registry.call("wasi:http/types@0.2.0#[method]incoming-response.status", [
      resp_h.as(Awsm::Wasi::Http::HostValue),
    ]).as(UInt16)
    status.should eq(200_u16)

    body_h = registry.call("wasi:http/types@0.2.0#[method]incoming-response.consume", [
      resp_h.as(Awsm::Wasi::Http::HostValue),
    ]).as(UInt32)
    stream_h = registry.call("wasi:http/types@0.2.0#[method]incoming-body.stream", [
      body_h.as(Awsm::Wasi::Http::HostValue),
    ]).as(UInt32)
    input = state.input_streams.get!(stream_h)
    String.new(input.read(64_u64).unwrap).should eq("pong")
  end

  it "executes WASI 0.3 async handler through registered host functions" do
    linker = Awsm::Component::ComponentLinker.new
    stub = Awsm::Wasi::Http::StubTransport.new
    stub.stub("GET", "api.example.com", "/v3", status: 200_u16, body: "wasi-0.3")

    state = Awsm::Wasi::Http::HostState.new(
      outgoing_handler: Awsm::Wasi::Http::OutgoingHandler.new(
        policy: Awsm::Wasi::Http::Policy.new(allowed_hosts: ["api.example.com"]),
        transport: stub,
      )
    )
    registry = Awsm::Wasi::Http.register(linker, state)

    req_h = registry.call("wasi:http/types@0.3.0#[constructor]outgoing-request").as(UInt32)
    registry.call("wasi:http/types@0.3.0#[method]outgoing-request.set-scheme", [
      req_h.as(Awsm::Wasi::Http::HostValue),
      Awsm::Wasi::Http::Scheme.https.as(Awsm::Wasi::Http::HostValue),
    ])
    registry.call("wasi:http/types@0.3.0#[method]outgoing-request.set-authority", [
      req_h.as(Awsm::Wasi::Http::HostValue),
      "api.example.com".as(Awsm::Wasi::Http::HostValue),
    ])
    registry.call("wasi:http/types@0.3.0#[method]outgoing-request.set-path-with-query", [
      req_h.as(Awsm::Wasi::Http::HostValue),
      "/v3".as(Awsm::Wasi::Http::HostValue),
    ])

    resp_res = registry.call("wasi:http/handler@0.3.0#handle", [
      req_h.as(Awsm::Wasi::Http::HostValue),
    ]).as(Awsm::WASI::Result(UInt32, Awsm::Wasi::Http::ErrorCode))
    resp_h = resp_res.unwrap

    resp = state.incoming_responses.get!(resp_h)
    resp.status.should eq(200_u16)
    String.new(resp.consume.read_all).should eq("wasi-0.3")
  end
end
