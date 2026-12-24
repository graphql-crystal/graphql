require "../annotations"

# :nodoc:
module GraphQL::Internal
  # Answers questions about Crystal types from a GraphQL point of view.
  #
  # Types are passed as arguments, which lets the compiler resolve them where
  # they are written. If `T` is abstract or has subclasses, the compiler may hand
  # a macro the type of "`T` or any of its subclasses", which carries no
  # annotations. The class itself is then the superclass of any subclass, or
  # found next to its siblings if it has none. Hence the lines computing `exact`
  # here and in other generic methods.
  module Types
    # Stands for a `T` other than nil in `typeof`. Not meant to be called.
    def self.some(type : T.class) : T forall T
      value = uninitialized T
      raise "" if value.nil?
      value
    end

    def self.nilable?(type : T.class) : Bool forall T
      {{ T.nilable? }}
    end

    # The GraphQL name of a type.
    def self.name(type : T.class) : String forall T
      identity(T)[0]
    end

    # The GraphQL name of a type and the Crystal type that has it. A class that
    # is not annotated stands for the closest object type it inherits from.
    def self.identity(type : T.class) : {String, String} forall T
      {% begin %}
        {%
          exact = T.subclasses.empty? ? (T.abstract? ? T.superclass.subclasses.find { |type| T <= type } : T) : T.subclasses.first.superclass
          owner = exact
          info = exact.annotation(::GraphQL::Object) || exact.annotation(::GraphQL::Interface) || exact.annotation(::GraphQL::Union) ||
                 exact.annotation(::GraphQL::Enum) || exact.annotation(::GraphQL::InputObject) || exact.annotation(::GraphQL::Scalar)
          if !info && (parent = exact.ancestors.find(&.annotation(::GraphQL::Object)))
            owner = parent
            info = parent.annotation(::GraphQL::Object)
          end
          name = info && info["name"] || owner.name.split("::").last
          if name.is_a?(StringLiteral) && !(name =~ /^[_A-Za-z][_0-9A-Za-z]*$/)
            raise "GraphQL: #{owner} needs a name that is valid in GraphQL, set with `name` in its annotation"
          end
        %}
        { {{ name }}, {{ owner.name.stringify }} }
      {% end %}
    end

    # Names of the interfaces and unions an object type belongs to.
    def self.abstract_names(type : T.class) : Array(String) forall T
      {% begin %}
        {%
          names = T.ancestors.map do |ancestor|
            info = ancestor.annotation(::GraphQL::Interface) || ancestor.annotation(::GraphQL::Union)
            info && (info["name"] || ancestor.name.split("::").last)
          end
        %}
        {{ names.select { |name| name }.uniq }} of String
      {% end %}
    end

    # Whether a field of this type, or a list of it, selects subfields.
    def self.composite?(type : Array(T).class) : Bool forall T
      composite?(T)
    end

    # :ditto:
    def self.composite?(type : T.class) : Bool forall T
      {% begin %}
        {% exact = T.subclasses.empty? ? (T.abstract? ? T.superclass.subclasses.find { |type| T <= type } : T) : T.subclasses.first.superclass %}
        {% if T.nilable? %}
          composite?(typeof(some(T)))
        {% else %}
          {{ !!(exact.annotation(::GraphQL::Object) || exact.annotation(::GraphQL::Interface) || exact.annotation(::GraphQL::Union)) }}
        {% end %}
      {% end %}
    end

    # The name an enum value is declared with, or nil for a number the enum
    # has no name for.
    def self.enum_name(type : T.class, value) : String? forall T
      {% begin %}
        case value
        {% for constant in T.constants %}
        when T::{{ constant }} then {{ constant.stringify }}
        {% end %}
        end
      {% end %}
    end

    # The enum value declared as `name`. Without one, `name` may also differ
    # in case and underscores.
    def self.enum_value(type : T.class, name : String) : T? forall T
      {% begin %}
        case name
        {% for constant in T.constants %}
        when {{ constant.stringify }} then T::{{ constant }}
        {% end %}
        else
          T.parse?(name)
        end
      {% end %}
    end
  end
end
