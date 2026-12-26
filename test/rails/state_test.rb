require "test_helper"

class StateTest < ActiveSupport::TestCase
  Store = Cabby::Rails::State::Store

  setup { User.finds = 0 }

  test "values are JSON, records are tagged GlobalIDs" do
    store = Store.new
    store.write("count", 42)
    store.write("name", "x")
    store.write("user", User.find(1))
    store.write("options", { "b" => 1, "a" => true })

    assert_equal({ "count" => "42", "name" => '"x"', "user" => '{"_cabby_gid":"gid://dummy/User/1"}',
                   "options" => '{"a":true,"b":1}' }, store.changes)
  end

  test "values read back from their encoding" do
    store = Store.new("count" => "42", "user" => '{"_cabby_gid":"gid://dummy/User/2"}', "options" => '{"a":[1,2]}')

    assert_equal 42, store.read("count")
    assert_equal({ "a" => [1, 2] }, store.read("options"))
    assert_equal 0, User.finds, "records are found only when read"
    assert_equal "bob", store.read("user").name
    store.read("user")

    assert_equal 1, User.finds
  end

  test "only changed keys are sent back" do
    store = Store.new("same" => '"x"', "changed" => '"old"', "untouched" => "1")
    store.write("same", "x")
    store.write("changed", "new")
    store.read("untouched")

    assert_equal({ "changed" => '"new"' }, store.changes)
  end

  test "a value changed in place is sent back" do
    store = Store.new("options" => '{"a":1}')
    store.read("options")["b"] = 2

    assert_equal({ "options" => '{"a":1,"b":2}' }, store.changes)
  end

  test "nil removes the key on the server" do
    store = Store.new("room" => '"lobby"')
    store.write("room", nil)
    store.write("never_set", nil)

    assert_equal({ "room" => "" }, store.changes)
  end

  test "a missing or undecodable value reads as nil or as the raw text" do
    store = Store.new("raw" => "not json", "empty" => "")

    assert_nil store.read("missing")
    assert_nil store.read("empty")
    assert_equal "not json", store.read("raw")
    assert_empty store.changes
  end

  test "a string that looks like a GlobalID reads back as a string" do
    store = Store.new
    store.write("room", "gid://dummy/User/1")
    encoded = store.changes

    assert_equal({ "room" => '"gid://dummy/User/1"' }, encoded)
    assert_equal "gid://dummy/User/1", Store.new(encoded).read("room")
    assert_equal 0, User.finds
  end

  test "Global ID strings and symbols, alone or nested, read back as strings with no lookup" do
    assert_no_lookups do
      global_id_values.each do |value, read_back|
        store = Store.new
        store.write("value", value)
        held = Store.new(store.changes)

        assert_equal read_back, held.read("value")
        assert_empty held.changes
      end
    end
  end

  test "a hash that holds a Global ID string can be changed in place" do
    assert_no_lookups do
      global_id_strings.each do |string|
        store = Store.new("options" => { pinned: string }.to_json)
        store.read("options")["seen"] = true

        assert_equal({ "options" => { pinned: string, seen: true }.to_json }, store.changes)
      end
    end
  end

  test "a hash with the reserved record key is refused" do
    store = Store.new
    store.write("options", { "nested" => [{ "_cabby_gid" => "gid://dummy/User/1" }] })

    error = assert_raises(ArgumentError) { store.changes }
    assert_match(/_cabby_gid/, error.message)
  end

  test "the server's own keys are plain strings, sent back only when changed" do
    store = Store.new("$w" => "typing", "$p" => "room")
    store.write_raw("$w", "typing")
    store.write_raw("$p", "other")

    assert_equal "typing", store.read_raw("$w")
    assert_equal "other", store.read_raw("$p")
    assert_equal "", store.read_raw("$x")
    assert_equal({ "$p" => "other" }, store.changes)
  end

  test "state_attr_accessor works on plain connections and channels too" do
    channel_class = Class.new(ActionCable::Channel::Base) { state_attr_accessor :room }
    channel = channel_class.allocate
    channel.room = "lobby"

    assert_equal "lobby", channel.room

    connection = ApplicationCable::Connection.allocate
    connection.locale = "fr"

    assert_equal "fr", connection.locale
  end
end
