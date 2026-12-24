require "../access"
require "./codec"

module Awsm::WASI::HTTP
  # The functions of `wasi:http/types` that only differ in names between
  # versions. *getter* precedes the names of functions that read something.
  # :nodoc:
  module SharedFunctions
    extend self

    alias V = Component::V
    alias Value = Component::Value

    # The options of a request, which keep the numbers the guest set.
    class Options
      property connect : UInt64?
      property first_byte : UInt64?
      property between_bytes : UInt64?
      getter? frozen : Bool

      def initialize(@connect = nil, @first_byte = nil, @between_bytes = nil, @frozen = false)
      end

      # Options that cannot be changed, for the timeouts of a request.
      def self.of(timeouts : Timeouts) : Options
        numbers = {timeouts.connect, timeouts.first_byte, timeouts.between_bytes}.map(&.try(&.total_nanoseconds.to_u64))
        new(*numbers, frozen: true)
      end

      def copy(frozen : Bool) : Options
        Options.new(connect, first_byte, between_bytes, frozen)
      end

      def timeouts : Timeouts
        Timeouts.new(span(connect), span(first_byte), span(between_bytes))
      end

      private def span(nanoseconds : UInt64?) : Time::Span?
        nanoseconds.try { |value| Math.min(value, Int64::MAX.to_u64).to_i64.nanoseconds }
      end
    end

    def fields(definition : Bindings::Definition, kind : ResourceKind(Fields), entries : String, &header_error : FieldError -> Value) : Nil
      report = header_error
      # `headers` and `trailers` are other names for `fields`.
      {"fields", "headers", "trailers"}.each { |name| definition.resource(name, kind) }
      definition.func("[constructor]fields") { |call| kind.own(call.host, Fields.new) }
      definition.func("[static]fields.from-list") do |call|
        attempt(report) do
          kind.own(call.host, Fields.from_list(call.list(0).map { |item| entry(item) }))
        end
      end
      definition.func("[method]fields.get") { |call| V.list(kind.get(call[0]).get(call.string(1))) }
      definition.func("[method]fields.has") { |call| kind.get(call[0]).has?(call.string(1)) }
      definition.func("[method]fields.set") do |call|
        attempt(report) { kind.get(call[0]).set(call.string(1), call.list(2).map(&.as(Bytes)).to_a) }
      end
      definition.func("[method]fields.append") do |call|
        attempt(report) { kind.get(call[0]).append(call.string(1), call.bytes(2)) }
      end
      definition.func("[method]fields.delete") do |call|
        attempt(report) do
          kind.get(call[0]).delete(call.string(1))
          nil
        end
      end
      definition.func("[method]fields.#{entries}") do |call|
        V.list(kind.get(call[0]).to_a.map { |name, value| V.tuple(name, value) })
      end
      definition.func("[method]fields.clone") { |call| kind.own(call.host, kind.get(call[0]).clone) }
    end

    # The parts of a request's head that can be read.
    def request_getters(definition : Bindings::Definition, resource : String, getter : String, &request : Bindings::Call -> Request) : Nil
      definition.func("[method]#{resource}.#{getter}method") { |call| Codec.method(request.call(call).method) }
      definition.func("[method]#{resource}.#{getter}path-with-query") { |call| V.option(request.call(call).path_with_query) }
      definition.func("[method]#{resource}.#{getter}authority") { |call| V.option(request.call(call).authority) }
      definition.func("[method]#{resource}.#{getter}scheme") do |call|
        V.option(request.call(call).scheme.try { |scheme| Codec.scheme(scheme) })
      end
    end

    # The parts of a request's head that can be set.
    def request_setters(definition : Bindings::Definition, resource : String, &request : Bindings::Call -> Request) : Nil
      definition.func("[method]#{resource}.set-method") do |call|
        valid { request.call(call).method = Codec.to_method(call[1]) }
      end
      definition.func("[method]#{resource}.set-path-with-query") do |call|
        valid { request.call(call).path_with_query = call.option(1).as(String?) }
      end
      definition.func("[method]#{resource}.set-scheme") do |call|
        valid { request.call(call).scheme = call.option(1).try { |scheme| Codec.to_scheme(scheme) } }
      end
      definition.func("[method]#{resource}.set-authority") do |call|
        valid { request.call(call).authority = call.option(1).as(String?) }
      end
    end

    def status(definition : Bindings::Definition, resource : String, getter : String, &response : Bindings::Call -> Response) : Nil
      definition.func("[method]#{resource}.#{getter}status-code") { |call| response.call(call).status.to_u16 }
      definition.func("[method]#{resource}.set-status-code") do |call|
        valid { response.call(call).status = call.u16(1).to_i }
      end
    end

    # *frozen* is what setters return for options that cannot be changed.
    def options(definition : Bindings::Definition, kind : ResourceKind(Options), getter : String, frozen : Value?) : Nil
      definition.resource("request-options", kind)
      definition.func("[constructor]request-options") { |call| kind.own(call.host, Options.new) }
      {% for name in %w(connect first-byte between-bytes) %}
        {% property = name.gsub(/-/, "_").id %}
        definition.func("[method]request-options.#{getter}{{name.id}}-timeout") { |call| V.option(kind.get(call[0]).{{property}}) }
        definition.func("[method]request-options.set-{{name.id}}-timeout") do |call|
          options = kind.get(call[0])
          next V.error(frozen) if options.frozen?
          options.{{property}} = call.option(1).as(UInt64?)
          V.ok
        end
      {% end %}
    end

    # Runs a change to fields.
    def attempt(report : FieldError -> Value, & : -> Value?) : Value
      V.ok(yield)
    rescue ex : FieldError
      V.error(report.call(ex))
    end

    # Runs a setter, for a `result` that does not tell what is wrong.
    private def valid(&) : Value
      yield
      V.ok
    rescue ArgumentError
      V.error
    end

    private def entry(item : Value) : Fields::Entry
      pair = item.as(Component::Values::Tuple)
      {pair[0].as(String), pair[1].as(Bytes)}
    end
  end
end
