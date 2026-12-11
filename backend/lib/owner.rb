class RestoreAgentDates
  # The agent, name or relationship a lost date belonged to, named by the backup's foreign key
  class Owner
    attr_reader :rel, :table, :id

    def initialize(rel, id)
      @rel = rel
      @table = rel.to_s.sub(/_id\z/, '').to_sym
      @id = id
    end

    def to_s
      "#{table} #{id}"
    end

    def agent?
      AGENT_TABLES.key?(table)
    end

    def relationship?
      table == :related_agents_rlshp
    end

    # [[agent table, agent id]] the owner belongs to in db, nil if it doesn't exist there
    def agents(db)
      row = row(db)
      return nil unless row

      if agent?
        [[table, id]]
      elsif relationship?
        AGENT_TABLES.keys.flat_map { |agent_table| [0, 1].map { |i| [agent_table, row[:"#{agent_table}_id_#{i}"]] } }.select(&:last)
      else
        agent_table = table.to_s.sub('name_', 'agent_').to_sym
        [[agent_table, row[:"#{agent_table}_id"]]].select(&:last)
      end
    end

    # Agents (with whether they still exist) and what the date belonged to, from the backup if the owner is gone
    def describe(db, dump_db)
      source = row(db) ? db : dump_db
      agents = (agents(source) || []).map { |agent_table, agent_id| [agent_table, agent_id, !db[agent_table][:id => agent_id].nil?] }
      {:agents => agents, :date_of => date_of(row(source) || {})}
    end

    private

    def row(db)
      db[table][:id => id]
    end

    def date_of(row)
      if agent?
        'dates of existence'
      elsif relationship?
        'relationship'
      else
        "use dates of name #{row[:sort_name]}".strip
      end
    end
  end
end
