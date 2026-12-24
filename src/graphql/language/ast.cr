module GraphQL
  module Language
    abstract class ASTNode
      # Where the node starts in the query source, in bytes, set by the parser
      # on the nodes errors refer to. Line and column are derived on demand,
      # since almost no node ever appears in an error.
      @source : String?
      @start : Int32?

      # Line and column once they are known, with the line in the upper half.
      # It is one number because several threads may set it at the same time,
      # and none of them must see one without the other.
      @location = 0_i64

      def initialize(@source : String? = nil, @start : Int32? = nil)
      end

      # 1-based line of the node in the query, if known.
      def line : Int32?
        location.try { |location| (location >> 32).to_i32! }
      end

      # 1-based column of the node in the query, in characters, if known.
      def column : Int32?
        location.try(&.to_i32!)
      end

      private def location : Int64?
        known = @location
        return known unless known == 0
        return unless (source = @source) && (start = @start)

        bytes = source.to_slice
        line = 1
        line_start = 0
        start.times do |i|
          case bytes[i].unsafe_chr
          when '\n'
            # ends a line
          when '\r'
            # so does this, but \r\n is one line break, counted at the \n
            next if bytes[i + 1]? === '\n'
          else
            next
          end
          line += 1
          line_start = i + 1
        end

        column = source.byte_slice(line_start, start - line_start).size + 1
        @location = line.to_i64 << 32 | column
      end

      macro values(args)
        property {{ args.map { |k, v| "#{k} : #{v}" }.join(",").id }}

        # Nodes are equal if they are of the same kind and have equal values,
        # wherever in a document they come from.
        def ==(other : self) : Bool
          return false unless self.class == other.class
          {% for name in args.keys %}
            return false unless @{{ name.id }} == other.@{{ name.id }}
          {% end %}
          {{ @type.superclass == ::GraphQL::Language::ASTNode ? true : "super".id }}
        end

        def hash(hasher)
          {% for name in args.keys %}
            hasher = @{{ name.id }}.hash(hasher)
          {% end %}
          {{ @type.superclass == ::GraphQL::Language::ASTNode ? "hasher".id : "super(hasher)".id }}
        end

        def initialize({{ args.keys.join(",").id }}, **rest)
          {%
            assignments = args.map do |k, v|
              if v.is_a?(Generic) && v.name.id == "Array"
                # widen e.g. Array(Field) to Array(Selection); an array that
                # already has the declared type is kept as is
                type = v.type_vars.first.id
                "@#{k.id} = #{k.id}.is_a?(#{v.id}) ? #{k.id} : #{k.id}.map(&.as(#{type}))"
              else
                "@#{k.id} = #{k.id}"
              end
            end
          %}

          {{ assignments.join("\n").id }}

          super(**rest)
        end
      end

      def children
        [] of ASTNode
      end

      def visit(block : ASTNode -> _)
        children.each do |c|
          case val = c
          when Array
            val.each(&.visit(block))
          when nil
          else
            val.visit(block)
          end
        end

        block.call(self)
      end
    end # ASTNode
  end
end
