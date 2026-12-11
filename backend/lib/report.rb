require 'csv'

class RestoreAgentDates
  # The CSV files the job attaches
  module Report
    COLUMNS = %w[date_id status reason agent date_of date_type label certainty expression begin end].freeze

    # agents: [[table, id, exists_now]], date_of: what the date belonged to, values: date_type to end of COLUMNS
    Line = Struct.new(:date_id, :status, :reason, :agents, :date_of, :values)

    def self.values(date, enums)
      [enums.value(date[:date_type_id]), enums.value(date[:label_id]), enums.value(date[:certainty_id]),
       date[:expression], date[:begin], date[:end]]
    end

    def self.write(io, lines)
      io.puts CSV.generate_line(COLUMNS)
      lines.sort_by(&:date_id).each do |line|
        agents = Array(line.agents).map { |table, id, exists| "/agents/#{AGENT_TABLES.fetch(table)}/#{id}#{exists ? '' : ' (deleted)'}" }
        io.puts CSV.generate_line([line.date_id, line.status, line.reason, agents.join(' '), line.date_of, *Array(line.values)])
      end
    end

    def self.write_orphans(io, db)
      enums = Enums.new(db)
      io.puts CSV.generate_line(['date_id', *COLUMNS.drop_while { |c| c != 'date_type' }])
      RestoreAgentDates.orphans(db).order(:id).each do |row|
        io.puts CSV.generate_line([row[:id], *values(row, enums)])
      end
    end
  end
end
