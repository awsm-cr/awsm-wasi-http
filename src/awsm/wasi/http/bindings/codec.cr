require "../error"
require "../message"

module Awsm::WASI::HTTP
  # :nodoc:
  # How `wasi:http/types` represents values, in all versions.
  module Codec
    extend self

    alias V = Component::V
    alias Value = Component::Value
    alias Types = Component::Types

    METHODS = %w(get head post put delete connect options trace patch)

    # What an `error-code` carries.
    enum Payload
      None
      DNS
      Alert
      Size
      SectionSize
      Field
      OptionalField
      Text
    end

    ERRORS = {
      ErrorKind::DNSTimeout                 => {"DNS-timeout", Payload::None},
      ErrorKind::DNSError                   => {"DNS-error", Payload::DNS},
      ErrorKind::DestinationNotFound        => {"destination-not-found", Payload::None},
      ErrorKind::DestinationUnavailable     => {"destination-unavailable", Payload::None},
      ErrorKind::DestinationIPProhibited    => {"destination-IP-prohibited", Payload::None},
      ErrorKind::DestinationIPUnroutable    => {"destination-IP-unroutable", Payload::None},
      ErrorKind::ConnectionRefused          => {"connection-refused", Payload::None},
      ErrorKind::ConnectionTerminated       => {"connection-terminated", Payload::None},
      ErrorKind::ConnectionTimeout          => {"connection-timeout", Payload::None},
      ErrorKind::ConnectionReadTimeout      => {"connection-read-timeout", Payload::None},
      ErrorKind::ConnectionWriteTimeout     => {"connection-write-timeout", Payload::None},
      ErrorKind::ConnectionLimitReached     => {"connection-limit-reached", Payload::None},
      ErrorKind::TLSProtocolError           => {"TLS-protocol-error", Payload::None},
      ErrorKind::TLSCertificateError        => {"TLS-certificate-error", Payload::None},
      ErrorKind::TLSAlertReceived           => {"TLS-alert-received", Payload::Alert},
      ErrorKind::RequestDenied              => {"HTTP-request-denied", Payload::None},
      ErrorKind::RequestLengthRequired      => {"HTTP-request-length-required", Payload::None},
      ErrorKind::RequestBodySize            => {"HTTP-request-body-size", Payload::Size},
      ErrorKind::RequestMethodInvalid       => {"HTTP-request-method-invalid", Payload::None},
      ErrorKind::RequestURIInvalid          => {"HTTP-request-URI-invalid", Payload::None},
      ErrorKind::RequestURITooLong          => {"HTTP-request-URI-too-long", Payload::None},
      ErrorKind::RequestHeaderSectionSize   => {"HTTP-request-header-section-size", Payload::SectionSize},
      ErrorKind::RequestHeaderSize          => {"HTTP-request-header-size", Payload::OptionalField},
      ErrorKind::RequestTrailerSectionSize  => {"HTTP-request-trailer-section-size", Payload::SectionSize},
      ErrorKind::RequestTrailerSize         => {"HTTP-request-trailer-size", Payload::Field},
      ErrorKind::ResponseIncomplete         => {"HTTP-response-incomplete", Payload::None},
      ErrorKind::ResponseHeaderSectionSize  => {"HTTP-response-header-section-size", Payload::SectionSize},
      ErrorKind::ResponseHeaderSize         => {"HTTP-response-header-size", Payload::Field},
      ErrorKind::ResponseBodySize           => {"HTTP-response-body-size", Payload::Size},
      ErrorKind::ResponseTrailerSectionSize => {"HTTP-response-trailer-section-size", Payload::SectionSize},
      ErrorKind::ResponseTrailerSize        => {"HTTP-response-trailer-size", Payload::Field},
      ErrorKind::ResponseTransferCoding     => {"HTTP-response-transfer-coding", Payload::Text},
      ErrorKind::ResponseContentCoding      => {"HTTP-response-content-coding", Payload::Text},
      ErrorKind::ResponseTimeout            => {"HTTP-response-timeout", Payload::None},
      ErrorKind::UpgradeFailed              => {"HTTP-upgrade-failed", Payload::None},
      ErrorKind::ProtocolError              => {"HTTP-protocol-error", Payload::None},
      ErrorKind::LoopDetected               => {"loop-detected", Payload::None},
      ErrorKind::ConfigurationError         => {"configuration-error", Payload::None},
      ErrorKind::InternalError              => {"internal-error", Payload::Text},
    }

    private FIELD_SIZE = Types::RecordType.new([
      Types::Field.new("field-name", Types::OptionType.new(Types::STRING)),
      Types::Field.new("field-size", Types::OptionType.new(Types::U32)),
    ])

    # The type `error-code`.
    ERROR_TYPE = Types::VariantType.new(ERRORS.values.map { |(name, payload)| Types::Case.new(name, payload_type(payload)) })

    protected def payload_type(payload : Payload) : Types::ValueType?
      case payload
      in .none?           then nil
      in .size?           then Types::OptionType.new(Types::U64)
      in .section_size?   then Types::OptionType.new(Types::U32)
      in .text?           then Types::OptionType.new(Types::STRING)
      in .field?          then FIELD_SIZE
      in .optional_field? then Types::OptionType.new(FIELD_SIZE)
      in .dns?
        Types::RecordType.new([
          Types::Field.new("rcode", Types::OptionType.new(Types::STRING)),
          Types::Field.new("info-code", Types::OptionType.new(Types::U16)),
        ])
      in .alert?
        Types::RecordType.new([
          Types::Field.new("alert-id", Types::OptionType.new(Types::U8)),
          Types::Field.new("alert-message", Types::OptionType.new(Types::STRING)),
        ])
      end
    end

    def error(error : Error) : Value
      name, payload = ERRORS[error.kind]
      section = error.size.try { |size| Math.min(size, UInt32::MAX).to_u32 }
      field = V.record({"field-name" => V.none, "field-size" => V.option(section)} of String => Value)
      value = case payload
              in .none?           then nil
              in .size?           then V.option(error.size)
              in .section_size?   then V.option(section)
              in .text?           then V.option(error.detail)
              in .field?          then field
              in .optional_field? then V.some(field)
              in .dns?            then V.record({"rcode" => V.option(error.detail), "info-code" => V.none} of String => Value)
              in .alert?          then V.record({"alert-id" => V.none, "alert-message" => V.option(error.detail)} of String => Value)
              end
      V.variant(name, value)
    end

    # Decodes an `error-code` of the guest.
    def to_error(value : Value) : Error
      variant = value.as(Component::Values::Variant)
      kind = ERRORS.each { |key, (name, _)| break key if name == variant.name } || ErrorKind::InternalError
      content = variant.payload.as?(Component::Values::Option).try(&.value)
      size = case content
             when UInt32, UInt64 then content.to_u64
             end
      Error.new(kind, content.as?(String), size)
    end

    def method(name : String) : Value
      known = name.downcase
      name == name.upcase && METHODS.includes?(known) ? V.variant(known) : V.variant("other", name)
    end

    def to_method(value : Value) : String
      variant = value.as(Component::Values::Variant)
      variant.payload.as?(String) || variant.name.upcase
    end

    def scheme(name : String) : Value
      name.in?("http", "https") ? V.variant(name.upcase) : V.variant("other", name)
    end

    def to_scheme(value : Value) : String
      variant = value.as(Component::Values::Variant)
      variant.payload.as?(String) || variant.name
    end
  end
end
