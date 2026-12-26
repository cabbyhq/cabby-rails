require "test_helper"

# The identifiers string is what the server stores and matches byte for byte, so the same
# identifiers must always give the same string.
class IdentifiersTest < ActiveSupport::TestCase
  Identifiers = Cabby::Rails::Identifiers

  BA = Class.new(ActionCable::Connection::Base) { identified_by :tenant, :current_user, :visit }
  AB = Class.new(ActionCable::Connection::Base) { identified_by :visit, :current_user, :tenant }

  setup { User.finds = 0 }

  test "records as tagged GlobalIDs, everything else as JSON, keys sorted, no spaces" do
    connection = build(BA, tenant: "acme", current_user: User.find(1), visit: 7)

    assert_equal '{"current_user":{"_cabby_gid":"gid://dummy/User/1"},"tenant":"acme","visit":7}',
                 Identifiers.dump(connection)
  end

  test "the same identifiers in another declaration and assignment order give the same string" do
    first = build(BA, tenant: "acme", current_user: User.find(1), visit: 7)
    second = build(AB, visit: 7, current_user: User.find(1), tenant: "acme")

    assert_equal Identifiers.dump(first), Identifiers.dump(second)
  end

  test "nested values are sorted too" do
    connection = build(BA, tenant: { "b" => 1, "a" => [{ "d" => 1, "c" => 2 }] })

    assert_equal '{"tenant":{"a":[{"c":2,"d":1}],"b":1}}', Identifiers.dump(connection)
  end

  test "nil identifiers are left out" do
    assert_equal '{"tenant":"acme"}', Identifiers.dump(build(BA, tenant: "acme"))
    assert_equal "{}", Identifiers.dump(build(BA))
  end

  test "a hash of identifiers encodes like the connection that holds them" do
    connection = build(AB, current_user: User.find(2), visit: 3)

    assert_equal Identifiers.dump(connection), Identifiers.encode(visit: 3, current_user: User.find(2))
    assert_equal Identifiers.dump(connection), Identifiers.encode("current_user" => User.find(2), "visit" => 3)
  end

  test "serialize, restore, serialize is stable" do
    original = Identifiers.dump(build(BA, tenant: "acme", current_user: User.find(1), visit: 7))

    restored = BA.allocate
    Identifiers.restore(restored, original)

    assert_equal original, Identifiers.dump(restored)
    assert_equal User.find(1), restored.current_user
    assert_equal "acme", restored.tenant
    assert_equal 7, restored.visit
  end

  test "records are found only when read" do
    restored = BA.allocate
    Identifiers.restore(restored, '{"current_user":{"_cabby_gid":"gid://dummy/User/2"},"tenant":"acme"}')

    assert_equal 0, User.finds
    assert_equal "bob", restored.current_user.name
    restored.current_user

    assert_equal 1, User.finds
  end

  test "a restored identifier can be reassigned" do
    restored = BA.allocate
    Identifiers.restore(restored, '{"current_user":{"_cabby_gid":"gid://dummy/User/2"}}')
    restored.current_user = User.find(1)

    assert_equal 1, restored.current_user.id
  end

  test "a string that looks like a GlobalID stays a string" do
    original = Identifiers.dump(build(BA, tenant: "gid://dummy/User/1"))

    assert_equal '{"tenant":"gid://dummy/User/1"}', original

    restored = BA.allocate
    Identifiers.restore(restored, original)

    assert_equal "gid://dummy/User/1", restored.tenant
    assert_equal 0, User.finds
  end

  test "Global ID strings and symbols, alone or nested, are restored as strings with no lookup" do
    assert_no_lookups do
      global_id_values.each do |value, read_back|
        original = Identifiers.dump(build(BA, tenant: value))
        restored = BA.allocate
        Identifiers.restore(restored, original)

        assert_equal read_back, restored.tenant
        assert_equal original, Identifiers.dump(restored)
        assert_equal original, Identifiers.encode(tenant: value)
      end
    end
  end

  test "the record tag is looked up only as a one-key object" do
    restored = BA.allocate
    Identifiers.restore(restored, '{"tenant":{"_cabby_gid":"gid://dummy/User/1","other":1}}')

    assert_equal({ "_cabby_gid" => "gid://dummy/User/1", "other" => 1 }, restored.tenant)
  end

  test "a hash with the reserved record key is refused" do
    error = assert_raises(ArgumentError) { Identifiers.dump(build(BA, tenant: { "_cabby_gid" => "x" })) }

    assert_match(/_cabby_gid/, error.message)
    assert_raises(ArgumentError) { Identifiers.encode(tenant: { _cabby_gid: "x" }) }
  end

  test "unknown keys and malformed strings restore nothing" do
    restored = BA.allocate
    Identifiers.restore(restored, '{"someone_else":1,"tenant":"acme"}')

    assert_equal "acme", restored.tenant

    blank = BA.allocate
    Identifiers.restore(blank, "not json")
    Identifiers.restore(blank, "")
    Identifiers.restore(blank, nil)
    Identifiers.restore(blank, "[1]")

    assert_equal "{}", Identifiers.dump(blank)
  end

  private

  def build(klass, **values)
    klass.allocate.tap do |connection|
      values.each { |name, value| connection.public_send(:"#{name}=", value) }
    end
  end
end
