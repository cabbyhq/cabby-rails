require "test_helper"

# The one JSON form of identifiers and state: only the `_cabby_gid` tag is ever looked up.
class SerializerTest < ActiveSupport::TestCase
  Serializer = Cabby::Rails::Serializer

  test "Global ID strings and symbols, alone or nested, read back as strings with no lookup" do
    assert_no_lookups do
      global_id_values.each { |value, read_back| assert_equal read_back, round_trip(value) }
    end
  end

  test "ordinary strings and symbols read back as strings with no lookup" do
    assert_no_lookups do
      assert_equal ["hello", "gid://invalid", "hello", ""], round_trip(["hello", "gid://invalid", :hello, ""])
    end
  end

  test "a tagged record is looked up, once" do
    value = { "user" => User.new(1), "text" => global_id_strings(2) }
    lookups = record_lookups { assert_equal value, round_trip(value) }

    assert_equal ["gid://dummy/User/1"], lookups
  end

  private

  def round_trip(value) = Serializer.load(JSON.parse(Serializer.generate(value)))
end
