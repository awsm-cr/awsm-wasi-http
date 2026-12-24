require "./spec_helper"

describe Awsm::Wasi::Http do
  describe Awsm::Wasi::Http::Method do
    it "supports all standard methods and custom Other methods" do
      Awsm::Wasi::Http::Method.get.to_s.should eq("GET")
      Awsm::Wasi::Http::Method.head.to_s.should eq("HEAD")
      Awsm::Wasi::Http::Method.post.to_s.should eq("POST")
      Awsm::Wasi::Http::Method.put.to_s.should eq("PUT")
      Awsm::Wasi::Http::Method.delete.to_s.should eq("DELETE")
      Awsm::Wasi::Http::Method.connect.to_s.should eq("CONNECT")
      Awsm::Wasi::Http::Method.options.to_s.should eq("OPTIONS")
      Awsm::Wasi::Http::Method.trace.to_s.should eq("TRACE")
      Awsm::Wasi::Http::Method.patch.to_s.should eq("PATCH")

      custom = Awsm::Wasi::Http::Method.other("PURGE")
      custom.other?.should be_true
      custom.to_s.should eq("PURGE")
    end

    it "parses methods case-insensitively and rejects invalid tokens" do
      Awsm::Wasi::Http::Method.parse("get").get?.should be_true
      Awsm::Wasi::Http::Method.parse("Patch").patch?.should be_true
      Awsm::Wasi::Http::Method.parse("PROPFIND").should eq(Awsm::Wasi::Http::Method.other("PROPFIND"))

      expect_raises(ArgumentError) { Awsm::Wasi::Http::Method.other("") }
      expect_raises(ArgumentError) { Awsm::Wasi::Http::Method.other("BAD METHOD") }
    end
  end

  describe Awsm::Wasi::Http::Scheme do
    it "supports http, https, and custom schemes with default ports" do
      Awsm::Wasi::Http::Scheme.http.default_port.should eq(80)
      Awsm::Wasi::Http::Scheme.https.default_port.should eq(443)
      Awsm::Wasi::Http::Scheme.parse("HTTPS").https?.should be_true

      ws = Awsm::Wasi::Http::Scheme.other("ws")
      ws.other?.should be_true
      ws.default_port.should be_nil
      ws.to_s.should eq("ws")

      expect_raises(ArgumentError) { Awsm::Wasi::Http::Scheme.other("123bad") }
    end
  end

  describe Awsm::Wasi::Http::Fields do
    it "stores case-insensitive multi-map headers and preserves order" do
      fields = Awsm::Wasi::Http::Fields.new
      fields.append_string("X-Custom", "one")
      fields.append_string("x-custom", "two")
      fields.append_string("Content-Type", "application/json")

      fields.has?("X-CUSTOM").should be_true
      fields.get_strings("x-custom").should eq(["one", "two"])
      fields.size.should eq(3)

      fields.set_string("X-Custom", "replaced")
      fields.get_strings("x-custom").should eq(["replaced"])
      fields.size.should eq(2)

      fields.delete("x-custom")
      fields.has?("x-custom").should be_false
      fields.size.should eq(1)
    end

    it "enforces immutability and produces mutable clones" do
      fields = Awsm::Wasi::Http::Fields.new
      fields.append_string("x-id", "42")
      fields.freeze!
      fields.immutable?.should be_true

      ex = expect_raises(Awsm::Wasi::Http::HeaderError) do
        fields.append_string("x-id", "43")
      end
      ex.kind.should eq(Awsm::Wasi::Http::HeaderError::Kind::Immutable)

      copy = fields.clone
      copy.immutable?.should be_false
      copy.append_string("x-id", "43")
      copy.get_strings("x-id").should eq(["42", "43"])
    end

    it "rejects forbidden headers, invalid syntax, and size overflows" do
      fields = Awsm::Wasi::Http::Fields.new(max_entries: 2, max_total_bytes: 32)

      ex_forb = expect_raises(Awsm::Wasi::Http::HeaderError) do
        fields.append_string("Connection", "keep-alive")
      end
      ex_forb.kind.should eq(Awsm::Wasi::Http::HeaderError::Kind::Forbidden)

      ex_syn = expect_raises(Awsm::Wasi::Http::HeaderError) do
        fields.append_string("Bad Header", "val")
      end
      ex_syn.kind.should eq(Awsm::Wasi::Http::HeaderError::Kind::InvalidSyntax)

      ex_crlf = expect_raises(Awsm::Wasi::Http::HeaderError) do
        fields.append_string("x-ok", "line1\r\nline2")
      end
      ex_crlf.kind.should eq(Awsm::Wasi::Http::HeaderError::Kind::InvalidSyntax)

      fields.append_string("x-a", "1")
      fields.append_string("x-b", "2")
      ex_cnt = expect_raises(Awsm::Wasi::Http::HeaderError) do
        fields.append_string("x-c", "3")
      end
      ex_cnt.kind.should eq(Awsm::Wasi::Http::HeaderError::Kind::SizeExceeded)
    end

    it "converts to and from Crystal HTTP::Headers" do
      http_headers = HTTP::Headers{
        "Content-Type" => "text/plain",
        "X-Tag"        => ["a", "b"],
        "Connection"   => "close",
      }
      fields = Awsm::Wasi::Http::Fields.from_http_headers(http_headers)
      fields.has?("connection").should be_false
      fields.get_strings("x-tag").should eq(["a", "b"])

      back = fields.to_http_headers
      back["Content-Type"].should eq("text/plain")
      back.get("X-Tag").should eq(["a", "b"])
    end
  end

  describe Awsm::Wasi::Http::RequestOptions do
    it "converts between nanoseconds and Time::Span" do
      opts = Awsm::Wasi::Http::RequestOptions.new
      opts.connect_timeout = 2.seconds
      opts.first_byte_timeout = 5.seconds
      opts.between_bytes_timeout = 500.milliseconds

      opts.connect_timeout_ns.should eq(2_000_000_000_u64)
      opts.first_byte_timeout.should eq(5.seconds)
      opts.between_bytes_timeout_ns.should eq(500_000_000_u64)
    end
  end

  describe Awsm::Wasi::Http::IncomingBody do
    it "reads bytes once, enforces max_bytes, and resolves trailers" do
      trailers = Awsm::Wasi::Http::Fields.new
      trailers.append_string("x-digest", "abc")
      body = Awsm::Wasi::Http::IncomingBody.from_string("hello world", trailers: trailers)

      String.new(body.read_all).should eq("hello world")
      body.stream_taken?.should be_true
      expect_raises(Exception) { body.stream }

      resolved_trailers = body.finish.await
      resolved_trailers.not_nil!.get_strings("x-digest").should eq(["abc"])
      resolved_trailers.not_nil!.immutable?.should be_true
    end

    it "enforces max_bytes on read_all" do
      body = Awsm::Wasi::Http::IncomingBody.from_string("0123456789")
      ex = expect_raises(Awsm::Wasi::Http::HttpError) do
        body.read_all(max_bytes: 5_u64)
      end
      ex.error_code.kind.should eq(Awsm::Wasi::Http::ErrorCode::Kind::HttpResponseBodySize)
    end
  end

  describe Awsm::Wasi::Http::OutgoingBody do
    it "supports direct writes, WASI 0.2 OutputStream, and WASI 0.3 AsyncStream" do
      b1 = Awsm::Wasi::Http::OutgoingBody.new
      b1.write("hello ")
      b1.write("wasi")
      b1.finish
      String.new(b1.bytes).should eq("hello wasi")
      expect_raises(Exception) { b1.write("more") }

      b2 = Awsm::Wasi::Http::OutgoingBody.new
      out_stream = b2.to_output_stream
      out_stream.write("via-io".to_slice)
      b2.finish
      String.new(b2.bytes).should eq("via-io")

      b3 = Awsm::Wasi::Http::OutgoingBody.new
      stream = b3.stream
      spawn do
        stream.write_batch("via-async".to_slice)
        stream.close_writable
      end
      b3.finish
      String.new(b3.bytes).should eq("via-async")
    end
  end

  describe Awsm::Wasi::Http::ResponseOutparam do
    it "delivers one-shot results and supports timeouts" do
      callback_called = false
      outparam = Awsm::Wasi::Http::ResponseOutparam.new do |_res|
        callback_called = true
      end

      resp = Awsm::Wasi::Http::OutgoingResponse.text("ok", status: 201_u16)
      outparam.set_response(resp).should be_true
      outparam.set_response(resp).should be_false
      callback_called.should be_true
      outparam.await.unwrap.status.should eq(201_u16)

      slow = Awsm::Wasi::Http::ResponseOutparam.new
      timed = slow.await(10.milliseconds)
      timed.err?.should be_true
      timed.unwrap_err.kind.should eq(Awsm::Wasi::Http::ErrorCode::Kind::HttpResponseTimeout)
    end
  end
end
