require "./annotations"
require "./context"
require "./language"
require "./internal/fields"
require "./internal/plan_for"

module GraphQL::ObjectType
  macro included
    macro finished
      {% verbatim do %}
      {% verbatim do %}
        # Fields this type inherits from one that is not an object type, such as
        # an interface, are generated there. That works for types that can be
        # named from the top level. The fields of others, which are private or
        # generic, are generated in the types that inherit them.
        {% for ancestor in @type.ancestors %}
          {% if !::GraphQL::Internal::Fields.includers.includes?(ancestor) && ancestor.type_vars.empty? &&
                  ancestor.methods.any?(&.annotation(::GraphQL::Field)) && parse_type("::#{ancestor.name}").resolve? == ancestor %}
            {{ (ancestor.module? ? "module" : ancestor.struct? ? "struct" : "class").id }} ::{{ ancestor.name }}
              include ::GraphQL::Internal::Fields
            end
          {% end %}
        {% end %}

        include ::GraphQL::Internal::Fields
      {% end %}
      {% end %}
    end
  end

  # :nodoc:
  # The name of this type.
  def _graphql_name : String
    {% @type %} # so that there is a version of this method for each type
    Internal::Types.name(::Union(self))
  end

  # :nodoc:
  # The names of the interfaces and unions this type belongs to.
  def _graphql_abstract_names : Array(String)
    {% @type %}
    Internal::Types.abstract_names(::Union(self))
  end

  # :nodoc:
  # Writes the fields that `field` selects on this object, for a field that
  # may return objects of different types.
  def _graphql_write(field : Language::Field, context : Context, response : Internal::Response) : Bool
    {% @type %}
    Internal::PlanFor(::Union(self)).for(field).write(self, context, response)
  end

  # :nodoc:
  # Writes the result of an operation, of which this object is the root. With
  # `serial`, each field is complete before the next one starts, as the spec
  # requires for mutations.
  def _graphql_execute(selections : Array(Language::Selection), context : Context, response : Internal::Response, serial : Bool = false) : Bool
    {% @type %}
    Internal::PlanFor(::Union(self)).new(selections).write(self, context, response, serial)
  end

  # :nodoc:
  # The value of a field declared on an instance variable, `{variable: nil}`.
  # Passing its name as a type allows for calling a private getter.
  def _graphql_read(variable : T) forall T
    {% begin %}
      {% name = T.keys.first %}
      {% if @type.has_method?(name.stringify) %}
        self.{{ name.id }}
      {% elsif @type.has_method?("#{name.id}?") %}
        self.{{ name.id }}?
      {% else %}
        @{{ name.id }}
      {% end %}
    {% end %}
  end
end

module GraphQL
  abstract class BaseObject
    macro inherited
      include ::GraphQL::ObjectType
    end
  end
end
