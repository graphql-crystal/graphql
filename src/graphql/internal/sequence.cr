require "../context"
require "./response"

# :nodoc:
module GraphQL::Internal
  # Values that are written one after the other but do not depend on each
  # other: the elements of a list or the fields of an object.
  #
  # An including type provides
  # - `size`
  # - `write_value(index, response)`, which writes a value and returns whether
  #   that worked out
  # - `segment(index)`, which stands for the value in the path of an error
  # - `waits?(index)`, whether writing the value may block the fiber
  module Sequence
    # Writes the values between `brackets`, and as many at the same time as
    # `context` allows unless they are `serial`. All are resolved in any case,
    # so that all errors are known. If one did not work out, nothing is
    # written and false is returned.
    def write(response : Response, context : Context, brackets : String, serial : Bool) : Bool
      start = response.bytesize
      response.write_byte(brackets.byte_at(0))
      complete = serial || context.max_concurrency <= 1 ? write_in_turn(response) : write_concurrently(response, context)
      response.write_byte(brackets.byte_at(1))
      response.truncate(start) unless complete
      complete
    end

    private def write_in_turn(response : Response) : Bool
      complete = true
      size.times { |i| complete = false unless write(i, response) }
      complete
    end

    private def write_concurrently(response : Response, context : Context) : Bool
      # This fiber takes care of the last value that may block. It would have
      # nothing else to do than wait for the others.
      last = size - 1
      while last >= 0 && !waits?(last)
        last -= 1
      end

      complete = true
      parts = [] of Part
      target = response

      size.times do |i|
        if i < last && waits?(i) && context._graphql_acquire?
          parts << fork(i, context)
          target = nil
        else
          # what follows a part that is still being written is set aside
          unless target
            parts << Part.new
            target = parts.last.response
          end
          complete = false unless write(i, target)
        end
      end

      parts.each { |part| complete = false unless part.join(response) }
      complete
    end

    private def write(index : Int32, response : Response) : Bool
      response.write_byte(','.ord.to_u8!) if index > 0
      count = response.errors.size
      complete = write_value(index, response)
      response.prefix_errors(count, segment(index)) if response.errors.size > count
      complete
    end

    private def fork(index : Int32, context : Context) : Part
      # Capacity 1 lets the fiber finish even if nobody waits for it any more,
      # because another value raised.
      done = Channel(Bool | ::Exception).new(1)
      part = Part.new(done)

      spawn do
        outcome = begin
          write(index, part.response)
        rescue error
          error
        end
        context._graphql_release
        done.send(outcome)
      end

      part
    end

    # A stretch of the response that is written on its own.
    private class Part
      getter response = Response.new

      def initialize(@done : Channel(Bool | ::Exception)? = nil)
      end

      # Waits until the part is written and adds it to `response`. Returns
      # whether it worked out, and raises what the application lets through.
      def join(response : Response) : Bool
        outcome = @done.try(&.receive)
        raise outcome if outcome.is_a?(::Exception)
        response.append(@response)
        outcome != false
      end
    end
  end
end
