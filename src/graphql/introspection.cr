require "./annotations"
require "./context"
require "./language"
require "./object_type"

module GraphQL
  module Introspection
    # :nodoc:
    module Deprecation
      def self.deprecated?(directives : Array(Language::Directive)) : Bool
        directives.any? { |d| d.name == "deprecated" }
      end

      def self.reason(directives : Array(Language::Directive)) : String?
        if directive = directives.find { |d| d.name == "deprecated" }
          if argument = directive.arguments.find { |a| a.name == "reason" }
            return argument.value.as?(String)
          end
          "No longer supported"
        end
      end
    end

    # :nodoc:
    # The types of a schema by name.
    class Types
      getter definitions = {} of String => Language::TypeDefinition

      def self.new(context : Context)
        new(context.document || raise "the context has not been used with a schema")
      end

      def initialize(document : Language::Document)
        document.definitions.each do |definition|
          @definitions[definition.name] = definition if definition.is_a?(Language::TypeDefinition)
        end
      end

      def [](name : String) : Type
        Type.new(self, @definitions[name])
      end

      def []?(name : String) : Type?
        @definitions[name]?.try { |definition| Type.new(self, definition) }
      end

      # The type a field or argument is declared with.
      def [](type : Language::Type) : Type
        type.is_a?(Language::WrapperType) ? Type.new(self, type) : self[type.as(Language::TypeName).name]
      end
    end

    @[GraphQL::Object(name: "__Schema")]
    class Schema
      include GraphQL::ObjectType

      @types : Types
      @query_type : String
      @mutation_type : String?
      @subscription_type : String?

      def self.new(context : Context)
        new(Types.new(context), context.query_type, context.mutation_type, context.subscription_type)
      end

      def initialize(@types, @query_type, @mutation_type, @subscription_type = nil)
      end

      @[GraphQL::Field]
      def description : String?
        nil
      end

      @[GraphQL::Field]
      def types : Array(GraphQL::Introspection::Type)
        @types.definitions.map { |_, definition| Type.new(@types, definition) }
      end

      @[GraphQL::Field]
      def query_type : GraphQL::Introspection::Type
        @types[@query_type]
      end

      @[GraphQL::Field]
      def mutation_type : GraphQL::Introspection::Type?
        @mutation_type.try { |name| @types[name] }
      end

      @[GraphQL::Field]
      def subscription_type : GraphQL::Introspection::Type?
        @subscription_type.try { |name| @types[name] }
      end

      @[GraphQL::Field]
      def directives : Array(GraphQL::Introspection::Directive)
        [
          GraphQL::Introspection::Directive.new(
            @types,
            Language::DirectiveDefinition.new(
              name: "skip",
              description: nil,
              locations: [
                DirectiveLocation::FIELD.to_s,
                DirectiveLocation::FRAGMENT_SPREAD.to_s,
                DirectiveLocation::INLINE_FRAGMENT.to_s,
              ],
              arguments: [
                Language::InputValueDefinition.new(
                  name: "if",
                  type: Language::NonNullType.new(of_type: Language::TypeName.new(name: "Boolean")),
                  default_value: nil,
                  directives: [] of GraphQL::Language::Directive,
                  description: nil,
                ),
              ]
            )
          ),
          GraphQL::Introspection::Directive.new(
            @types,
            Language::DirectiveDefinition.new(
              name: "include",
              description: nil,
              locations: [
                DirectiveLocation::FIELD.to_s,
                DirectiveLocation::FRAGMENT_SPREAD.to_s,
                DirectiveLocation::INLINE_FRAGMENT.to_s,
              ],
              arguments: [
                Language::InputValueDefinition.new(
                  name: "if",
                  type: Language::NonNullType.new(of_type: Language::TypeName.new(name: "Boolean")),
                  default_value: nil,
                  directives: [] of GraphQL::Language::Directive,
                  description: nil,
                ),
              ]
            )
          ),
          GraphQL::Introspection::Directive.new(
            @types,
            Language::DirectiveDefinition.new(
              name: "deprecated",
              description: nil,
              locations: [
                DirectiveLocation::FIELD_DEFINITION.to_s,
                DirectiveLocation::ARGUMENT_DEFINITION.to_s,
                DirectiveLocation::INPUT_FIELD_DEFINITION.to_s,
                DirectiveLocation::ENUM_VALUE.to_s,
              ],
              arguments: [
                Language::InputValueDefinition.new(
                  name: "reason",
                  type: Language::TypeName.new(name: "String"),
                  default_value: "No longer supported",
                  directives: [] of GraphQL::Language::Directive,
                  description: nil,
                ),
              ]
            )
          ),
          GraphQL::Introspection::Directive.new(
            @types,
            Language::DirectiveDefinition.new(
              name: "specifiedBy",
              description: nil,
              locations: [DirectiveLocation::SCALAR.to_s],
              arguments: [
                Language::InputValueDefinition.new(
                  name: "url",
                  type: Language::NonNullType.new(of_type: Language::TypeName.new(name: "String")),
                  default_value: nil,
                  directives: [] of GraphQL::Language::Directive,
                  description: nil,
                ),
              ]
            )
          ),
        ] of GraphQL::Introspection::Directive
      end
    end

    @[GraphQL::Object(name: "__Type")]
    class Type
      include GraphQL::ObjectType

      @types : Types
      @definition : Language::TypeDefinition | Language::WrapperType

      def initialize(@types, @definition : Language::TypeDefinition | Language::WrapperType)
      end

      @[GraphQL::Field]
      def kind : GraphQL::Introspection::TypeKind
        case @definition
        when Language::ObjectTypeDefinition
          TypeKind::OBJECT
        when Language::InputObjectTypeDefinition
          TypeKind::INPUT_OBJECT
        when Language::ScalarTypeDefinition
          TypeKind::SCALAR
        when Language::EnumTypeDefinition
          TypeKind::ENUM
        when Language::InterfaceTypeDefinition
          TypeKind::INTERFACE
        when Language::UnionTypeDefinition
          TypeKind::UNION
        when Language::NonNullType
          TypeKind::NON_NULL
        when Language::ListType
          TypeKind::LIST
        else
          raise GraphQL::TypeError.new("could not match any type")
        end
      end

      @[GraphQL::Field]
      def name : String?
        case definition = @definition
        when Language::ObjectTypeDefinition
          definition.name
        when Language::InputObjectTypeDefinition
          definition.name
        when Language::ScalarTypeDefinition
          definition.name
        when Language::EnumTypeDefinition
          definition.name
        when Language::InterfaceTypeDefinition
          definition.name
        when Language::UnionTypeDefinition
          definition.name
        end
      end

      @[GraphQL::Field]
      def description : String?
        case definition = @definition
        when Language::ObjectTypeDefinition
          definition.description
        when Language::InputObjectTypeDefinition
          definition.description
        when Language::ScalarTypeDefinition
          definition.description
        when Language::EnumTypeDefinition
          definition.description
        when Language::InterfaceTypeDefinition
          definition.description
        when Language::UnionTypeDefinition
          definition.description
        when Language::NonNullType
          nil
        when Language::ListType
          nil
        end
      end

      # SCALAR only
      @[GraphQL::Field(name: "specifiedByURL")]
      def specified_by_url : String?
        case definition = @definition
        when Language::ScalarTypeDefinition
          if directive = definition.directives.find { |d| d.name == "specifiedBy" }
            directive.arguments.find { |a| a.name == "url" }.try(&.value.as?(String))
          end
        end
      end

      # INPUT_OBJECT only
      @[GraphQL::Field]
      def is_one_of : Bool?
        @definition.is_a?(Language::InputObjectTypeDefinition) ? false : nil
      end

      # OBJECT and INTERFACE only
      @[GraphQL::Field]
      def fields(include_deprecated : Bool = false) : Array(GraphQL::Introspection::Field)?
        definitions = case definition = @definition
                      when Language::ObjectTypeDefinition    then definition.fields
                      when Language::InterfaceTypeDefinition then definition.fields
                      else                                        return
                      end

        definitions.compact_map do |f|
          next if !include_deprecated && Deprecation.deprecated?(f.directives)
          GraphQL::Introspection::Field.new(@types, f)
        end
      end

      # OBJECT and INTERFACE only
      @[GraphQL::Field]
      def interfaces : Array(GraphQL::Introspection::Type)?
        case definition = @definition
        when Language::ObjectTypeDefinition
          definition.interfaces.map { |name| @types[name] }
        when Language::InterfaceTypeDefinition
          [] of GraphQL::Introspection::Type
        end
      end

      # INTERFACE and UNION only
      @[GraphQL::Field]
      def possible_types : Array(GraphQL::Introspection::Type)?
        case definition = @definition
        when Language::InterfaceTypeDefinition
          @types.definitions.compact_map do |_, candidate|
            Type.new(@types, candidate) if candidate.is_a?(Language::ObjectTypeDefinition) && candidate.interfaces.includes?(definition.name)
          end
        when Language::UnionTypeDefinition
          definition.types.map { |type| @types[type] }
        end
      end

      # ENUM only
      @[GraphQL::Field]
      def enum_values(include_deprecated : Bool = false) : Array(GraphQL::Introspection::EnumValue)?
        case definition = @definition
        when Language::EnumTypeDefinition
          definition.fvalues.compact_map do |v|
            next if !include_deprecated && Deprecation.deprecated?(v.directives)
            EnumValue.new(@types, v)
          end
        end
      end

      # INPUT_OBJECT only
      @[GraphQL::Field]
      def input_fields(include_deprecated : Bool = false) : Array(GraphQL::Introspection::InputValue)?
        case definition = @definition
        when Language::InputObjectTypeDefinition
          definition.fields.compact_map do |f|
            next if !include_deprecated && Deprecation.deprecated?(f.directives)
            GraphQL::Introspection::InputValue.new(@types, f)
          end
        end
      end

      # NON_NULL and LIST only
      @[GraphQL::Field]
      def of_type : GraphQL::Introspection::Type?
        case definition = @definition
        when Language::NonNullType, Language::ListType
          @types[definition.of_type]
        end
      end
    end

    @[GraphQL::Object(name: "__Field")]
    class Field
      include GraphQL::ObjectType

      @types : Types
      @definition : GraphQL::Language::FieldDefinition

      def initialize(@types, @definition)
      end

      # NON_NULL and LIST only
      @[GraphQL::Field]
      def name : String
        @definition.name
      end

      @[GraphQL::Field]
      def description : String?
        @definition.description
      end

      @[GraphQL::Field]
      def args(include_deprecated : Bool = false) : Array(GraphQL::Introspection::InputValue)
        @definition.arguments.compact_map do |a|
          next if !include_deprecated && Deprecation.deprecated?(a.directives)
          InputValue.new(@types, a)
        end
      end

      @[GraphQL::Field]
      def type : GraphQL::Introspection::Type
        @types[@definition.type]
      end

      @[GraphQL::Field]
      def is_deprecated : Bool
        Deprecation.deprecated?(@definition.directives)
      end

      @[GraphQL::Field]
      def deprecation_reason : String?
        Deprecation.reason(@definition.directives)
      end
    end

    @[GraphQL::Object(name: "__InputValue")]
    class InputValue
      include GraphQL::ObjectType

      @types : Types
      @definition : Language::InputValueDefinition

      def initialize(@types, @definition)
      end

      @[GraphQL::Field]
      def name : String
        @definition.name
      end

      @[GraphQL::Field]
      def description : String?
        @definition.description
      end

      @[GraphQL::Field]
      def type : GraphQL::Introspection::Type
        @types[@definition.type]
      end

      @[GraphQL::Field]
      def default_value : String?
        Language::Generation.generate(@definition.default_value) unless @definition.default_value.nil?
      end

      @[GraphQL::Field]
      def is_deprecated : Bool
        Deprecation.deprecated?(@definition.directives)
      end

      @[GraphQL::Field]
      def deprecation_reason : String?
        Deprecation.reason(@definition.directives)
      end
    end

    @[GraphQL::Object(name: "__EnumValue")]
    class EnumValue
      include GraphQL::ObjectType

      @types : Types
      @definition : Language::EnumValueDefinition

      def initialize(@types, @definition)
      end

      @[GraphQL::Field]
      def name : String
        @definition.name
      end

      @[GraphQL::Field]
      def description : String?
        @definition.description
      end

      @[GraphQL::Field]
      def is_deprecated : Bool
        Deprecation.deprecated?(@definition.directives)
      end

      @[GraphQL::Field]
      def deprecation_reason : String?
        Deprecation.reason(@definition.directives)
      end
    end

    @[GraphQL::Object(name: "__Directive")]
    class Directive
      include GraphQL::ObjectType

      @types : Types
      @definition : Language::DirectiveDefinition

      def initialize(@types, @definition)
      end

      @[GraphQL::Field]
      def name : String
        @definition.name
      end

      @[GraphQL::Field]
      def description : String?
        @definition.description
      end

      @[GraphQL::Field]
      def locations : Array(GraphQL::Introspection::DirectiveLocation)
        @definition.locations.map { |name| DirectiveLocation.parse(name) }
      end

      @[GraphQL::Field]
      def args(include_deprecated : Bool = false) : Array(GraphQL::Introspection::InputValue)
        @definition.arguments.compact_map do |a|
          next if !include_deprecated && Deprecation.deprecated?(a.directives)
          InputValue.new(@types, a)
        end
      end

      @[GraphQL::Field]
      def is_repeatable : Bool
        @definition.repeatable?
      end
    end

    @[GraphQL::Enum(name: "__TypeKind")]
    enum TypeKind
      SCALAR
      OBJECT
      INTERFACE
      UNION
      ENUM
      INPUT_OBJECT
      LIST
      NON_NULL
    end

    @[GraphQL::Enum(name: "__DirectiveLocation")]
    enum DirectiveLocation
      QUERY
      MUTATION
      SUBSCRIPTION
      FIELD
      FRAGMENT_DEFINITION
      FRAGMENT_SPREAD
      INLINE_FRAGMENT
      SCHEMA
      SCALAR
      OBJECT
      FIELD_DEFINITION
      ARGUMENT_DEFINITION
      INTERFACE
      UNION
      ENUM
      ENUM_VALUE
      INPUT_OBJECT
      INPUT_FIELD_DEFINITION
    end
  end
end
