require "./spec_helper"

describe Awsm::Wasi::Http::Policy do
  it "enforces exact and wildcard host allowlists and denylists" do
    policy = Awsm::Wasi::Http::Policy.new(
      allowed_hosts: ["api.example.com", "*.trusted.org"],
      denied_hosts: ["blocked.trusted.org"],
    )

    policy.host_allowed?("api.example.com").should be_true
    policy.host_allowed?("API.EXAMPLE.COM").should be_true
    policy.host_allowed?("sub.trusted.org").should be_true
    policy.host_allowed?("a.b.trusted.org").should be_true
    policy.host_allowed?("trusted.org").should be_false
    policy.host_allowed?("nottrusted.org").should be_false
    policy.host_allowed?("blocked.trusted.org").should be_false
    policy.host_allowed?("evil.com").should be_false
  end

  it "blocks private, loopback, link-local, CGNAT, and IPv4-mapped IPv6 addresses by default" do
    private_ips = [
      "127.0.0.1",
      "127.255.255.254",
      "10.0.0.1",
      "172.16.0.1",
      "172.31.255.255",
      "192.168.1.1",
      "169.254.169.254",
      "100.64.0.1",
      "0.0.0.0",
      "224.0.0.1",
      "::1",
      "::",
      "fc00::1",
      "fd12:3456::1",
      "fe80::1",
      "fe80::1%en0",
      "::ffff:127.0.0.1",
      "::ffff:169.254.169.254",
    ]

    private_ips.each do |ip|
      Awsm::Wasi::Http::Policy.private_ip?(ip).should be_true, "Expected #{ip} to be private"
    end

    public_ips = [
      "93.184.216.34",
      "1.1.1.1",
      "8.8.8.8",
      "172.32.0.1",
      "2606:2800:220:1:248:1893:25c8:1946",
      "::ffff:93.184.216.34",
    ]

    public_ips.each do |ip|
      Awsm::Wasi::Http::Policy.private_ip?(ip).should be_false, "Expected #{ip} to be public"
    end
  end

  it "validates scheme, port, host, SSRF, and body size on OutgoingRequest" do
    policy = Awsm::Wasi::Http::Policy.new(
      allowed_hosts: ["api.example.com"],
      allowed_ports: [443],
      allowed_schemes: ["https"],
      allow_private_ips: false,
      max_request_body_bytes: 16_u64,
    )

    ok_req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://api.example.com/v1")
    policy.validate_request(ok_req).should be_nil

    http_req = Awsm::Wasi::Http::OutgoingRequest.from_uri("http://api.example.com/v1")
    policy.validate_request(http_req).not_nil!.kind.should eq(Awsm::Wasi::Http::ErrorCode::Kind::HttpRequestDenied)

    bad_port = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://api.example.com:8443/v1")
    policy.validate_request(bad_port).not_nil!.kind.should eq(Awsm::Wasi::Http::ErrorCode::Kind::HttpRequestDenied)

    ssrf_req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://169.254.169.254/latest/meta-data")
    policy.validate_request(ssrf_req).not_nil!.kind.should eq(Awsm::Wasi::Http::ErrorCode::Kind::DestinationIpProhibited)

    localhost_req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://localhost/admin")
    policy.validate_request(localhost_req).not_nil!.kind.should eq(Awsm::Wasi::Http::ErrorCode::Kind::DestinationIpProhibited)

    big_req = Awsm::Wasi::Http::OutgoingRequest.from_uri("https://api.example.com/upload")
    big_req.body.write("01234567890123456789")
    policy.validate_request(big_req).not_nil!.kind.should eq(Awsm::Wasi::Http::ErrorCode::Kind::HttpRequestBodySize)
  end
end
