require "test_helper"

# The recorder behind assert_no_lookups: what it misses, the tests that use it miss too.
class GlobalIdLookupsTest < ActiveSupport::TestCase
  test "a recording inside another adds to both, and ends alone" do
    inner = nil
    outer = record_lookups do
      locate(1)
      inner = record_lookups { locate(2) }
      locate(1)
    end

    assert_equal ["gid://dummy/User/2"], inner
    assert_equal ["gid://dummy/User/1", "gid://dummy/User/2", "gid://dummy/User/1"], outer
  end

  test "assert_no_lookups inside a recording keeps what the recording has seen" do
    lookups = record_lookups do
      locate(1)
      assert_no_lookups { "nothing" }
    end

    assert_equal ["gid://dummy/User/1"], lookups
  end

  test "lookups on other threads are recorded" do
    lookups = record_lookups { Thread.new { locate(1) }.join }

    assert_equal ["gid://dummy/User/1"], lookups
  end

  test "an exception ends the recording" do
    assert_raises(RuntimeError) { record_lookups { raise "stopped" } }
    refute_predicate GlobalIdLookups, :recording?
  end

  test "assert_no_lookups fails on a lookup, and on a record found without one" do
    [-> { locate(1) }, -> { User.find(1) }].each do |lookup|
      assert_raises(Minitest::Assertion) { assert_no_lookups(&lookup) }
    end
    refute_predicate GlobalIdLookups, :recording?
  end

  private

  def locate(id) = GlobalID::Locator.locate("gid://dummy/User/#{id}")
end
