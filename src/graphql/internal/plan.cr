# :nodoc:
module GraphQL::Internal
  # What a selection set comes to for objects of one type: the fields to
  # resolve, with fragments and directives dealt with. The answer is the same
  # for every object, so it is kept with the field that has the selection set.
  abstract class Plan
    # The plan for objects of another type, if there is one.
    getter other : Plan?

    def initialize(@other)
    end
  end
end
