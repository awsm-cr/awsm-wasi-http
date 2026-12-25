require "./component_helper"

private SERVICE = load_component({{ read_file("#{__DIR__}/components/service.wat") }})
private PROXY   = load_component({{ read_file("#{__DIR__}/components/proxy.wat") }})

private def handler(component : Awsm::Component::CompiledComponent, client : H::Client? = nil) : H::ComponentHandler
  H::ComponentHandler.new(LINKER, component, client: client)
end

describe H::ComponentHandler do
  it "answers with a component of WASI 0.3, streaming both ways" do
    client = with_client { |request| H::Response.new(201, body: request.body) }
    body = H::Body.new
    response = handler(SERVICE, client).call(get("http://93.184.216.34/", "POST", body: body))
    response.status.should eq 201
    body.write("ping".to_slice)
    buffer = Bytes.new(9)
    String.new(buffer[0, response.body.read(buffer)]).should eq "ping"
    body.finish
    response.body.read_all.should be_empty
    response.close
  end

  it "raises the error a component reports" do
    http_error(:request_denied) { handler(SERVICE).call(get("http://93.184.216.34/")) }
  end

  it "answers with a component of WASI 0.2" do
    response = handler(PROXY).call(get("http://a.test/"))
    response.status.should eq 202
    response.body.read_all.should be_empty
    response.close
  end

  it "reports components that give no answer" do
    expect_raises(H::Error) { handler(PROXY).call(get("http://a.test/", "HEAD")) }
    expect_raises(Awsm::Error::Trap, "unreachable") { handler(PROXY).call(get("http://a.test/", "POST")) }
  end

  it "stops a component that takes too long" do
    client = with_client { |_| sleep 5.seconds; H::Response.new }
    slow = handler(SERVICE, client)
    slow.time_limit = 20.milliseconds
    slow.grace_period.should eq 5.seconds
    started = Time.instant
    expect_raises(Awsm::Component::LockedDown) { slow.call(get("http://93.184.216.34/")) }
    (Time.instant - started).should be < 2.seconds
  end

  it "stops a component that only computes, and frees the processor" do
    spinning = handler(PROXY)
    spinning.time_limit = 20.milliseconds
    expect_raises(Awsm::Runtime::Interrupted) { spinning.call(get("http://a.test/", "SPIN")) }
    before = Process.times
    sleep 200.milliseconds
    after = Process.times
    (after.utime + after.stime - before.utime - before.stime).should be < 0.1
  end

  it "needs a component that handles requests" do
    expect_raises(Awsm::Component::LinkError, "does not export wasi:http/handler") { handler(load_component("(component)")).call(get("http://a.test/")) }
  end
end
