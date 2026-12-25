require "./spec_helper"

describe H::Fields do
  it "keeps order, and the case of the first use" do
    fields = H::Fields.from_list([{"A", "1".to_slice}, {"b", "2".to_slice}])
    fields.append("a", "3".to_slice)
    fields.to_a.should eq [{"A", "1".to_slice}, {"b", "2".to_slice}, {"A", "3".to_slice}]
    fields.get("a").should eq ["1".to_slice, "3".to_slice]
    fields.has?("B").should be_true
    fields.set("A", ["4".to_slice])
    fields.to_a.should eq [{"b", "2".to_slice}, {"A", "4".to_slice}]
    fields.delete("B").should eq ["2".to_slice]
    fields.delete("B").should be_empty
    fields.size.should eq 1
  end

  it "rejects invalid names and values" do
    fields = H::Fields.new
    {"", "a b", "a:", "a\r\nb", "voilà", "a\0"}.each do |name|
      field_error(:invalid_syntax) { fields.append(name, "x".to_slice) }
      field_error(:invalid_syntax) { fields.set(name, ["x".to_slice]) }
      field_error(:invalid_syntax) { fields.delete(name) }
    end
    {"a\r\nHost: evil", "\n", "\0", "\u007f"}.each do |value|
      field_error(:invalid_syntax) { fields.append("a", value.to_slice) }
      field_error(:invalid_syntax) { fields.set("a", [value.to_slice]) }
    end
    fields.append("a", Bytes[0xff, 0x09, 0x20])
    fields.size.should eq 1
  end

  it "forbids names the host controls" do
    H::Fields::FORBIDDEN.each do |name|
      field_error(:forbidden) { H::Fields.new.append(name.upcase, "x".to_slice) }
      field_error(:forbidden) { H::Fields.new.set(name, ["x".to_slice]) }
    end
  end

  it "limits the count and size" do
    fields = H::Fields.new
    H::Fields::MAX_COUNT.times { fields.append("a", "".to_slice) }
    field_error(:size_exceeded) { fields.append("a", "".to_slice) }
    field_error(:size_exceeded) { fields.set("a", Array.new(H::Fields::MAX_COUNT + 1, Bytes.empty)) }
    fields = H::Fields.new
    fields.append("a", Bytes.new(H::Fields::MAX_BYTES - 1, 'x'.ord.to_u8))
    field_error(:size_exceeded) { fields.append("b", "".to_slice) }
    fields.delete("a")
    fields.append("b", "".to_slice)
    field_error(:size_exceeded) { fields.set("b", [Bytes.new(H::Fields::MAX_BYTES, 'x'.ord.to_u8)]) }
  end

  it "cannot be changed once frozen, but copied" do
    fields = H::Fields.from_list([{"a", "1".to_slice}]).freeze
    fields.frozen?.should be_true
    field_error(:immutable) { fields.append("a", "2".to_slice) }
    field_error(:immutable) { fields.set("a", ["2".to_slice]) }
    field_error(:immutable) { fields.delete("a") }
    copy = fields.clone
    copy.append("b", "2".to_slice)
    fields.size.should eq 1
  end

  it "drops forbidden received headers" do
    fields = H::Fields.received(::HTTP::Headers{"Host" => "a", "Transfer-Encoding" => "chunked", "X" => ["1", "2"]})
    fields.to_a.should eq [{"X", "1".to_slice}, {"X", "2".to_slice}]
    fields.frozen?.should be_true
  end

  it "accepts only one plain content length" do
    H::Fields.new.content_length.should be_nil
    H::Fields.from_list([{"Content-Length", "12".to_slice}]).content_length.should eq 12
    {"", "+1", "-1", "1 ", "1,1", "0x1", "99999999999999999999"}.each do |text|
      field_error(:invalid_syntax) { H::Fields.from_list([{"content-length", text.to_slice}]) }
    end
    fields = H::Fields.new
    fields.append("content-length", "1".to_slice)
    field_error(:invalid_syntax) { fields.append("Content-Length", "1".to_slice) }
    field_error(:invalid_syntax) { fields.set("content-length", ["1".to_slice, "2".to_slice]) }
    fields.set("content-length", ["2".to_slice])
    fields.content_length.should eq 2
    fields.set("content-length", [] of Bytes)
    fields.content_length.should be_nil
  end

  it "keeps the lengths of a received message as they are" do
    fields = H::Fields.received(::HTTP::Headers{"Content-Length" => ["1", "2"]})
    fields.clone.get("content-length").should eq ["1".to_slice, "2".to_slice]
    field_error(:invalid_syntax) { fields.content_length }
  end
end
