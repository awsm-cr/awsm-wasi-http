require "./preview2"
require "./preview3"

module Awsm::WASI::HTTP
  # Defines `wasi:http` 0.2 and 0.3, for sending and for serving requests. The
  # linker also needs the rest of WASI.
  #
  # ```
  # linker = Awsm::Component::Linker.new
  # Awsm::WASI::Preview2.link(linker)
  # Awsm::WASI::Preview3.link(linker)
  # Awsm::WASI::HTTP.link(linker)
  # ```
  #
  # What a component may send depends on the `Access` attached to its store.
  def self.link(linker : Component::Linker) : Nil
    Preview2.define(linker)
    Preview3.define(linker)
  end
end
