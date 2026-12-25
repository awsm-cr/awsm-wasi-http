require "./component_helper"

private FILTER = load_component({{ read_file("#{__DIR__}/components/filter.wat") }})

private def filter : H::ComponentFilter
  H::ComponentFilter.new(LINKER, FILTER)
end

private def eventually(& : -> Bool) : Nil
  deadline = Time.instant + 10.seconds
  until yield
    fail "it did not happen" if Time.instant > deadline
    sleep 1.millisecond
  end
end

describe H::ComponentFilter do
  it "forwards requests and changes responses, streaming both bodies" do
    body = H::Body.new
    response = filter.call(get("http://a.test/path", body: body)) do |request|
      request.path_with_query.should eq "/path"
      H::Response.new(200, body: request.body)
    end
    response.status.should eq 203
    body.write("ping".to_slice)
    buffer = Bytes.new(9)
    String.new(buffer[0, response.body.read(buffer)]).should eq "ping"
    body.finish
    response.body.read_all.should be_empty
    response.close
  end

  it "answers instead of the handler" do
    response = filter.call(get("http://a.test/", "HEAD")) { |_| fail "the request was forwarded" }
    response.status.should eq 204
    response.body.read_all.should be_empty
    response.body.trailers.should be_nil
    response.close
  end

  it "raises the errors of both phases" do
    http_error(:internal_error) { filter.call(get("http://a.test/", "POST")) { |_| fail "the request was forwarded" } }
    expect_raises(Awsm::Error::Trap, "unreachable") { filter.call(get("http://a.test/", "DELETE")) { |_| fail "the request was forwarded" } }
    origin = H::Response.new(500, body: H::Body.new)
    http_error(:internal_error) { filter.call(get("http://a.test/")) { |_| origin } }
    origin.transmission.finished?.should be_true
  end

  it "gives up on a request whose handler fails" do
    forwarded = nil
    expect_raises(Exception, "no luck") do
      filter.call(get("http://a.test/")) { |request| forwarded = request; raise "no luck" }
    end
    forwarded.not_nil!.transmission.finished?.should be_true
  end

  it "stops an instance that takes too long" do
    limited = filter
    limited.time_limit = 20.milliseconds
    limited.grace_period.should eq 5.seconds
    expect_raises(Awsm::Runtime::Interrupted) { limited.call(get("http://a.test/", "OPTIONS")) { |_| fail "the request was forwarded" } }
  end

  it "needs a component that filters" do
    expect_raises(Awsm::Component::LinkError, "does not export wasi:http/filter-handler") do
      H::ComponentFilter.new(LINKER, load_component("(component)")).call(get("http://a.test/")) { |_| H::Response.new }
    end
  end
end

describe H::ComponentRun do
  it "frees an instance early only if it has nothing left to pass on" do
    busy, idle = Array.new(2) { H::ComponentRun.new(Awsm::Runtime::ExecutionLimits.default, Awsm::WASI::Config.new, nil, nil) }
    passed_on, done = Channel(Nil).new, Awsm::WASI::Latch.new
    busy.host.transfer(busy.store) { passed_on.receive }
    {busy, idle}.each(&.finish_when_idle(done, 1.millisecond))
    eventually { idle.store.locked_down? }
    busy.store.locked_down?.should be_false
    done.open
    passed_on.send(nil)
    eventually { busy.store.locked_down? }
  end

  it "has limits of time and memory unless told otherwise" do
    filter = H::ComponentFilter.new(LINKER, load_component("(component)"))
    filter.time_limit.should eq 30.seconds
    filter.memory_budget.not_nil!.maximum.should eq 2_u64 << 30
    filter.memory_budget = Awsm::Runtime::MemoryBudget.new(0_u64)
    expect_raises(Awsm::Component::LinkError) { filter.call(get("http://a.test/")) { |_| H::Response.new } }
  end
end
