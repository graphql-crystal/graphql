require "big"
require "json"
require "../error"
require "../language"

# :nodoc:
module GraphQL::Internal
  # The values the variables of one request stand for: what the client sent,
  # else the default from the declaration.
  class Variables
    @values = {} of String => Language::ArgumentValue

    def initialize(definitions : Array(Language::VariableDefinition), @sent : Hash(String, JSON::Any)?, @errors : Array(Error))
      definitions.each { |definition| declare(definition) }
    end

    # Replaces the variables among the values of `arguments`. A variable the
    # request leaves without a value stays in place, see `Argument#omitted?`,
    # except in a list, where it stands for null.
    def substitute(arguments : Array(Language::Argument)) : Nil
      arguments.each { |argument| argument.value = substitute(argument.value) }
    end

    private def substitute(value : Language::ArgumentValue) : Language::ArgumentValue
      case value
      when Language::VariableIdentifier
        self[value]
      when Language::InputObject
        substitute(value.arguments)
        value
      when Array(Language::ArgumentValue)
        value.map! do |element|
          element = substitute(element)
          element.is_a?(Language::VariableIdentifier) ? nil : element
        end
        value
      else
        value
      end
    end

    private def declare(definition : Language::VariableDefinition) : Nil
      name = definition.name
      required = definition.type.is_a?(Language::NonNullType)

      if (sent = @sent) && sent.has_key?(name)
        value = Variables.to_fvalue(sent[name])
      elsif definition.default_value? || !required
        value = definition.default_value? ? definition.default_value : Language::VariableIdentifier.new(name)
      else
        @errors << Error.new("missing required variable #{name}")
        # reported once; the request fails, so the value does not matter
        @values[name] = nil
        return
      end

      @errors << Error.new("variable #{name} must not be null") if required && value.nil?
      @values[name] = value
    end

    # The value of a variable, or the identifier itself if it has none.
    # Variables the operation uses without declaring them are accepted as long
    # as the client sent them.
    private def [](identifier : Language::VariableIdentifier) : Language::ArgumentValue
      name = identifier.name
      @values.fetch(name) do
        @values[name] = if (sent = @sent) && sent.has_key?(name)
                          Variables.to_fvalue(sent[name])
                        else
                          @errors << Error.new("missing variable #{name}")
                          nil
                        end
      end
    end

    # Converts a JSON value into the value a literal in the query would have.
    protected def self.to_fvalue(any : JSON::Any) : Language::FValue
      case raw = any.raw
      when Int64
        Int32::MIN <= raw <= Int32::MAX ? raw.to_i32 : BigInt.new(raw)
      when Hash
        Language::InputObject.new(raw.map { |key, value| Language::Argument.new(key, to_fvalue(value)) })
      when Array
        raw.map { |value| to_fvalue(value).as(Language::FValue) }
      else
        raw.as(Language::FValue)
      end
    end
  end
end
