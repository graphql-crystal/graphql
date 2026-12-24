require "./document"
require "./object_type"
require "./subscription"
require "./internal/field_collector"

module GraphQL::SubscriptionType
  macro included
    macro finished
      include ::GraphQL::Document
    end
  end

  # :nodoc:
  # Starts the stream for a subscription operation's selection set. Returns
  # nil after adding the reason to `errors` if that is not possible.
  def _graphql_subscribe(selections : Array(Language::Selection), context : Context, errors : Array(Error)) : Subscription?
    collector = Internal::FieldCollector.new(_graphql_name, _graphql_abstract_names, errors)
    collector.collect(selections)
    return unless errors.empty?

    unless collector.fields.size == 1
      errors << Error.new("subscription operations must select exactly one root field")
      return
    end

    field = collector.fields.first
    begin
      _graphql_subscribe(field, context)
    rescue ex
      message = ex.is_a?(Exception) ? ex.message : context.handle_exception(ex)
      errors << Error.new(message || "subscription failed", field._alias || field.name, field)
      nil
    end
  end

  private def _graphql_subscribe(field : Language::Field, context : Context) : Subscription
    {% begin %}
      case field.name
      {% for owner in [@type] + @type.ancestors %}
        {% for method in owner.methods %}
          {% if (info = method.annotation(Internal::Fields::Resolver)) && info[:stream] %}
            when {{ info[0] }}
              {{ method.name }}(field, context)
          {% end %}
        {% end %}
      {% end %}
      else
        raise TypeError.new("Field is not defined: #{field.name}")
      end
    {% end %}
  end
end

module GraphQL
  abstract class BaseSubscription
    macro inherited
      include ::GraphQL::ObjectType
      include ::GraphQL::SubscriptionType
    end
  end
end
