require "../annotations"
require "../context"
require "../language"
require "./input"
require "./output"
require "./schema_builder"

# :nodoc:
module GraphQL::Internal
  # The library includes this in every class and module that has methods with a
  # `Field` annotation, to generate the methods that describe and resolve them.
  # In an input object, that is `initialize`, whose arguments are the fields.
  #
  # Generating them next to the declaration, and not in the types that inherit
  # a field or in the schema, is what makes the types and default values in the
  # declaration mean the same everywhere.
  module Fields
    # Marks a method that resolves a field with the name of the field. It is
    # `abstract` if the method the field was declared on is, and a `stream` if
    # that returns a channel.
    annotation Resolver
    end

    macro included
      {%
        input = @type < ::GraphQL::InputObjectType
        methods = @type.methods
        @type.ancestors.each do |ancestor|
          # one that could not be made to include this module, see `ObjectType`
          methods = methods + ancestor.methods unless ::GraphQL::Internal::Fields.includers.includes?(ancestor)
        end
        methods = methods.select { |method| method.annotation(::GraphQL::Field) && input == (method.name == "initialize") }
        names = [] of Nil
      %}

      {% for method in methods %}
        {%
          info = method.annotation(::GraphQL::Field)
          name = info["name"] || method.name.stringify.gsub(/[?!]$/, "").camelcase(lower: true)
          name = name.resolve if name.is_a?(Path)
          duplicate = names.includes?(name)
          names << name
          unless input
            raise "GraphQL: #{@type}##{method.name} must have a return type" if method.return_type.is_a?(Nop)
            raise "GraphQL: #{@type}##{method.name} needs a `name` in its annotation that is valid in GraphQL" unless name =~ /^[_A-Za-z][_0-9A-Za-z]*$/
          end

          type = method.return_type
          type = type.is_a?(Path) || type.is_a?(Generic) ? type.resolve? : nil
          stream = type && type < ::Channel

          arguments = [] of Nil
          method.args.each do |arg|
            # one without a name is the `*` before arguments that must be named
            unless arg.name.empty?
              type = arg.restriction
              raise "GraphQL: #{@type}##{method.name} args must have type restriction" if type.is_a?(Nop)
              type = type.is_a?(Path) || type.is_a?(Generic) || type.is_a?(Union) ? type.resolve? : nil
              info_for_arg = info["arguments"] && info["arguments"][arg.name.id]
              arguments << {
                arg:         arg,
                name:        info_for_arg && info_for_arg["name"] || arg.name.stringify.camelcase(lower: true),
                description: info_for_arg && info_for_arg["description"],
                deprecated:  info_for_arg && info_for_arg["deprecated"],
                context:     !input && type && type.union_types.any? { |t| t <= ::GraphQL::Context },
              }
            end
          end
        %}

        {% unless duplicate %}
          {% for receiver in input ? ["self."] : ["self.", ""] %}
            # :nodoc:
            # Those of the root types are called on their instances, so that the
            # default values may use their methods and instance variables.
            def {{ receiver.id }}_graphql_arguments_{{ name.id }}(%types) : ::Array(::GraphQL::Language::InputValueDefinition)
              %definitions = [] of ::GraphQL::Language::InputValueDefinition
              {% for argument, i in arguments %}
                {% unless argument[:context] %}
                  {% unless argument[:arg].default_value.is_a?(Nop) %}
                    # With its type, a literal converts as it does in a call,
                    # `1` to a Float64 or `:red` to a Color.
                    %default{i} : {{ argument[:arg].restriction }} = {{ argument[:arg].default_value }}
                  {% end %}
                  %definitions << %types.argument(
                    ::Union({{ argument[:arg].restriction }}), {{ argument[:name] }}, {{ argument[:description] }}, {{ argument[:deprecated] }},
                    {% unless argument[:arg].default_value.is_a?(Nop) %} %default{i} {% end %}
                  )
                {% end %}
              {% end %}
              %definitions
            end

            {% unless input %}
              # :nodoc:
              def {{ receiver.id }}_graphql_define_{{ name.id }}(%types) : ::GraphQL::Language::FieldDefinition
                %types.field(
                  {{ name }}, _graphql_arguments_{{ name.id }}(%types), %types.output(::Union({{ method.return_type }})),
                  {{ info["description"] }}, {{ info["deprecated"] }},
                )
              end
            {% end %}
          {% end %}

          # Calls the method with the arguments of a request.
          private def {{ (input ? "self." : "").id }}_graphql_call_{{ name.id }}(%arguments : ::Array(::GraphQL::Language::Argument), %context : ::GraphQL::Context?)
            {% for argument, i in arguments %}
              %value{i} =
                {% if argument[:context] %}
                  if %context.is_a?({{ argument[:arg].restriction }})
                    %context
                  else
                {% else %}
                  ::GraphQL::Internal::Input.argument(::Union({{ argument[:arg].restriction }}), %arguments, {{ argument[:name] }}) do
                {% end %}
                    {% if !argument[:arg].default_value.is_a?(Nop) %}
                      %default{i} : {{ argument[:arg].restriction }} = {{ argument[:arg].default_value }}
                      %default{i}
                    {% elsif argument[:context] %}
                      ::GraphQL::Internal::Input.missing(::Union({{ argument[:arg].restriction }}), {{ "the context is not a #{argument[:arg].restriction}" }})
                    {% else %}
                      ::GraphQL::Internal::Input.missing(::Union({{ argument[:arg].restriction }}), {{ "missing required #{(input ? "input value" : "argument").id} #{argument[:name].id}" }})
                    {% end %}
                  end
            {% end %}

            self.{{ (input ? "new" : method.name).id }}({% for argument, i in arguments %} {{ argument[:arg].name }}: %value{i}, {% end %})
          end

          {% arguments = arguments.reject { |argument| argument[:context] } %}
          {% if input %}
            # :nodoc:
            def self._graphql_new(%value : ::GraphQL::Language::InputObject) : self
              ::GraphQL::Internal::Input.check_fields(%value, ::Tuple.new({{ arguments.map { |argument| argument[:name] }.splat }}), ::GraphQL::Internal::Types.name(self))
              _graphql_call_{{ name.id }}(%value.arguments, nil)
            end
          {% elsif stream %}
            # :nodoc:
            @[::GraphQL::Internal::Fields::Resolver({{ name }}, abstract: {{ method.abstract? }}, stream: true)]
            def _graphql_subscribe_{{ name.id }}(%field : ::GraphQL::Language::Field, %context : ::GraphQL::Context) : ::GraphQL::Subscription
              ::GraphQL::Internal::Output.stream(::Union({{ method.return_type }}), ::Tuple.new({{ arguments.map { |argument| argument[:name] }.splat }}), %field, %context) do
                _graphql_call_{{ name.id }}(%field.arguments, %context)
              end
            end
          {% else %}
            # :nodoc:
            @[::GraphQL::Internal::Fields::Resolver({{ name }}, abstract: {{ method.abstract? }}, stream: false)]
            def _graphql_resolve_{{ name.id }}(%field : ::GraphQL::Language::Field, %context : ::GraphQL::Context, %response : ::GraphQL::Internal::Response) : ::Bool
              ::GraphQL::Internal::Output.field(::Union({{ method.return_type }}), ::Tuple.new({{ arguments.map { |argument| argument[:name] }.splat }}), %field, %context, %response) do
                _graphql_call_{{ name.id }}(%field.arguments, %context)
              end
            end
          {% end %}
        {% end %}
      {% end %}

      {% unless input || @type.module? %}
        # :nodoc:
        # Describes the fields declared on instance variables.
        def self._graphql_define_variables(types, fields) : ::Nil
          {% verbatim do %}
            {% for variable in @type.instance_vars %}
              {% if info = variable.annotation(::GraphQL::Field) %}
                {% name = info["name"] || variable.name.stringify.camelcase(lower: true) %}
                fields[{{ name }}] ||= types.field(
                  {{ name }}, [] of ::GraphQL::Language::InputValueDefinition,
                  types.output(typeof(::GraphQL::Internal::Types.some(::Union(self)).@{{ variable.name }})),
                  {{ info["description"] }}, {{ info["deprecated"] }},
                )
              {% end %}
            {% end %}
          {% end %}
        end
      {% end %}

      {% if info = @type.annotation(::GraphQL::Object) || @type.annotation(::GraphQL::Interface) || @type.annotation(::GraphQL::InputObject) %}
        # :nodoc:
        def self._graphql_description : ::String?
          {{ info["description"] }}
        end
      {% end %}
    end
  end
end
