require "./spec_helper"

private def reader(text : String) : H::ChunkedReader
  H::ChunkedReader.new(IO::Memory.new(text))
end

describe H::ChunkedReader do
  it "joins the chunks and collects the trailers" do
    content = reader("3;ext=1\r\nabc\r\nA \r\n0123456789\r\n0\r\nX-Sum: 4\r\nx-sum:2\r\n\r\nrest")
    content.gets_to_end.should eq "abc0123456789"
    content.trailers.get("X-Sum").should eq ["4", "2"]
    content.read(Bytes.new(1)).should eq 0
    expect_raises(IO::Error) { content.write(Bytes[1]) }
  end

  it "tells malformed content from content that is cut short" do
    {
      "\r\n", "x\r\n", "-1\r\na", "0x1\r\na", "1 1\r\na", "1\na", "1\r\nab\r\n", "11111111111111111\r\n",
      "0\r\nno colon\r\n\r\n", "0\r\na b: c\r\n\r\n", "0\r\na: \u{1}\r\n\r\n", "0" * 20_000,
    }.each { |text| http_error(:protocol_error) { reader(text).gets_to_end } }
    {"", "1", "1\r", "2\r\na", "1\r\na", "1\r\na\r\n", "0\r\n", "0\r\na: b\r\n"}.each do |text|
      expect_raises(IO::EOFError) { reader(text).gets_to_end }
    end
  end

  it "bounds the trailers" do
    field_error(:size_exceeded) { reader("0\r\n#{"a: #{"b" * 10_000}\r\n" * 7}\r\n").gets_to_end }
  end
end
