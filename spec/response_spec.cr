require "./spec_helper"

private def response(&)
  response = GraphQL::Internal::Response.new(1)
  yield response
  response.to_s
end

describe GraphQL::Internal::Response do
  it "writes strings the way JSON::Builder does" do
    # every character of one byte, some longer ones, and all neighbours of an escape
    strings = Array.new(128, &.chr.to_s)
    strings.concat({"", "plain", "\u0080", "ž€😀", "ž\n€", "\"", "\\\\", "a\"b\\c\nd\te\rf\bg\fh\u0001i\u007f", "a" * 5000})

    strings.each do |string|
      response(&.string(string)).should eq string.to_json
      response(&.string("ab#{string}cd")).should eq "ab#{string}cd".to_json
    end
  end

  it "replaces what is not valid UTF-8 in a string" do
    response(&.string(String.new(Bytes[0x61, 0xe9, 0x62]))).should eq %("a\ufffdb")
    response(&.string(String.new(Bytes[0x22, 0xff]))).should eq %("\\"\ufffd")
  end

  it "writes integers" do
    {0, 9, 10, -1, 1234567890, Int32::MAX, Int32::MIN}.each do |int|
      response(&.int(int)).should eq int.to_s
    end
  end

  it "takes back what was written, but no errors" do
    response = GraphQL::Internal::Response.new
    response.raw("[1")
    response.errors << GraphQL::Error.new("failed")
    response.truncate(1)
    response.null
    response.to_s.should eq "[null"
    response.errors.size.should eq 1
  end

  it "can write another scalar after one that raised halfway" do
    text = response do |response|
      begin
        response.json do |builder|
          builder.start_array
          raise "failed"
        end
      rescue
        response.truncate(0)
      end
      response.json(&.string("next"))
    end
    text.should eq %("next")
  end
end
