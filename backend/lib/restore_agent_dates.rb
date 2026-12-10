require 'csv'
require_relative 'date_expression'

# Restores agent dates that migration 143 skipped (archivesspace/archivesspace#4458), using the
# date table of a database backup taken before the upgrade to 3.x. Runs on Ruby 2.5 (ArchivesSpace 3.0).
class RestoreAgentDates

  # Same order as migration 143 uses to choose the foreign key
  AGENT_COLUMNS = [:agent_person_id, :agent_family_id, :agent_corporate_entity_id, :agent_software_id,
                   :name_person_id, :name_family_id, :name_corporate_entity_id, :name_software_id,
                   :related_agents_rlshp_id].freeze

  RECORD_COLUMNS = [:accession_id, :deaccession_id, :archival_object_id, :resource_id, :event_id,
                    :digital_object_id, :digital_object_component_id].freeze

  COMPARED_COLUMNS = [:expression, :begin, :end].freeze

  AGENT_TABLES = {:agent_person => 'people', :agent_family => 'families',
                  :agent_corporate_entity => 'corporate_entities', :agent_software => 'software'}.freeze

  # The test stack uses a small size to cover several batches
  BATCH_SIZE = Integer(ENV.fetch('RESTORE_AGENT_DATES_BATCH_SIZE', '1000'))

  REPORT_COLUMNS = %w[date_id status reason agent date_of date_type label certainty expression begin end].freeze

  # agents: [[table, id, exists_now]], date_of: what the date belonged to, values: date_type..end of REPORT_COLUMNS
  Result = Struct.new(:date_id, :status, :reason, :agents, :date_of, :values)

  attr_reader :results

  # Unlinked date rows: dates that belong to no record, which after migration 143 means lost agent dates
  def self.orphans(db)
    db[:date].where(Hash[RECORD_COLUMNS.map { |column| [column, nil] }])
  end

  def self.write_orphans(io, db)
    io.puts CSV.generate_line(%w[date_id expression begin end])
    orphans(db).order(:id).select(:id, *COMPARED_COLUMNS).each { |row| io.puts CSV.generate_line(row.values_at(:id, *COMPARED_COLUMNS)) }
  end

  def self.write_report(io, results)
    io.puts CSV.generate_line(REPORT_COLUMNS)
    results.sort_by(&:date_id).each do |r|
      agents = Array(r.agents).map { |table, id, exists| "/agents/#{AGENT_TABLES.fetch(table)}/#{id}#{exists ? '' : ' (deleted)'}" }
      io.puts CSV.generate_line([r.date_id, r.status, r.reason, agents.join(' '), r.date_of, *Array(r.values)])
    end
  end

  # @param db [Sequel::Database] current database, holding the unlinked dates; written to
  # @param dump_dates [Sequel::Dataset] date table of the pre-upgrade backup; only read
  # @param dry_run [Boolean] roll back every change, report what would be restored
  def initialize(db, dump_dates, dry_run: false)
    @db = db
    @dump_dates = dump_dates
    @dry_run = dry_run
    @results = []
    @touched_agents = []
    @absorbed = Hash.new(0)
    @dated_relationships = {}
  end

  # All candidates are chosen before anything is written, so batches don't change the outcome and a dry run matches the real run
  def run
    check_dump_columns
    candidates = []

    each_orphan_batch do |orphans|
      dump_rows = @dump_dates.where(:id => orphans.map { |o| o[:id] })
                             .select(:id, *COMPARED_COLUMNS, *AGENT_COLUMNS)
                             .to_hash(:id)

      candidates.concat(orphans.map { |orphan| candidate(orphan, dump_rows[orphan[:id]]) }.compact)
    end

    agent_groups(candidates).each { |group| restore_group(group) }
    @results.sort_by!(&:date_id)
  end

  def summary
    counts = Hash.new(0)
    @results.each { |r| counts[r.status] += 1 }
    counts
  end

  def touched_agent_uris
    @touched_agents.uniq.map { |table, id| "/agents/#{AGENT_TABLES.fetch(table)}/#{id}" }
  end

  private

  def dump_db
    @dump_dates.db
  end

  def check_dump_columns
    missing = ([:id] + COMPARED_COLUMNS + AGENT_COLUMNS) - @dump_dates.columns
    raise ArgumentError, "The backup's date table has no #{missing.join(', ')} column(s). Is it from before the upgrade?" unless missing.empty?
  end

  def each_orphan_batch
    last_id = 0

    loop do
      batch = self.class.orphans(@db).where { id > last_id }.order(:id).limit(BATCH_SIZE).all
      break if batch.empty?

      yield batch
      last_id = batch.last[:id]
    end
  end

  # Returns the orphan with its foreign key and agents to touch, or records why it is skipped
  def candidate(orphan, dump_row)
    return skip(orphan, 'not in backup') unless dump_row

    rel = AGENT_COLUMNS.find { |column| dump_row[column] }
    return skip(orphan, 'no agent link in backup') unless rel

    changed = COMPARED_COLUMNS.reject { |column| orphan[column] == dump_row[column] }
    owner_table = rel.to_s.sub(/_id\z/, '').to_sym
    owner_id = dump_row[rel]
    return skip(orphan, "#{changed.join(', ')} differ from backup", rel, owner_id) unless changed.empty?

    agents = owner_agents(@db, owner_table, owner_id)
    return skip(orphan, "#{owner_table} #{owner_id} no longer exists", rel, owner_id) unless agents
    # An id freed by a deletion can be reused after a MySQL 5.7 restart
    unless AGENT_TABLES.key?(owner_table) || owner_agents(dump_db, owner_table, owner_id) == agents
      return skip(orphan, "#{owner_table} #{owner_id} belongs to another agent than in the backup", rel, owner_id)
    end
    return skip(orphan, "#{owner_table} #{owner_id} already has a date", rel, owner_id) if relationship_dated?(rel, owner_id)

    date = structured_date(orphan)
    return skip(orphan, "#{owner_table} #{owner_id} already has this date", rel, owner_id) if duplicate?(rel, owner_id, date)

    @dated_relationships[owner_id] = true if rel == :related_agents_rlshp_id
    {:orphan => orphan, :rel => rel, :owner_id => owner_id, :agents => agents, :date => date,
     :context => context(orphan, rel, owner_id)}
  end

  def skip(orphan, reason, rel = nil, owner_id = nil)
    @results << result(orphan, 'skipped', reason, rel ? context(orphan, rel, owner_id) : {:values => date_values(orphan)})
    nil
  end

  def result(orphan, status, reason, context)
    Result.new(orphan[:id], status, reason, context[:agents], context[:date_of], context[:values])
  end

  # What a skipped date needs to be re-entered by hand: its agents (from the backup if the owner is gone), owner and values
  def context(orphan, rel, owner_id)
    owner_table = rel.to_s.sub(/_id\z/, '').to_sym
    db = @db[owner_table][:id => owner_id] ? @db : dump_db
    owner = db[owner_table][:id => owner_id] || {}
    agents = owner_agents(db, owner_table, owner_id) || []

    date_of = if AGENT_TABLES.key?(owner_table)
                'dates of existence'
              elsif owner_table == :related_agents_rlshp
                'relationship'
              else
                "use dates of name #{owner[:sort_name]}".strip
              end

    {:agents => agents.map { |table, id| [table, id, !@db[table][:id => id].nil?] }, :date_of => date_of, :values => date_values(orphan)}
  end

  def date_values(orphan)
    [enum_value(orphan[:date_type_id]), enum_value(orphan[:label_id]), enum_value(orphan[:certainty_id]),
     orphan[:expression], orphan[:begin], orphan[:end]]
  end

  def enum_value(id)
    return nil unless id

    @enum_values ||= {}
    @enum_values.fetch(id) { @enum_values[id] = @db[:enumeration_value].where(:id => id).get(:value) }
  end

  # The agents an agent, name or relationship row belongs to in db, nil if the row doesn't exist
  def owner_agents(db, owner_table, owner_id)
    row = db[owner_table][:id => owner_id]
    return nil unless row

    if AGENT_TABLES.key?(owner_table)
      [[owner_table, owner_id]]
    elsif owner_table == :related_agents_rlshp
      AGENT_TABLES.keys.flat_map { |table| [0, 1].map { |i| [table, row[:"#{table}_id_#{i}"]] } }.select(&:last)
    else
      agent_table = owner_table.to_s.sub('name_', 'agent_').to_sym
      [[agent_table, row[:"#{agent_table}_id"]]].select(&:last)
    end
  end

  # A relationship has at most one date
  def relationship_dated?(rel, owner_id)
    return false unless rel == :related_agents_rlshp_id

    @dated_relationships[owner_id] || !@db[:structured_date_label].where(:related_agents_rlshp_id => owner_id).empty?
  end

  # The rows migration 143 creates (v3.1.0 and later)
  def structured_date(orphan)
    single = orphan[:date_type_id] == enum_value_id('date_type', 'single')
    label = {:date_label_id => orphan[:label_id],
             :date_certainty_id => orphan[:certainty_id],
             :date_era_id => orphan[:era_id],
             :date_calendar_id => orphan[:calendar_id]}.merge(type_column(single ? 'single' : 'range'))

    if single
      # Same rule as migration 143: "-1950" = ended in 1950, no known start
      role = orphan[:expression] && orphan[:expression].match?(/^\s?-\s?\d{4}$/) ? 'end' : 'begin'
      {:label => label, :table => :structured_date_single,
       :values => {:date_role_id => enum_value_id('date_role', role),
                   :date_standardized => orphan[:begin],
                   :date_expression => orphan[:expression]}}
    else
      expressions = begin
        DateExpression.split(orphan[:expression].dup)
      rescue StandardError
        [orphan[:expression], nil]
      end
      {:label => label, :table => :structured_date_range,
       :values => {:begin_date_standardized => orphan[:begin],
                   :end_date_standardized => orphan[:end],
                   :begin_date_expression => expressions[0],
                   :end_date_expression => expressions[1]}}
    end
  end

  # Migration 148 (v3.0.2) replaced the enum column with a string
  def type_column(type)
    @string_type_column = @db[:structured_date_label].columns.include?(:date_type_structured) if @string_type_column.nil?
    @string_type_column ? {:date_type_structured => type} : {:date_type_structured_id => enum_value_id('date_type_structured', type)}
  end

  # Each matching date the owner already has absorbs one lost date, so two identical lost dates
  # next to one re-entered by hand restore one
  def duplicate?(rel, owner_id, date)
    values = date[:values].reject { |column, _| column == :date_role_id }
    label = Hash[date[:label].map { |column, value| [Sequel.qualify(:structured_date_label, column), value] }]

    # Compared in Ruby, MySQL collations ignore case and trailing spaces
    existing = @db[:structured_date_label]
               .join(date[:table], :structured_date_label_id => :id)
               .where(label.merge(Sequel.qualify(:structured_date_label, rel) => owner_id))
               .select(*values.keys.map { |column| Sequel.qualify(date[:table], column) })
               .all
               .count { |row| row == values }

    key = [rel, owner_id, date[:label], values]
    return false if @absorbed[key] >= existing

    @absorbed[key] += 1
    true
  end

  def enum_value_id(enum_name, value)
    @enum_value_ids ||= {}
    @enum_value_ids[[enum_name, value]] ||= @db[:enumeration_value]
                                            .join(:enumeration, :id => :enumeration_id)
                                            .where(Sequel.qualify(:enumeration, :name) => enum_name, :value => value)
                                            .get(Sequel.qualify(:enumeration_value, :id))
  end

  # Candidates that share an agent end up in one group, so each agent is restored in one transaction
  def agent_groups(candidates)
    groups = {}

    candidates.each do |candidate|
      merged = candidate[:agents].map { |agent| groups[agent] }.compact.uniq
      group = merged.reduce([candidate]) { |all, other| all + other }
      group.flat_map { |c| c[:agents] }.each { |agent| groups[agent] = group }
    end

    groups.values.uniq(&:object_id)
  end

  def restore_group(group)
    agents = group.flat_map { |candidate| candidate[:agents] }.uniq

    @db.transaction(:rollback => (@dry_run ? :always : nil)) do
      group.each { |candidate| restore(candidate) }
      touch_agents(agents)
    end

    @touched_agents.concat(agents) unless @dry_run
    group.each { |c| @results << result(c[:orphan], @dry_run ? 'would restore' : 'restored', "#{c[:rel]} #{c[:owner_id]}", c[:context]) }
  rescue StandardError => e
    group.each { |c| @results << result(c[:orphan], 'failed', "#{e.class}: #{e.message.lines.first.to_s.strip} (agent rolled back)", c[:context]) }
  end

  def restore(candidate)
    now = Time.now
    timestamps = {:create_time => now, :system_mtime => now, :user_mtime => now}
    date = candidate[:date]

    label_id = @db[:structured_date_label].insert(date[:label].merge(timestamps).merge(candidate[:rel] => candidate[:owner_id]))
    @db[date[:table]].insert(date[:values].merge(timestamps).merge(:structured_date_label_id => label_id))
    @db[:date].where(:id => candidate[:orphan][:id]).delete
  end

  # New system_mtime gets the agent reindexed, new lock_version makes open edit forms conflict instead of dropping the date
  def touch_agents(agents)
    agents.each do |table, id|
      @db[table].where(:id => id).update(:system_mtime => Time.now, :lock_version => Sequel.expr(:lock_version) + 1)
    end
  end
end
