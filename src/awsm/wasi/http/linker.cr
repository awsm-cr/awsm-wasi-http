require "sync/rw_lock"
require "awsm-component-runtime"
require "awsm-wasi"
require "./types/method"
require "./types/scheme"
require "./types/fields"
require "./types/request_options"
require "./types/error_code"
require "./types/body"
require "./types/request"
require "./types/response"
require "./types/response_outparam"
require "./outgoing_handler"

module Awsm::Wasi::Http
  # Per-component-instance WASI HTTP resource state.
  #
  # Manages opaque `UInt32` handles for all `wasi:http@0.2.0` and `wasi:http@0.3.0`
  # resources via thread-safe `Awsm::WASI::ResourceTable` tables (backed by
  # `Sync::RWLock`), alongside the instance's sandboxed `OutgoingHandler`.
  #
  # ```
  # state = Awsm::Wasi::Http::HostState.new(
  #   outgoing_handler: Awsm::Wasi::Http::OutgoingHandler.new(
  #     policy: Awsm::Wasi::Http::Policy.new(allowed_hosts: ["api.example.com"]),
  #   )
  # )
  # handle = state.fields.add(Awsm::Wasi::Http::Fields.new)
  # ```
  class HostState
    # Resource table for `fields` handles (headers and trailers).
    getter fields : Awsm::WASI::ResourceTable(Fields)

    # Resource table for `incoming-request` handles.
    getter incoming_requests : Awsm::WASI::ResourceTable(IncomingRequest)

    # Resource table for `outgoing-request` handles.
    getter outgoing_requests : Awsm::WASI::ResourceTable(OutgoingRequest)

    # Resource table for `incoming-response` handles.
    getter incoming_responses : Awsm::WASI::ResourceTable(IncomingResponse)

    # Resource table for `outgoing-response` handles.
    getter outgoing_responses : Awsm::WASI::ResourceTable(OutgoingResponse)

    # Resource table for `incoming-body` handles.
    getter incoming_bodies : Awsm::WASI::ResourceTable(IncomingBody)

    # Resource table for `outgoing-body` handles.
    getter outgoing_bodies : Awsm::WASI::ResourceTable(OutgoingBody)

    # Resource table for `request-options` handles.
    getter request_options : Awsm::WASI::ResourceTable(RequestOptions)

    # Resource table for `response-outparam` handles.
    getter response_outparams : Awsm::WASI::ResourceTable(ResponseOutparam)

    # Resource table for WASI 0.2/0.3 `future-incoming-response` handles.
    getter future_incoming_responses : Awsm::WASI::ResourceTable(OutgoingHandler::FutureIncomingResponse)

    # Resource table for `future-trailers` handles.
    getter future_trailers : Awsm::WASI::ResourceTable(Awsm::Component::AsyncRuntime::AsyncFuture(Fields?))

    # Resource table for WASI 0.2 `wasi:io/streams` `input-stream` handles.
    getter input_streams : Awsm::WASI::ResourceTable(Awsm::WASI::IO::InputStream)

    # Resource table for WASI 0.2 `wasi:io/streams` `output-stream` handles.
    getter output_streams : Awsm::WASI::ResourceTable(Awsm::WASI::IO::OutputStream)

    # Outgoing HTTP handler enforcing sandbox policy and transport for this instance.
    getter outgoing_handler : OutgoingHandler

    # Creates a new `HostState` with empty resource tables and the given `outgoing_handler`.
    #
    # ```
    # state = Awsm::Wasi::Http::HostState.new
    # ```
    def initialize(@outgoing_handler : OutgoingHandler = OutgoingHandler.new)
      @fields = Awsm::WASI::ResourceTable(Fields).new
      @incoming_requests = Awsm::WASI::ResourceTable(IncomingRequest).new
      @outgoing_requests = Awsm::WASI::ResourceTable(OutgoingRequest).new
      @incoming_responses = Awsm::WASI::ResourceTable(IncomingResponse).new
      @outgoing_responses = Awsm::WASI::ResourceTable(OutgoingResponse).new
      @incoming_bodies = Awsm::WASI::ResourceTable(IncomingBody).new
      @outgoing_bodies = Awsm::WASI::ResourceTable(OutgoingBody).new
      @request_options = Awsm::WASI::ResourceTable(RequestOptions).new
      @response_outparams = Awsm::WASI::ResourceTable(ResponseOutparam).new
      @future_incoming_responses = Awsm::WASI::ResourceTable(OutgoingHandler::FutureIncomingResponse).new
      @future_trailers = Awsm::WASI::ResourceTable(Awsm::Component::AsyncRuntime::AsyncFuture(Fields?)).new
      @input_streams = Awsm::WASI::ResourceTable(Awsm::WASI::IO::InputStream).new
      @output_streams = Awsm::WASI::ResourceTable(Awsm::WASI::IO::OutputStream).new
    end

    # Clears all resource tables owned by this `HostState`.
    #
    # ```
    # state.clear
    # ```
    def clear : Nil
      @fields.clear
      @incoming_requests.clear
      @outgoing_requests.clear
      @incoming_responses.clear
      @outgoing_responses.clear
      @incoming_bodies.clear
      @outgoing_bodies.clear
      @request_options.clear
      @response_outparams.clear
      @future_incoming_responses.clear
      @future_trailers.clear
      @input_streams.clear
      @output_streams.clear
    end
  end

  # Union of typed values exchanged across registered WASI HTTP host functions.
  alias HostValue = Nil | Bool | UInt16 | UInt32 | UInt64 | String | Bytes |
                    Array(Bytes) | Array({String, Bytes}) |
                    Method | Scheme | ErrorCode |
                    Awsm::WASI::Result(UInt32, ErrorCode) |
                    Awsm::WASI::Result(Nil, ErrorCode)

  # Thread-safe registry of WASI HTTP host functions bound to a `ComponentLinker`
  # and a per-instance `HostState`.
  #
  # Returned by `Awsm::Wasi::Http.register`. Allows component runtimes and tests
  # to look up and invoke registered `wasi:http@0.2.0` and `wasi:http@0.3.0` host
  # functions by name or assigned `UInt32` function ID.
  #
  # ```
  # linker = Awsm::Component::ComponentLinker.new
  # state = Awsm::Wasi::Http::HostState.new
  # registry = Awsm::Wasi::Http.register(linker, state)
  # fields_handle = registry.call("wasi:http/types@0.2.0#[constructor]fields").as(UInt32)
  # ```
  class HostRegistry
    # Signature for a registered host function callback.
    alias HostFunc = Proc(Array(HostValue), HostValue)

    # Returns the `HostState` bound to this registry.
    getter state : HostState

    @lock : Sync::RWLock
    @by_id : Hash(UInt32, HostFunc)
    @by_name : Hash(String, UInt32)
    @interfaces : Array(String)
    @next_id : UInt32

    # Creates a new `HostRegistry` for `state`.
    #
    # ```
    # registry = Awsm::Wasi::Http::HostRegistry.new(Awsm::Wasi::Http::HostState.new)
    # ```
    def initialize(@state : HostState, start_id : UInt32 = 1_u32)
      @lock = Sync::RWLock.new
      @by_id = {} of UInt32 => HostFunc
      @by_name = {} of String => UInt32
      @interfaces = [] of String
      @next_id = start_id
    end

    # Registers an interface name and returns its assigned instance address.
    #
    # ```
    # addr = registry.register_interface("wasi:http/types@0.2.0")
    # ```
    def register_interface(interface_name : String) : UInt32
      @lock.write do
        @interfaces << interface_name unless @interfaces.includes?(interface_name)
        id = @next_id
        @next_id += 1
        id
      end
    end

    # Registers a host function under `full_name` and returns its assigned `UInt32` ID.
    #
    # ```
    # id = registry.register_function("wasi:http/types@0.2.0#[constructor]fields") do |_args|
    #   registry.state.fields.add(Awsm::Wasi::Http::Fields.new)
    # end
    # ```
    def register_function(full_name : String, &block : Array(HostValue) -> HostValue) : UInt32
      @lock.write do
        id = @next_id
        @next_id += 1
        @by_id[id] = block
        @by_name[full_name] = id
        id
      end
    end

    # Returns all registered WASI HTTP interface names.
    #
    # ```
    # registry.interfaces # => ["wasi:http/types@0.2.0", ...]
    # ```
    def interfaces : Array(String)
      @lock.read { @interfaces.dup }
    end

    # Returns all registered host function names.
    #
    # ```
    # registry.function_names.includes?("wasi:http/outgoing-handler@0.2.0#handle") # => true
    # ```
    def function_names : Array(String)
      @lock.read { @by_name.keys }
    end

    # Looks up the `UInt32` function ID registered under `full_name`, or `nil`.
    #
    # ```
    # id = registry.function_id("wasi:http/outgoing-handler@0.2.0#handle")
    # ```
    def function_id(full_name : String) : UInt32?
      @lock.read { @by_name[full_name]? }
    end

    # Invokes the host function registered under `full_name` with `args`.
    #
    # Raises if `full_name` is not registered.
    #
    # ```
    # handle = registry.call("wasi:http/types@0.2.0#[constructor]fields").as(UInt32)
    # ```
    def call(full_name : String, args : Array(HostValue) = [] of HostValue) : HostValue
      id = @lock.read { @by_name[full_name]? }
      raise "Unknown WASI HTTP host function: #{full_name}" unless id
      call(id, args)
    end

    # Invokes the host function registered under `func_id` with `args`.
    #
    # Raises if `func_id` is not registered.
    #
    # ```
    # id = registry.function_id("wasi:http/types@0.2.0#[constructor]fields").not_nil!
    # handle = registry.call(id).as(UInt32)
    # ```
    def call(func_id : UInt32, args : Array(HostValue) = [] of HostValue) : HostValue
      fn = @lock.read { @by_id[func_id]? }
      raise "Unknown WASI HTTP host function ID: #{func_id}" unless fn
      fn.call(args)
    end
  end

  # Registers `wasi:http/types@0.2.0`, `wasi:http/outgoing-handler@0.2.0`,
  # `wasi:http/types@0.3.0`, and `wasi:http/handler@0.3.0` on an
  # `Awsm::Component::ComponentLinker`.
  #
  # ```
  # linker = Awsm::Component::ComponentLinker.new
  # state = Awsm::Wasi::Http::HostState.new
  # registry = Awsm::Wasi::Http.register(linker, state)
  # linker.has?("wasi:http/outgoing-handler@0.2.0") # => true
  # linker.has?("wasi:http/handler@0.3.0")          # => true
  # ```
  module LinkerExtension
    # Interface identifier for WASI HTTP 0.2 types.
    TYPES_0_2 = "wasi:http/types@0.2.0"

    # Interface identifier for WASI HTTP 0.2 outgoing handler.
    OUTGOING_HANDLER_0_2 = "wasi:http/outgoing-handler@0.2.0"

    # Interface identifier for WASI HTTP 0.3 types.
    TYPES_0_3 = "wasi:http/types@0.3.0"

    # Interface identifier for WASI HTTP 0.3 async handler.
    HANDLER_0_3 = "wasi:http/handler@0.3.0"

    # Registers all `wasi:http@0.2.0` and `wasi:http@0.3.0` interfaces and host
    # functions on `linker`, bound to per-instance `state`.
    #
    # Returns the populated `HostRegistry`.
    #
    # ```
    # linker = Awsm::Component::ComponentLinker.new
    # registry = Awsm::Wasi::Http::LinkerExtension.register(linker)
    # ```
    def self.register(
      linker : Awsm::Component::ComponentLinker,
      state : HostState = HostState.new,
    ) : HostRegistry
      registry = HostRegistry.new(state)

      register_types_interface(linker, registry, state, TYPES_0_2)
      register_outgoing_handler_0_2(linker, registry, state)
      register_types_interface(linker, registry, state, TYPES_0_3)
      register_handler_0_3(linker, registry, state)

      registry
    end

    private def self.define_fn(
      linker : Awsm::Component::ComponentLinker,
      registry : HostRegistry,
      iface : String,
      name : String,
      &block : Array(HostValue) -> HostValue
    ) : Nil
      full_name = "#{iface}##{name}"
      id = registry.register_function(full_name, &block)
      linker.define(full_name, Awsm::Component::ComponentInstance::ExportKind::Function, id)
    end

    private def self.register_types_interface(
      linker : Awsm::Component::ComponentLinker,
      registry : HostRegistry,
      state : HostState,
      iface : String,
    ) : Nil
      inst_id = registry.register_interface(iface)
      linker.define(iface, Awsm::Component::ComponentInstance::ExportKind::Instance, inst_id)

      # --- fields ---
      define_fn(linker, registry, iface, "[constructor]fields") do |_args|
        state.fields.add(Fields.new)
      end

      define_fn(linker, registry, iface, "[static]fields.from-list") do |args|
        entries = args[0].as(Array({String, Bytes}))
        state.fields.add(Fields.from_list(entries))
      end

      define_fn(linker, registry, iface, "[method]fields.get") do |args|
        h = args[0].as(UInt32)
        name = args[1].as(String)
        state.fields.get!(h).get(name)
      end

      define_fn(linker, registry, iface, "[method]fields.has") do |args|
        h = args[0].as(UInt32)
        name = args[1].as(String)
        state.fields.get!(h).has?(name)
      end

      define_fn(linker, registry, iface, "[method]fields.set") do |args|
        h = args[0].as(UInt32)
        name = args[1].as(String)
        values = args[2].as(Array(Bytes))
        state.fields.get!(h).set(name, values)
        nil
      end

      define_fn(linker, registry, iface, "[method]fields.delete") do |args|
        h = args[0].as(UInt32)
        name = args[1].as(String)
        state.fields.get!(h).delete(name)
        nil
      end

      define_fn(linker, registry, iface, "[method]fields.append") do |args|
        h = args[0].as(UInt32)
        name = args[1].as(String)
        value = args[2].as(Bytes)
        state.fields.get!(h).append(name, value)
        nil
      end

      define_fn(linker, registry, iface, "[method]fields.entries") do |args|
        h = args[0].as(UInt32)
        state.fields.get!(h).entries
      end

      define_fn(linker, registry, iface, "[method]fields.clone") do |args|
        h = args[0].as(UInt32)
        state.fields.add(state.fields.get!(h).clone)
      end

      define_fn(linker, registry, iface, "[resource-drop]fields") do |args|
        state.fields.remove(args[0].as(UInt32))
        nil
      end

      # --- outgoing-request ---
      define_fn(linker, registry, iface, "[constructor]outgoing-request") do |args|
        headers = if args.size > 0 && (fh = args[0].as?(UInt32))
                    state.fields.remove(fh) || Fields.new
                  else
                    Fields.new
                  end
        state.outgoing_requests.add(OutgoingRequest.new(headers: headers))
      end

      define_fn(linker, registry, iface, "[method]outgoing-request.method") do |args|
        state.outgoing_requests.get!(args[0].as(UInt32)).method
      end

      define_fn(linker, registry, iface, "[method]outgoing-request.set-method") do |args|
        req = state.outgoing_requests.get!(args[0].as(UInt32))
        req.method = args[1].as(Method)
        nil
      end

      define_fn(linker, registry, iface, "[method]outgoing-request.path-with-query") do |args|
        state.outgoing_requests.get!(args[0].as(UInt32)).path_with_query
      end

      define_fn(linker, registry, iface, "[method]outgoing-request.set-path-with-query") do |args|
        req = state.outgoing_requests.get!(args[0].as(UInt32))
        req.path_with_query = args[1].as?(String)
        nil
      end

      define_fn(linker, registry, iface, "[method]outgoing-request.scheme") do |args|
        state.outgoing_requests.get!(args[0].as(UInt32)).scheme
      end

      define_fn(linker, registry, iface, "[method]outgoing-request.set-scheme") do |args|
        req = state.outgoing_requests.get!(args[0].as(UInt32))
        req.scheme = args[1].as?(Scheme)
        nil
      end

      define_fn(linker, registry, iface, "[method]outgoing-request.authority") do |args|
        state.outgoing_requests.get!(args[0].as(UInt32)).authority
      end

      define_fn(linker, registry, iface, "[method]outgoing-request.set-authority") do |args|
        req = state.outgoing_requests.get!(args[0].as(UInt32))
        req.authority = args[1].as?(String)
        nil
      end

      define_fn(linker, registry, iface, "[method]outgoing-request.headers") do |args|
        req = state.outgoing_requests.get!(args[0].as(UInt32))
        state.fields.add(req.headers)
      end

      define_fn(linker, registry, iface, "[method]outgoing-request.body") do |args|
        req = state.outgoing_requests.get!(args[0].as(UInt32))
        state.outgoing_bodies.add(req.take_body)
      end

      # --- request-options ---
      define_fn(linker, registry, iface, "[constructor]request-options") do |_args|
        state.request_options.add(RequestOptions.new)
      end

      define_fn(linker, registry, iface, "[method]request-options.connect-timeout") do |args|
        state.request_options.get!(args[0].as(UInt32)).connect_timeout_ns
      end

      define_fn(linker, registry, iface, "[method]request-options.set-connect-timeout") do |args|
        opts = state.request_options.get!(args[0].as(UInt32))
        opts.connect_timeout_ns = args[1].as?(UInt64)
        nil
      end

      define_fn(linker, registry, iface, "[method]request-options.first-byte-timeout") do |args|
        state.request_options.get!(args[0].as(UInt32)).first_byte_timeout_ns
      end

      define_fn(linker, registry, iface, "[method]request-options.set-first-byte-timeout") do |args|
        opts = state.request_options.get!(args[0].as(UInt32))
        opts.first_byte_timeout_ns = args[1].as?(UInt64)
        nil
      end

      define_fn(linker, registry, iface, "[method]request-options.between-bytes-timeout") do |args|
        state.request_options.get!(args[0].as(UInt32)).between_bytes_timeout_ns
      end

      define_fn(linker, registry, iface, "[method]request-options.set-between-bytes-timeout") do |args|
        opts = state.request_options.get!(args[0].as(UInt32))
        opts.between_bytes_timeout_ns = args[1].as?(UInt64)
        nil
      end

      # --- incoming-request ---
      define_fn(linker, registry, iface, "[method]incoming-request.method") do |args|
        state.incoming_requests.get!(args[0].as(UInt32)).method
      end

      define_fn(linker, registry, iface, "[method]incoming-request.path-with-query") do |args|
        state.incoming_requests.get!(args[0].as(UInt32)).path_with_query
      end

      define_fn(linker, registry, iface, "[method]incoming-request.scheme") do |args|
        state.incoming_requests.get!(args[0].as(UInt32)).scheme
      end

      define_fn(linker, registry, iface, "[method]incoming-request.authority") do |args|
        state.incoming_requests.get!(args[0].as(UInt32)).authority
      end

      define_fn(linker, registry, iface, "[method]incoming-request.headers") do |args|
        req = state.incoming_requests.get!(args[0].as(UInt32))
        state.fields.add(req.headers)
      end

      define_fn(linker, registry, iface, "[method]incoming-request.consume") do |args|
        req = state.incoming_requests.get!(args[0].as(UInt32))
        state.incoming_bodies.add(req.consume)
      end

      # --- incoming-response ---
      define_fn(linker, registry, iface, "[method]incoming-response.status") do |args|
        state.incoming_responses.get!(args[0].as(UInt32)).status
      end

      define_fn(linker, registry, iface, "[method]incoming-response.headers") do |args|
        resp = state.incoming_responses.get!(args[0].as(UInt32))
        state.fields.add(resp.headers)
      end

      define_fn(linker, registry, iface, "[method]incoming-response.consume") do |args|
        resp = state.incoming_responses.get!(args[0].as(UInt32))
        state.incoming_bodies.add(resp.consume)
      end

      # --- outgoing-response ---
      define_fn(linker, registry, iface, "[constructor]outgoing-response") do |args|
        headers = if args.size > 0 && (fh = args[0].as?(UInt32))
                    state.fields.remove(fh) || Fields.new
                  else
                    Fields.new
                  end
        state.outgoing_responses.add(OutgoingResponse.new(headers: headers))
      end

      define_fn(linker, registry, iface, "[method]outgoing-response.status-code") do |args|
        state.outgoing_responses.get!(args[0].as(UInt32)).status
      end

      define_fn(linker, registry, iface, "[method]outgoing-response.set-status-code") do |args|
        resp = state.outgoing_responses.get!(args[0].as(UInt32))
        resp.status = args[1].as(UInt16)
        nil
      end

      define_fn(linker, registry, iface, "[method]outgoing-response.headers") do |args|
        resp = state.outgoing_responses.get!(args[0].as(UInt32))
        state.fields.add(resp.headers)
      end

      define_fn(linker, registry, iface, "[method]outgoing-response.body") do |args|
        resp = state.outgoing_responses.get!(args[0].as(UInt32))
        state.outgoing_bodies.add(resp.take_body)
      end

      # --- incoming-body & outgoing-body ---
      define_fn(linker, registry, iface, "[method]incoming-body.stream") do |args|
        body = state.incoming_bodies.get!(args[0].as(UInt32))
        state.input_streams.add(body.to_input_stream)
      end

      define_fn(linker, registry, iface, "[static]incoming-body.finish") do |args|
        body = state.incoming_bodies.remove(args[0].as(UInt32))
        raise "Invalid incoming-body handle" unless body
        state.future_trailers.add(body.finish)
      end

      define_fn(linker, registry, iface, "[method]outgoing-body.write") do |args|
        body = state.outgoing_bodies.get!(args[0].as(UInt32))
        state.output_streams.add(body.to_output_stream)
      end

      define_fn(linker, registry, iface, "[static]outgoing-body.finish") do |args|
        body = state.outgoing_bodies.remove(args[0].as(UInt32))
        raise "Invalid outgoing-body handle" unless body
        trailers = if args.size > 1 && (th = args[1].as?(UInt32))
                     state.fields.remove(th)
                   end
        body.finish(trailers)
        Awsm::WASI::Result(Nil, ErrorCode).ok(nil)
      end

      # --- response-outparam ---
      define_fn(linker, registry, iface, "[static]response-outparam.set") do |args|
        outparam = state.response_outparams.remove(args[0].as(UInt32))
        raise "Invalid response-outparam handle" unless outparam
        payload = args[1]
        case payload
        when UInt32
          resp = state.outgoing_responses.remove(payload)
          raise "Invalid outgoing-response handle" unless resp
          outparam.set_response(resp)
        when ErrorCode
          outparam.set_error(payload)
        else
          raise ArgumentError.new("Expected outgoing-response handle or ErrorCode")
        end
        nil
      end

      # --- future-incoming-response ---
      define_fn(linker, registry, iface, "[method]future-incoming-response.get") do |args|
        fut = state.future_incoming_responses.get!(args[0].as(UInt32))
        res = fut.await
        if res.ok?
          resp_handle = state.incoming_responses.add(res.unwrap)
          Awsm::WASI::Result(UInt32, ErrorCode).ok(resp_handle)
        else
          Awsm::WASI::Result(UInt32, ErrorCode).err(res.unwrap_err)
        end
      end
    end

    private def self.register_outgoing_handler_0_2(
      linker : Awsm::Component::ComponentLinker,
      registry : HostRegistry,
      state : HostState,
    ) : Nil
      inst_id = registry.register_interface(OUTGOING_HANDLER_0_2)
      linker.define(OUTGOING_HANDLER_0_2, Awsm::Component::ComponentInstance::ExportKind::Instance, inst_id)

      define_fn(linker, registry, OUTGOING_HANDLER_0_2, "handle") do |args|
        req_handle = args[0].as(UInt32)
        req = state.outgoing_requests.remove(req_handle)
        raise "Invalid outgoing-request handle: #{req_handle}" unless req

        opts = if args.size > 1 && (oh = args[1].as?(UInt32))
                 state.request_options.remove(oh)
               end

        future = state.outgoing_handler.handle(req, opts)
        fut_handle = state.future_incoming_responses.add(future)
        Awsm::WASI::Result(UInt32, ErrorCode).ok(fut_handle)
      end
    end

    private def self.register_handler_0_3(
      linker : Awsm::Component::ComponentLinker,
      registry : HostRegistry,
      state : HostState,
    ) : Nil
      inst_id = registry.register_interface(HANDLER_0_3)
      linker.define(HANDLER_0_3, Awsm::Component::ComponentInstance::ExportKind::Instance, inst_id)

      define_fn(linker, registry, HANDLER_0_3, "handle") do |args|
        req_handle = args[0].as(UInt32)
        req = state.outgoing_requests.remove(req_handle)
        raise "Invalid outgoing-request handle: #{req_handle}" unless req

        opts = if args.size > 1 && (oh = args[1].as?(UInt32))
                 state.request_options.remove(oh)
               end

        res = state.outgoing_handler.handle_async(req, opts).await
        if res.ok?
          resp_handle = state.incoming_responses.add(res.unwrap)
          Awsm::WASI::Result(UInt32, ErrorCode).ok(resp_handle)
        else
          Awsm::WASI::Result(UInt32, ErrorCode).err(res.unwrap_err)
        end
      end
    end
  end

  # Registers `wasi:http@0.2.0` (`types`, `outgoing-handler`) and `wasi:http@0.3.0`
  # (`types`, `handler`) host interfaces on `linker` with per-instance `state`.
  #
  # ```
  # linker = Awsm::Component::ComponentLinker.new
  # state = Awsm::Wasi::Http::HostState.new
  # registry = Awsm::Wasi::Http.register(linker, state)
  # ```
  def self.register(
    linker : Awsm::Component::ComponentLinker,
    state : HostState = HostState.new,
  ) : HostRegistry
    LinkerExtension.register(linker, state)
  end
end
