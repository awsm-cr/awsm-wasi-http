require "./component_helper"

# What functions of components return that have the right name and take a request.
private WRONG_RESULTS = {
  "u32", "(result)", "(result u32)", "(result (error u32))", "(result (own $res) (error string))", "(tuple u8)",
  "(result (list u8) (error (tuple u32)))",
}

# A component that exports a function which does nothing.
private def exporting(interface : String, name : String, result : String, address : Int32) : Awsm::Component::CompiledComponent
  version = Awsm::WASI::Preview3::VERSION
  load_component(<<-WAT)
    (component
      (import "wasi:http/types@#{version}" (instance $types
        (export "request" (type (sub resource))) (export "response" (type (sub resource)))))
      (alias export $types "request" (type $req))
      (alias export $types "response" (type $res))
      (core module $m
        (memory (export "memory") 1)
        (data (i32.const 16) "\\01")
        (func (export "f") (param i32) (result i32) (i32.const #{address})))
      (core instance $i (instantiate $m))
      (alias core export $i "memory" (core memory $memory))
      (func $f (param "request" (own $req)) (result #{result}) (canon lift (core func $i "f") (memory $memory)))
      (instance $e (export "#{name}" (func $f)))
      (export "#{interface}@#{version}" (instance $e)))
    WAT
end

describe "Components whose exports have other types than WASI says" do
  linker = Awsm::Component::Linker.new
  H.link(linker)

  WRONG_RESULTS.each do |result|
    # Both cases of a result.
    {0, 16}.each do |address|
      it "cannot confuse a handler with #{result} at #{address}" do
        handler = H::ComponentHandler.new(linker, exporting("wasi:http/handler", "handle", result, address))
        expect_raises(Awsm::Error::Base) { handler.call(H::Request.new) }
      end

      it "cannot confuse a filter with #{result} at #{address}" do
        filter = H::ComponentFilter.new(linker, exporting("wasi:http/filter-handler", "handle-request", result, address))
        expect_raises(Awsm::Error::Base) { filter.call(H::Request.new) { |_| H::Response.new } }
      end
    end
  end

  it "are what the error is about" do
    handler = H::ComponentHandler.new(linker, exporting("wasi:http/handler", "handle", "u32", 0))
    expect_raises(Awsm::Component::LinkError, "exports `wasi:http/handler") { handler.call(H::Request.new) }
  end
end
