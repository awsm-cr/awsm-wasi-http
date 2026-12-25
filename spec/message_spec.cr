require "./spec_helper"

describe H::Request do
  it "starts with the defaults of wasi:http" do
    request = H::Request.new
    request.method.should eq "GET"
    {request.scheme, request.authority, request.path_with_query}.should eq({nil, nil, nil})
  end

  it "checks syntax" do
    request = H::Request.new
    request.method = "M-SEARCH"
    {"", "GET /", "A\r\n"}.each { |text| expect_raises(ArgumentError) { request.method = text } }

    request.scheme = "HTTPS"
    request.scheme.should eq "https"
    {"", "1a", "a b", "a:"}.each { |text| expect_raises(ArgumentError) { request.scheme = text } }

    {"localhost:80", "user:p%20@1.2.3.4:80", "[::1]:80"}.each do |text|
      request.authority = text
      request.authority.should eq text
    end
    {"", "::", ":@", "@@", " ", "#", "a:b", "a/b", "a\r\nb", "a\n", "é", "a:65536"}.each do |text|
      expect_raises(ArgumentError) { request.authority = text }
    end

    {"/", "/a?b", "?a", "/é"}.each do |text|
      request.path_with_query = text
      request.path_with_query.should eq text
    end
    request.path_with_query = ""
    request.path_with_query.should eq "/"
    {"*", "a", "http://a/", "/ ", "/#a", "/\r\nX: y"}.each { |text| expect_raises(ArgumentError) { request.path_with_query = text } }
    request.method = "OPTIONS"
    request.path_with_query = "*"
    request.path_with_query.should eq "*"
  end
end

describe H::Response do
  it "checks the status" do
    H::Response.new.status.should eq 200
    H::Response.new(599).status.should eq 599
    {0, 99, 600, 65535}.each { |status| expect_raises(ArgumentError) { H::Response.new(status) } }
  end
end

describe H::Transmission do
  it "keeps the first outcome" do
    transmission = H::Transmission.new
    transmission.finished?.should be_false
    spawn { transmission.finish(H::Error.new(:dns_error)) }
    transmission.wait.try(&.kind).should eq H::ErrorKind::DNSError
    transmission.finish
    transmission.wait.should_not be_nil
  end
end
