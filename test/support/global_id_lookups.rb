# Reports every GlobalID::Locator.locate, on any thread (the app server's too), to the
# recordings under way, then runs it.
module GlobalIdLookups
  @recordings = Set.new.compare_by_identity
  @lock = Mutex.new

  class << self
    # The Global IDs looked up while the block ran. A recording inside another adds to both.
    def record
      seen = []
      @lock.synchronize { @recordings << seen }
      yield
      seen
    ensure
      @lock.synchronize { @recordings.delete(seen) }
    end

    def add(global_id)
      @lock.synchronize { @recordings.each { |seen| seen << global_id.to_s } }
    end

    def recording? = @lock.synchronize { @recordings.any? }
  end

  def locate(global_id, *)
    GlobalIdLookups.add(global_id)
    super
  end

  GlobalID::Locator.singleton_class.prepend(self)

  # Both text forms of a record's Global ID, for values that must stay what they are.
  module Helpers
    def global_id_strings(id = 1) = User.new(id).then { |user| [user.to_gid.to_s, user.to_gid_param] }

    # Each form alone (as a string and as a symbol) and nested, with what it reads back as.
    def global_id_values
      global_id_strings.flat_map do |string|
        [[string, string], [string.to_sym, string],
         [["plain", string, [string.to_sym]], ["plain", string, [string]]],
         [{ "a" => [{ "b" => string }], "c" => string.to_sym }, { "a" => [{ "b" => string }], "c" => string }]]
      end
    end

    def record_lookups(&) = GlobalIdLookups.record(&)

    # Fails when the block looks up a Global ID or finds a record.
    def assert_no_lookups(&)
      finds = User.finds

      assert_empty record_lookups(&), "Global IDs were looked up"
      assert_equal finds, User.finds, "records were found"
    end
  end
end
