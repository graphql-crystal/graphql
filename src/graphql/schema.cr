require "./language"
require "./query_type"
require "./mutation_type"
require "./subscription_type"
require "./subscription"
require "./internal/preparation"
require "./internal/response"

module GraphQL
  class Schema
    getter document : Language::Document
    @query : QueryType
    @mutation : MutationType?
    @subscription : SubscriptionType?

    def initialize(@query : QueryType, @mutation : MutationType? = nil, @subscription : SubscriptionType? = nil)
      # GraphQL name => Crystal type
      owners = {} of String => String
      @document = Language::Document.new([] of Language::Definition)
      {@query, @mutation, @subscription}.each do |root|
        @document.definitions.concat(root._graphql_definitions(owners)) if root
      end
    end

    # Parses and validates the request and resolves its variables. Returns
    # the operation to run, or nil after adding the reason to `errors`.
    private def prepare(query : String, variables : Hash(String, JSON::Any)?, operation_name : String?, context : Context, errors : Array(Error)) : Language::OperationDefinition?
      document = begin
        Language.parse(query, max_depth: context.max_depth)
      rescue ex : ParserError
        errors << Error.new(ex.message || "syntax error")
        return
      end

      context.query_type = @query._graphql_name
      context.mutation_type = @mutation.try &._graphql_name
      context.subscription_type = @subscription.try &._graphql_name
      context.document = @document
      # an application may use a context more than once
      context.fragments = [] of Language::FragmentDefinition

      first_operation = nil
      named_operation = nil
      operation_count = 0
      fragments = {} of String => Language::FragmentDefinition

      document.definitions.each do |definition|
        case definition
        when Language::OperationDefinition
          operation_count += 1
          first_operation ||= definition
          named_operation = definition if operation_name && definition.name == operation_name
        when Language::FragmentDefinition
          context.fragments << definition
          name = definition.name
          fragments[name] = definition if name && !fragments.has_key?(name)
        end
      end

      operation = if operation_count == 0
                    errors << Error.new("query does not contain an operation")
                    return
                  elsif (single = first_operation) && operation_name.nil? && operation_count == 1
                    single
                  elsif operation_name.nil?
                    errors << Error.new("sent more than one operation but did not set operation name")
                    return
                  elsif named_operation
                    named_operation
                  else
                    errors << Error.new("could not find operation with name #{operation_name}")
                    return
                  end

      # a query without a `$` cannot refer to a variable
      values = Internal::Variables.new(operation.variables, variables, errors) if query.includes?('$')

      begin
        context.complexity = Internal::Preparation.new(fragments, values, context.max_depth).run(operation)
      rescue Internal::Preparation::TooDeep
        errors.clear
        errors << Error.new("query nesting depth exceeds #{context.max_depth}")
        return
      end

      if (max = context.max_complexity) && context.complexity > max
        errors << Error.new("operation complexity #{context.complexity} exceeds the maximum of #{max}")
      end

      errors.empty? ? operation : nil
    end

    # Starts a subscription. Each value the resolver's channel produces is
    # delivered as one response document. A request that cannot be started
    # yields a subscription that delivers a single error response and is
    # already closed.
    def subscribe(query : String, variables : Hash(String, JSON::Any)? = nil, operation_name : String? = nil, context = Context.new) : Subscription
      errors = [] of GraphQL::Error
      operation = prepare(query, variables, operation_name, context, errors)

      if operation && operation.operation_type != "subscription"
        errors << Error.new("#{operation.operation_type} operations must be run with Schema#execute")
      elsif operation && (subscription = start(operation, context, errors))
        return subscription
      end

      Subscription.failed(errors)
    end

    private def start(operation : Language::OperationDefinition, context, errors : Array(Error)) : Subscription?
      if root = @subscription
        root._graphql_subscribe(operation.selections, context, errors)
      else
        errors << Error.new("subscription operations are not supported")
        nil
      end
    end

    # :nodoc:
    # Runs the operation a request selects, whatever its type. Returns the
    # response, the running subscription, or why the request cannot be run.
    def _graphql_run(query : String, variables : Hash(String, JSON::Any)?, operation_name : String?, context) : String | Subscription | Array(Error)
      errors = [] of GraphQL::Error
      return errors unless operation = prepare(query, variables, operation_name, context, errors)
      return start(operation, context, errors) || errors if operation.operation_type == "subscription"

      respond(operation, context, errors).try(&.to_s) || errors
    end

    def execute(query : String, variables : Hash(String, JSON::Any)? = nil, operation_name : String? = nil, context = Context.new) : String
      run(query, variables, operation_name, context).to_s
    end

    def execute(io : IO, query : String, variables : Hash(String, JSON::Any)? = nil, operation_name : String? = nil, context = Context.new) : Nil
      run(query, variables, operation_name, context).to_s(io)
    end

    private def run(query : String, variables : Hash(String, JSON::Any)?, operation_name : String?, context : Context) : Internal::Response
      errors = [] of GraphQL::Error
      operation = prepare(query, variables, operation_name, context, errors)
      response = respond(operation, context, errors) if operation
      response || Internal::Response.failed(errors)
    end

    # Resolves `operation` and returns the response, or nil after adding the
    # reason to `errors` if the schema does not support it.
    private def respond(operation : Language::OperationDefinition, context : Context, errors : Array(Error)) : Internal::Response?
      serial = false
      root = case operation.operation_type
             when "query"
               @query
             when "mutation"
               serial = true
               @mutation
             when "subscription"
               errors << Error.new("subscription operations must be started with Schema#subscribe")
               return
             end

      unless root
        errors << Error.new("#{operation.operation_type} operations are not supported")
        return
      end

      response = Internal::Response.new
      response.document { root._graphql_execute(operation.selections, context, response, serial) }
      response
    end
  end
end
