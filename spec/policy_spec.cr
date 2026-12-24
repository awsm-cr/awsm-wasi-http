require "./spec_helper"

private def allowed(url : String, policy : H::Policy)
  policy.check(get(url))
end

describe H::Policy do
  it "allows nothing by default" do
    http_error(:request_denied) { allowed("https://example.com/", H::Policy.new) }
  end

  it "matches hosts" do
    policy = H::Policy.new(["Example.com", "*.trusted.org", "192.0.2.0/24"])
    policy.denied_hosts = ["bad.trusted.org"]
    {"example.com", "EXAMPLE.COM.", "a.trusted.org", "a.b.trusted.org.", "192.0.2.9"}.each { |host| policy.allows_host?(host).should be_true }
    {"xexample.com", "a.example.com", "trusted.org", ".trusted.org", "bad.trusted.org", "BAD.trusted.org.", "192.0.3.1"}.each do |host|
      policy.allows_host?(host).should be_false
    end
    H::Policy.new(["*"]).allows_host?("anything").should be_true
  end

  it "finds where a request goes" do
    policy = H::Policy.new(["*"])
    allowed("https://a/", policy).should eq H::Policy::Target.new("a", 443, true)
    allowed("http://A/", policy).should eq H::Policy::Target.new("a", 80, false)
    http_error(:request_denied) { allowed("http://a:8080/", policy) }
    policy.allowed_ports = nil
    allowed("http://[::1]:8080/", policy).should eq H::Policy::Target.new("::1", 8080, false)
    policy.allowed_schemes = ["https"]
    http_error(:request_denied) { allowed("http://a/", policy) }
  end

  it "refuses what it cannot parse exactly" do
    policy = H::Policy.new(["*"])
    {"user@a", "a%2eb", "a:99999", "a..b", "a,b", "a:"}.zip({true, true, true, true, true, false}) do |authority, refused|
      request = H::Request.new
      request.authority = authority
      if refused
        http_error(:request_uri_invalid) { policy.check(request) }
      else
        policy.check(request).port.should eq 443
      end
    end
    http_error(:request_uri_invalid) { policy.check(H::Request.new) }
    http_error(:request_method_invalid) { policy.check(get("http://a/", "CONNECT")) }
    request = get("http://a/")
    request.scheme = "ftp"
    http_error(:request_denied) { policy.check(request) }
  end

  it "allows only globally reachable addresses" do
    policy = H::Policy.new(["*"])
    %w(0.0.0.0 10.1.2.3 100.64.0.1 127.0.0.1 169.254.169.254 172.31.0.1 192.0.0.1 192.0.2.1 192.88.99.1 192.168.1.1
      198.18.0.1 198.51.100.1 203.0.113.1 224.0.0.1 240.0.0.1 255.255.255.255 :: ::1 ::ffff:10.0.0.1 ::ffff:127.0.0.1
      ::127.0.0.1 64:ff9b::7f00:1 64:ff9b:1::1 100::1 2001::1 2001:db8::1 2002:7f00:1:: 3fff::1 fc00::1 fd00::1 fe80::1
      fec0::1 ff02::1).each do |address|
      {address, policy.allows_address?(::Socket::IPAddress.new(address, 80))}.should eq({address, false})
    end
    %w(1.1.1.1 100.63.255.255 172.32.0.1 198.20.0.1 2606:4700::1111 2a00:1450::1).each do |address|
      {address, policy.allows_address?(::Socket::IPAddress.new(address, 80))}.should eq({address, true})
    end
    policy.denied_hosts = ["1.1.1.0/24"]
    policy.allows_address?(::Socket::IPAddress.new("1.1.1.1", 80)).should be_false
    policy.allow_private_networks = true
    policy.allows_address?(::Socket::IPAddress.new("127.0.0.1", 80)).should be_true
  end
end
