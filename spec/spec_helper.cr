require "spec"

# `crystal spec -Dmt` spreads the fibers of the specs over several threads.
{% if flag?(:mt) %}
  Fiber::ExecutionContext.default.resize(4)
{% end %}

require "file_utils"
require "../src/awsm-wasi-http"

alias H = Awsm::WASI::HTTP

def http_error(kind : H::ErrorKind, &) : H::Error
  error = expect_raises(H::Error) { yield }
  error.kind.should eq kind
  error
end

def field_error(kind : H::FieldErrorKind, &) : Nil
  expect_raises(H::FieldError) { yield }.kind.should eq kind
end

def get(url : String, method : String = "GET", headers = H::Fields.new, body = H::Body.of("")) : H::Request
  uri = URI.parse(url)
  request = H::Request.new(headers, body)
  request.method = method
  request.scheme = uri.scheme
  request.authority = uri.authority
  request.path_with_query = uri.request_target
  request
end
