require "./spec_helper"

private class TestEchoIncomingHandler
  include Awsm::Wasi::Http::IncomingHandler

  def handle(request : Awsm::Wasi::Http::IncomingRequest, response_out : Awsm::Wasi::Http::ResponseOutparam) : Nil
    body = String.new(request.consume.read_all)
    headers = Awsm::Wasi::Http::Fields.new
    headers.set_string("x-echo-method", request.method.to_s)
    response_out.set_response(
      Awsm::Wasi::Http::OutgoingResponse.text("echo:#{body}", status: 200_u16, headers: headers)
    )
  end
end

describe Awsm::Wasi::Http::IncomingHandler do
  it "invokes a custom IncomingHandler and delivers the response via ResponseOutparam" do
    handler = TestEchoIncomingHandler.new
    req = Awsm::Wasi::Http::IncomingRequest.new(
      method: Awsm::Wasi::Http::Method.post,
      path_with_query: "/echo",
      body: Awsm::Wasi::Http::IncomingBody.from_string("hello"),
    )
    outparam = Awsm::Wasi::Http::ResponseOutparam.new
    handler.handle(req, outparam)

    resp = outparam.await.unwrap
    resp.status.should eq(200_u16)
    resp.headers.get_strings("x-echo-method").should eq(["POST"])
    String.new(resp.body.bytes).should eq("echo:hello")
  end

  it "supports ProcIncomingHandler" do
    handler = Awsm::Wasi::Http::ProcIncomingHandler.new do |req, outparam|
      outparam.set_response(Awsm::Wasi::Http::OutgoingResponse.json(%({"path":"#{req.path_with_query}"})))
    end

    req = Awsm::Wasi::Http::IncomingRequest.new(path_with_query: "/health")
    outparam = Awsm::Wasi::Http::ResponseOutparam.new
    handler.handle(req, outparam)

    resp = outparam.await.unwrap
    resp.headers.get_strings("content-type").should eq(["application/json; charset=utf-8"])
    String.new(resp.body.bytes).should eq(%({"path":"/health"}))
  end
end
