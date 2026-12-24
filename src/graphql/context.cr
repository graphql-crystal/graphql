require "./language"

module GraphQL
  class Context
    # Maximum number of fields a single operation may select, counted
    # statically across the whole selection tree with fragments expanded.
    # `nil` (the default) disables the check. An operation that exceeds the
    # limit is rejected before any resolver runs.
    property max_complexity : Int32? = nil

    # Number of fields the executed operation selected, filled in by
    # `Schema#execute` before resolution starts.
    property complexity = 0

    # Maximum nesting of selection sets, lists and input objects a query may
    # have, with fragments expanded. A query beyond it is answered with an
    # error. The default of 100 is far above what real queries use, and
    # protects the process: nesting a few thousand levels deep would otherwise
    # overflow the stack.
    property max_depth : Int32 = Language::DEFAULT_MAX_DEPTH
    property fragments : Array(Language::FragmentDefinition) = [] of Language::FragmentDefinition
    property query_type : String = ""
    property mutation_type : String? = nil
    property subscription_type : String? = nil
    property document : Language::Document?

    # Maximum number of fibers this execution may use at once to resolve
    # fields and array elements concurrently.
    #
    # `0` (the default) resolves everything sequentially in the calling fiber.
    # A value above one lets up to that many resolvers run concurrently, one of
    # them in the calling fiber. Once the budget is used up, further work runs
    # inline in the fiber that requested it, so nesting can never deadlock and
    # a single query can never fan out into an unbounded number of fibers.
    #
    # Pick a value that your downstream resources can sustain. For example,
    # resolvers that check out database connections should stay below the
    # connection pool size.
    property max_concurrency : Int32 = 0

    @in_flight = Atomic(Int32).new(0)

    # Number of resolver fibers spawned by this execution that have not yet
    # finished.
    def in_flight : Int32
      @in_flight.get
    end

    # Called with every exception a field raises, to get the message that goes
    # into the errors of the response. With `nil`, the field is null without an
    # error to explain it. An exception raised here leaves `Schema#execute`.
    def handle_exception(ex : ::Exception) : String?
      ex.message || ex.class.name
    end

    # :nodoc:
    # Reserves one unit of the concurrency budget for another fiber. Never
    # blocks.
    def _graphql_acquire? : Bool
      loop do
        current = @in_flight.get
        # the calling fiber takes one, too
        return false if current >= @max_concurrency - 1
        return true if @in_flight.compare_and_set(current, current + 1)[1]
      end
    end

    # :nodoc:
    def _graphql_release : Nil
      @in_flight.sub(1)
    end
  end
end
