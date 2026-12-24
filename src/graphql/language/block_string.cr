# Block strings, `"""like this"""`, whose value is not simply the text between
# the quotes.
module GraphQL::Language::BlockString
  # Value of a block string with `raw` between its quotes: without the
  # indentation that all lines but the first have in common, and without blank
  # lines at either end. This is `BlockStringValue` in the spec.
  def self.value(raw : String) : String
    lines = split_lines(raw)

    # blank lines do not count, and may be shorter than the indentation
    indent = lines.skip(1).compact_map { |line| indentation(line) unless blank?(line) }.min?
    lines.map_with_index! { |line, i| i == 0 ? line : line.byte_slice(Math.min(indent, line.bytesize)) } if indent

    first = lines.index { |line| !blank?(line) }
    last = lines.rindex { |line| !blank?(line) }
    first && last ? lines[first..last].join('\n') : ""
  end

  # `text` as a block string of its own lines can express it: without
  # indentation that all lines share, and without blank lines at either end.
  def self.normalize(text : String) : String
    # preceded by a line break, the first line counts like the others
    value("\n#{text}")
  end

  # A block string literal for normalized `text`, each line indented by `indent`.
  def self.quote(text : String, indent : String = "") : String
    String.build do |io|
      io << indent << %(""")
      text.each_line do |line|
        io << '\n'
        io << indent << line.gsub(%("""), %q(\""")) unless line.empty?
      end
      io << '\n' << indent << %(""")
    end
  end

  # Whether a block string can hold every character of `text`.
  def self.quotable?(text : String) : Bool
    text.each_byte.none? { |byte| byte < 0x20 && !byte.unsafe_chr.in?('\t', '\n', '\r') }
  end

  # Lines end at \n, \r\n or \r. Looks at bytes, so that text that is not
  # valid UTF-8 passes through unharmed.
  private def self.split_lines(text : String) : Array(String)
    lines = [] of String
    start = 0
    bytes = text.to_slice
    bytes.each_with_index do |byte, i|
      next unless byte === '\n' || byte === '\r'
      # the \n of a \r\n already ended with its \r
      lines << text.byte_slice(start, i - start) unless byte === '\n' && i > 0 && bytes[i - 1] === '\r'
      start = i + 1
    end
    lines << text.byte_slice(start)
  end

  # Number of leading tabs and spaces, the only white space there is here.
  private def self.indentation(line : String) : Int32
    line.each_byte.take_while(&.unsafe_chr.in?(' ', '\t')).size
  end

  private def self.blank?(line : String) : Bool
    indentation(line) == line.bytesize
  end
end
