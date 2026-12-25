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

  it "has limits of time and memory unless told otherwise" do
    handler = handler(SERVICE)
    handler.time_limit.should eq 30.seconds
    handler.memory_budget.not_nil!.maximum.should eq 2_u64 << 30
    handler.time_limit = nil
    handler.memory_budget = nil
    http_error(:request_denied) { handler.call(get("http://93.184.216.34/")) }
  end

  it "bounds the memory of all requests together" do
    handler = handler(PROXY)
    handler.time_limit = 1.second
    # Enough for one instance, whose memory has 64 KiB, but not for two.
    handler.memory_budget = budget = Awsm::Runtime::MemoryBudget.new(500_u64 << 10)
    ended = Channel(Exception?).new
    # The first one may end before the second begins if the machine is busy.
    refused = 10.times.any? do
      spawn do
        handler.call(get("http://a.test/", "SPIN"))
        ended.send(nil)
      rescue ex
        ended.send(ex)
      end
      while budget.used < 100_000
        sleep 1.millisecond
      end
      problem = begin
        handler.call(get("http://a.test/")).close
        nil
      rescue error
        error
      end
      ended.receive.should be_a(Awsm::Runtime::Interrupted)
      problem.try(&.message).to_s.includes?("budget")
    end
    refused.should be_true
    # What ended makes room again.
    handler.call(get("http://a.test/")).close
  end
end
