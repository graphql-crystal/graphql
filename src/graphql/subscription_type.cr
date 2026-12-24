module GraphQL::SubscriptionType
  macro included
    macro finished
      include ::GraphQL::Document
    end
  end

  # :nodoc:
  # Starts the stream for a subscription operation's selection set. Returns
  # nil after adding the reason to `errors` if that is not possible.
  def _graphql_subscribe(context, selections : Array(::GraphQL::Language::Selection), errors : Array(::GraphQL::Error)) : ::GraphQL::Subscription?
    fields = _graphql_collect_fields(selections, errors)
    return unless errors.empty?

    unless fields.size == 1
      errors << ::GraphQL::Error.new("subscription operations must select exactly one root field")
      return
    end

    field = fields.first
    begin
      _graphql_subscribe_field(context, field)
    rescue ex
      message = ex.is_a?(::GraphQL::Exception) ? ex.message : context.handle_exception(ex)
      errors << ::GraphQL::Error.new(message || "subscription failed", field._alias || field.name, field)
      nil
    end
  end
end

module GraphQL
  abstract class BaseSubscription
    macro inherited
      include GraphQL::ObjectType
      include GraphQL::SubscriptionType
    end
  end
end
