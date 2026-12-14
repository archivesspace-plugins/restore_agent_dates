class RestoreAgentDates
  # Cached enumeration lookups
  class Enums
    def initialize(db)
      @db = db
      @ids = {}
      @values = {}
    end

    def id(enum_name, value)
      @ids.fetch([enum_name, value]) do
        @ids[[enum_name, value]] = @db[:enumeration_value]
                                   .join(:enumeration, :id => :enumeration_id)
                                   .where(Sequel.qualify(:enumeration, :name) => enum_name, :value => value)
                                   .get(Sequel.qualify(:enumeration_value, :id))
      end
    end

    def value(id)
      return nil unless id

      @values.fetch(id) { @values[id] = @db[:enumeration_value].where(:id => id).get(:value) }
    end
  end
end
