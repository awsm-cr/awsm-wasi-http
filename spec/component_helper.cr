require "./spec_helper"

LINKER = Awsm::Component::Linker.new.tap do |linker|
  Awsm::WASI::Preview2.link(linker)
  Awsm::WASI::Preview3.link(linker)
  H.link(linker)
end

def load_component(text : String) : Awsm::Component::CompiledComponent
  Awsm::Component.load(Awsm::Component::Binary::Encoder.encode(Awsm::Component::Text::Parser.parse(text)))
end

# A client for a server that answers with the block.
def with_client(&block : H::Request -> H::Response) : H::Client
  network = VSock::TCP.memory
  server = H::Server.new(network.server.new("93.184.216.34", 80), &block)
  spawn { server.listen }
  H::Client.new(H::Policy.new(["*"]), network)
end
