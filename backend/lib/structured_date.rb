require_relative 'date_expression'

class RestoreAgentDates
  # The structured date migration 143 (v3.1.0 and later) makes of a date row
  class StructuredDate
    attr_reader :label, :table, :values

    # string_type_column: migration 148 (v3.0.2) replaced the enum type column with a string
    def self.from(date, enums, string_type_column)
      single = date[:date_type_id] == enums.id('date_type', 'single')
      type = single ? 'single' : 'range'
      label = {:date_label_id => date[:label_id],
               :date_certainty_id => date[:certainty_id],
               :date_era_id => date[:era_id],
               :date_calendar_id => date[:calendar_id]}
      label.merge!(string_type_column ? {:date_type_structured => type} : {:date_type_structured_id => enums.id('date_type_structured', type)})

      single ? new(label, :structured_date_single, single_values(date, enums)) : new(label, :structured_date_range, range_values(date))
    end

    def self.single_values(date, enums)
      # "-1950" = ended in 1950, no known start
      role = date[:expression] && date[:expression].match?(/^\s?-\s?\d{4}$/) ? 'end' : 'begin'
      {:date_role_id => enums.id('date_role', role),
       :date_standardized => date[:begin],
       :date_expression => date[:expression]}
    end

    def self.range_values(date)
      expressions = begin
        DateExpression.split(date[:expression].dup)
      rescue StandardError
        [date[:expression], nil]
      end
      {:begin_date_standardized => date[:begin],
       :end_date_standardized => date[:end],
       :begin_date_expression => expressions[0],
       :end_date_expression => expressions[1]}
    end

    private_class_method :single_values, :range_values

    def initialize(label, table, values)
      @label = label
      @table = table
      @values = values
    end

    # How many copies of this date the owner has, whatever their role
    def copies_in(db, owner)
      compared = values.reject { |column, _| column == :date_role_id }
      qualified_label = Hash[label.map { |column, value| [Sequel.qualify(:structured_date_label, column), value] }]

      # Compared in Ruby, MySQL collations ignore case and trailing spaces
      db[:structured_date_label]
        .join(table, :structured_date_label_id => :id)
        .where(qualified_label.merge(Sequel.qualify(:structured_date_label, owner.rel) => owner.id))
        .select(*compared.keys.map { |column| Sequel.qualify(table, column) })
        .all
        .count { |row| row == compared }
    end

    def insert(db, owner, time)
      timestamps = {:create_time => time, :system_mtime => time, :user_mtime => time}
      label_id = db[:structured_date_label].insert(label.merge(timestamps).merge(owner.rel => owner.id))
      db[table].insert(values.merge(timestamps).merge(:structured_date_label_id => label_id))
    end
  end
end
