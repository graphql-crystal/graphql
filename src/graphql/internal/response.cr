require "json"
require "../error"

# :nodoc:
module GraphQL::Internal
  # A response while it is written, or a part of one: JSON text and the errors
  # that go with it.
  #
  # Values are written as they are resolved. When one has to become null
  # because something in it failed, `truncate` takes back what was written.
  class Response < IO
    private ESCAPE    = 1_u8
    private NOT_ASCII = 2_u8

    # What to look out for when writing a string, for each byte.
    private SPECIAL = StaticArray(UInt8, 256).new do |byte|
      if byte < 0x20 || byte == 0x7f || byte === '"' || byte === '\\'
        ESCAPE
      else
        byte < 0x80 ? 0_u8 : NOT_ASCII
      end
    end

    getter bytesize = 0
    getter errors = [] of ::GraphQL::Error

    @buffer : UInt8*
    @builder : JSON::Builder?

    # Most of the cost of a small response is that of its first buffer.
    def initialize(@capacity : Int32 = 128)
      @buffer = GC.malloc_atomic(@capacity).as(UInt8*)
    end

    # The response to a request that cannot be run.
    def self.failed(errors : Array(::GraphQL::Error)) : Response
      response = new
      response.raw(%({"errors":))
      response.json { |builder| errors.to_json(builder) }
      response.write_byte('}'.ord.to_u8!)
      response
    end

    def to_slice : Bytes
      Bytes.new(@buffer, @bytesize, read_only: true)
    end

    def to_s : String
      String.new(@buffer, @bytesize)
    end

    def to_s(io : IO) : Nil
      io.write_string(to_slice)
    end

    # Drops the text after the first `bytesize` bytes, but no errors.
    def truncate(@bytesize : Int32) : Nil
    end

    # Adds the text and the errors of `part`.
    def append(part : Response) : Nil
      write(part.to_slice)
      @errors.concat(part.errors)
    end

    # Prepends `segment` to the paths of the errors added since there were
    # `count` of them.
    def prefix_errors(count : Int32, segment : String | Int32) : Nil
      while count < @errors.size
        @errors[count].with_path(segment)
        count += 1
      end
    end

    # Writes a response document with the data the block writes, or null if it
    # returns false, and the errors.
    def document(& : -> Bool) : Nil
      raw(%({"data":))
      start = @bytesize
      unless yield
        truncate(start)
        null
      end
      unless @errors.empty?
        raw(%(,"errors":))
        json { |builder| @errors.to_json(builder) }
      end
      write_byte('}'.ord.to_u8!)
    end

    # Yields a builder for one JSON value.
    def json(& : JSON::Builder ->) : Nil
      builder = @builder || JSON::Builder.new(self)
      # it cannot be used again if the block raises halfway through
      @builder = nil
      builder.document { yield builder }
      @builder = builder
    end

    # Writes text that is JSON already.
    def raw(text : String) : Nil
      text.to_unsafe.copy_to(advance(text.bytesize), text.bytesize)
    end

    def null : Nil
      raw("null")
    end

    # Writes the key of an object field, a GraphQL name.
    def key(name : String) : Nil
      size = name.bytesize
      target = advance(size + 3)
      target[0] = '"'.ord.to_u8!
      name.to_unsafe.copy_to(target + 1, size)
      target[size + 1] = '"'.ord.to_u8!
      target[size + 2] = ':'.ord.to_u8!
    end

    # Writes a JSON string. Bytes that are not valid UTF-8 are replaced, since
    # clients would not be able to read any of the response with them.
    def string(value : String) : Nil
      size = value.bytesize
      text = value.to_unsafe
      special = SPECIAL.to_unsafe
      found = 0_u8
      i = 0
      while i < size
        found |= special[text[i]]
        i &+= 1
      end

      return string(value.scrub) if found & NOT_ASCII != 0 && !value.valid_encoding?
      return string_with_escapes(value) if found & ESCAPE != 0

      target = advance(size + 2)
      target[0] = '"'.ord.to_u8!
      text.copy_to(target + 1, size)
      target[size + 1] = '"'.ord.to_u8!
    end

    private def string_with_escapes(value : String) : Nil
      bytes = value.to_slice
      start = 0
      write_byte('"'.ord.to_u8!)
      bytes.each_with_index do |byte, i|
        next unless SPECIAL.unsafe_fetch(byte) == ESCAPE
        write(bytes[start, i - start])
        start = i + 1
        case byte.unsafe_chr
        when '"'  then raw(%(\\"))
        when '\\' then raw("\\\\")
        when '\b' then raw("\\b")
        when '\f' then raw("\\f")
        when '\n' then raw("\\n")
        when '\r' then raw("\\r")
        when '\t' then raw("\\t")
        else
          raw(byte < 0x10 ? "\\u000" : "\\u00")
          byte.to_s(self, 16)
        end
      end
      write(bytes[start, bytes.size - start])
      write_byte('"'.ord.to_u8!)
    end

    def int(value : Int32) : Nil
      # a sign and ten digits, filled in from the end
      text = uninitialized UInt8[11]
      start = text.size
      rest = value < 0 ? 0_u32 &- value.to_u32! : value.to_u32!
      loop do
        start -= 1
        text[start] = (rest % 10).to_u8! + '0'.ord
        rest //= 10
        break if rest == 0
      end
      text[start -= 1] = '-'.ord.to_u8! if value < 0
      write(text.to_slice[start..])
    end

    def read(slice : Bytes) : Int32
      raise IO::Error.new("Can't read from a response")
    end

    def write(slice : Bytes) : Nil
      slice.copy_to(advance(slice.size), slice.size)
    end

    def write_byte(byte : UInt8) : Nil
      advance(1).value = byte
    end

    # Makes room for `count` bytes and returns where they go.
    @[AlwaysInline]
    private def advance(count : Int32) : UInt8*
      grow(count) if count > @capacity - @bytesize
      target = @buffer + @bytesize
      @bytesize += count
      target
    end

    private def grow(count : Int32) : Nil
      needed = @bytesize.to_i64 + count
      raise IO::Error.new("Response exceeds 2 GB") if needed > Int32::MAX
      @capacity = Math.min(Math.max(needed, @capacity.to_i64 * 2), Int32::MAX.to_i64).to_i32
      @buffer = @buffer.realloc(@capacity)
    end
  end
end
