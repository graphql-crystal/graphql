require "./introspection"
require "./internal/schema_builder"
require "./scalars"

# Included in the root types of a schema, to describe it.
module GraphQL::Document
  macro included
    macro finished
      {% verbatim do %}
      {% verbatim do %}
        # :nodoc:
        # Describes this type and every type it leads to, except those already
        # in `owners`, to which it adds the new ones.
        def _graphql_definitions(owners : ::Hash(::String, ::String)) : ::Array(::GraphQL::Language::TypeDefinition)
          {% unless @type.abstract? || ([@type] + @type.ancestors).any?(&.annotation(::GraphQL::Object)) %}
            {% raise "GraphQL: #{@type} is missing a GraphQL::Object annotation" %}
          {% end %}

          types = ::GraphQL::Internal::SchemaBuilder(self).new(owners)
          types.define(::Union(self)) do
            ::GraphQL::Language::ObjectTypeDefinition.new(
              name: ::GraphQL::Internal::Types.name(::Union(self)),
              fields: types.fields(::Union(self), self),
              interfaces: self.class._graphql_interfaces(::Union(self), types),
              directives: [] of ::GraphQL::Language::Directive,
              description: self.class._graphql_description,
            )
          end
          types.define(::GraphQL::Introspection::Schema)
          types.define(::GraphQL::Scalars::String)
          types.define(::GraphQL::Scalars::Boolean)
          types.define(::GraphQL::Scalars::Float)
          types.define(::GraphQL::Scalars::Int)
          types.define(::GraphQL::Scalars::ID)
          types.definitions.sort_by!(&.name)
        end

        # The following methods belong to the schema, not to this type. They
        # are here because they refer to types by name, and to constants used in
        # annotations, which have to be visible from where the code is.

        # :nodoc:
        def self._graphql_definition(type : T.class, types) : ::GraphQL::Language::TypeDefinition forall T
          {% begin %}
            {%
              exact = T.subclasses.empty? ? (T.abstract? ? T.superclass.subclasses.find { |type| T <= type } : T) : T.subclasses.first.superclass
              info = exact.annotation(::GraphQL::Object) || exact.annotation(::GraphQL::Interface) || exact.annotation(::GraphQL::Union) ||
                     exact.annotation(::GraphQL::Enum) || exact.annotation(::GraphQL::InputObject) || exact.annotation(::GraphQL::Scalar)
            %}
            name = ::GraphQL::Internal::Types.name(T)
            description = {% if T.class.has_method?("_graphql_description") %} T._graphql_description {% else %} {{ info["description"] }} {% end %}
            directives = [] of ::GraphQL::Language::Directive

            {% if exact == @type %}
              raise "the root type describes itself"
            {% elsif exact.annotation(::GraphQL::Object) %}
              ::GraphQL::Language::ObjectTypeDefinition.new(name: name, description: description, directives: directives,
                fields: types.fields(T), interfaces: _graphql_interfaces(T, types))
            {% elsif exact.annotation(::GraphQL::Interface) %}
              _graphql_members(T, types)
              ::GraphQL::Language::InterfaceTypeDefinition.new(name: name, description: description, directives: directives,
                fields: _graphql_interface_fields(T, types))
            {% elsif exact.annotation(::GraphQL::Union) %}
              ::GraphQL::Language::UnionTypeDefinition.new(name: name, description: description, directives: directives,
                types: _graphql_members(T, types).sort!.map { |member| ::GraphQL::Language::TypeName.new(name: member) })
            {% elsif exact.annotation(::GraphQL::InputObject) %}
              {% unless T.class.has_method?("_graphql_arguments_initialize") %}
                {% raise "GraphQL: #{T} must inherit GraphQL::BaseInputObject and have an initialize method with a GraphQL::Field annotation" %}
              {% end %}
              ::GraphQL::Language::InputObjectTypeDefinition.new(name: name, description: description, directives: directives,
                fields: T._graphql_arguments_initialize(types))
            {% elsif exact.annotation(::GraphQL::Enum) %}
              values = [] of ::GraphQL::Language::EnumValueDefinition
              {% for constant in exact.constants %}
                {% value = info["values"] && info["values"][constant] %}
                values << ::GraphQL::Language::EnumValueDefinition.new(
                  name: {{ constant.stringify }},
                  directives: types.deprecation({{ value && value["deprecated"] }}),
                  selection: nil,
                  description: {{ value && value["description"] }},
                )
              {% end %}
              ::GraphQL::Language::EnumTypeDefinition.new(name: name, description: description, directives: directives,
                fvalues: values.sort_by!(&.name))
            {% else %}
              {% if url = info["specified_by_url"] %}
                directives << ::GraphQL::Language::Directive.new(name: "specifiedBy", arguments: [::GraphQL::Language::Argument.new("url", {{ url }})])
              {% end %}
              ::GraphQL::Language::ScalarTypeDefinition.new(name: name, description: description, directives: directives)
            {% end %}
          {% end %}
        end

        # :nodoc:
        # Describes the fields of the interface `T`. `Internal::Fields` does that
        # where they are declared, but only for a module that an object type has
        # made include it. A private one cannot be, and one that nothing
        # implements has not been. The types and default values of their fields
        # have to be visible from here.
        def self._graphql_interface_fields(type : T.class, types) : ::Array(::GraphQL::Language::FieldDefinition) forall T
          fields = [] of ::GraphQL::Language::FieldDefinition
          {% begin %}
            {%
              methods = [] of Nil
              ([T] + T.ancestors).each do |owner|
                if owner.module? && !::GraphQL::Internal::Fields.includers.includes?(owner)
                  methods = methods + owner.methods.select(&.annotation(::GraphQL::Field))
                end
              end
            %}
            {% for method, m in methods %}
              {%
                info = method.annotation(::GraphQL::Field)
                raise "GraphQL: #{T}##{method.name} must have a return type" if method.return_type.is_a?(Nop)
              %}
              arguments = [] of ::GraphQL::Language::InputValueDefinition
              {% for arg, i in method.args.reject(&.name.empty?) %}
                {% raise "GraphQL: #{T}##{method.name} args must have type restriction" if arg.restriction.is_a?(Nop) %}
                {%
                  type = parse_type("::Union(#{arg.restriction})").resolve
                  info_for_arg = info["arguments"] && info["arguments"][arg.name.id]
                %}
                {% unless type.union_types.any? { |t| t <= ::GraphQL::Context } %}
                  {% unless arg.default_value.is_a?(Nop) %}
                    %default{m, i} : {{ arg.restriction }} = {{ arg.default_value }}
                  {% end %}
                  arguments << types.argument(
                    ::Union({{ arg.restriction }}), {{ info_for_arg && info_for_arg["name"] || arg.name.stringify.camelcase(lower: true) }},
                    {{ info_for_arg && info_for_arg["description"] }}, {{ info_for_arg && info_for_arg["deprecated"] }},
                    {% unless arg.default_value.is_a?(Nop) %} %default{m, i} {% end %}
                  )
                {% end %}
              {% end %}
              fields << types.field(
                {{ info["name"] || method.name.stringify.gsub(/[?!]$/, "").camelcase(lower: true) }}, arguments,
                types.output(::Union({{ method.return_type }})), {{ info["description"] }}, {{ info["deprecated"] }},
              )
            {% end %}
          {% end %}
          fields.concat(types.fields(T)).uniq(&.name).sort_by!(&.name)
        end

        # :nodoc:
        # Describes the interfaces of the object type `T` and returns their names.
        def self._graphql_interfaces(type : T.class, types) : ::Array(::String) forall T
          names = [] of ::String
          {% for interface in T.ancestors.select(&.annotation(::GraphQL::Interface)) %}
            {% global = "::#{interface.name}" %}
            names << types.define({{ (parse_type(global).resolve? == interface ? global : interface.name.split("::").last).id }}).name
          {% end %}
          names.uniq
        end

        # :nodoc:
        # Describes the object types of the interface or union `T` and returns
        # their names. They may have joined it by way of another module.
        def self._graphql_members(type : T.class, types) : ::Array(::String) forall T
          names = [] of ::String
          {% begin %}
            {%
              related = [T.subclasses.empty? ? (T.abstract? ? T.superclass.subclasses.find { |type| T <= type } : T) : T.subclasses.first.superclass]
              # grows while it is gone through
              related.each do |type|
                (type.module? ? type.includers : type.subclasses).each do |other|
                  related << other if other.type_vars.empty? && !related.includes?(other)
                end
              end
              members = related.select(&.annotation(::GraphQL::Object))
              raise "GraphQL: union #{T} has no member types" if members.empty? && T.annotation(::GraphQL::Union)
            %}
            {% for member in members %}
              {% global = "::#{member.name}" %}
              names << types.define({{ (parse_type(global).resolve? == member ? global : member.name.split("::").last).id }}).name
            {% end %}
          {% end %}
          names.uniq
        end
      {% end %}
      {% end %}
    end
  end
end
