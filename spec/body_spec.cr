require "./spec_helper"

describe H::Body do
  it "streams more than it holds, with trailers" do
    body = H::Body.new
    size = H::Body::CAPACITY * 3 + 7
    spawn do
      body.write(Bytes.new(size) { |index| (index % 251).to_u8 }).should be_true
      body.finish(H::Fields.from_list([{"x", "y".to_slice}]))
    end
    content = body.read_all
    content.size.should eq size
    content[size - 1].should eq (size - 1) % 251
    body.ended?.should be_true
    body.trailers.try(&.size).should eq 1
  end

  it "holds back a fast producer" do
    body = H::Body.new
    body.try_read(Bytes.new(1)).should be_nil
    body.read_ready?.should be_false
    body.room.should eq H::Body::CAPACITY
    body.try_write(Bytes.new(H::Body::CAPACITY + 1)).should eq H::Body::CAPACITY
    body.write_ready?.should be_false
    body.room.should eq 0
    body.try_write(Bytes.new(1)).should eq 0
    body.read(Bytes.new(10)).should eq 10
    body.room.should eq 10
  end

  it "enforces the length and the limit" do
    body = H::Body.new(length: 3_u64)
    http_error(:request_body_size) { body.write("long".to_slice) }.size.should eq 4
    http_error(:request_body_size) { body.read_all }

    body = H::Body.new(length: 3_u64, too_short: :response_incomplete)
    body.write("ab".to_slice)
    http_error(:response_incomplete) { body.finish }
    body.read(Bytes.new(9)).should eq 2
    http_error(:response_incomplete) { body.read(Bytes.new(9)) }

    body = H::Body.new(limit: 3_u64, too_long: :response_body_size)
    body.write("abc".to_slice)
    http_error(:response_body_size) { body.write("d".to_slice) }
  end

  it "tells both sides when the other is gone" do
    body = H::Body.new
    closed = false
    body.on_close { closed = true }
    body.write("abc".to_slice)
    body.close
    closed.should be_true
    body.write("abc".to_slice).should be_false
    body.read(Bytes.new(1)).should eq 0
    late = false
    body.on_close { late = true }
    late.should be_true

    body = H::Body.new
    spawn { body.fail(H::Error.new(:connection_terminated)) }
    http_error(:connection_terminated) { body.trailers }
    http_error(:connection_terminated) { body.write("a".to_slice) }
  end

  it "holds fixed content" do
    body = H::Body.of("héllo")
    body.length.should eq 6
    String.new(body.read_all).should eq "héllo"
    big = H::Body.of("x" * (H::Body::CAPACITY * 2))
    big.read_all.size.should eq H::Body::CAPACITY * 2
  end

  it "shows its content before it is taken" do
    body = H::Body.new(length: 5_u64)
    body.peek.should be_nil
    body.write("hello".to_slice)
    body.peek.should eq "hello".to_slice
    body.skip(2)
    body.length.should eq 3
    body.peek.should eq "llo".to_slice
    body.skip(3)
    body.peek.should be_nil
    body.finish
    body.peek.should eq Bytes.empty
  end

  it "makes others wait while somebody still has to take their part" do
    body = H::Body.of("hello")
    body.hold
    body.read_ready?.should be_false
    body.peek.should be_nil
    spawn { body.skip(4); body.release }
    body.length.should eq 1
    String.new(body.read_all).should eq "o"
  end

  it "lets the producer wait for demand" do
    body = H::Body.new
    demand = Channel(Bool).new(2)
    spawn { demand.send(body.wait_for_reader) }
    Fiber.yield
    select
    when demand.receive then fail "nobody asked yet"
    else
    end
    body.try_read(Bytes.new(1)).should be_nil
    demand.receive.should be_true
    body.close
    body.wait_for_reader.should be_false
  end

  it "can be restricted, but not beyond what was allowed" do
    body = H::Body.new(limit: 3_u64)
    body.restrict(9_u64)
    http_error(:request_body_size) { body.write("long".to_slice) }
    http_error(:request_body_size) { body.finish }
    body = H::Body.new
    body.restrict(3_u64)
    http_error(:request_body_size) { body.write("long".to_slice) }
  end
end
