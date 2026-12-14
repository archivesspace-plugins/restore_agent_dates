require_relative 'enums'
require_relative 'owner'
require_relative 'structured_date'
require_relative 'existing_dates'
require_relative 'report'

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

  # A lost date to restore; description: what the report says about it
  Candidate = Struct.new(:orphan, :owner, :agents, :date, :description)

  attr_reader :results

  # Unlinked date rows: dates that belong to no record, which after migration 143 means lost agent dates
  def self.orphans(db)
    db[:date].where(Hash[RECORD_COLUMNS.map { |column| [column, nil] }])
  end

  # @param db [Sequel::Database] current database, holding the unlinked dates; written to
  # @param dump_dates [Sequel::Dataset] date table of the pre-upgrade backup; only read
  # @param dry_run [Boolean] roll back every change, report what would be restored
  def initialize(db, dump_dates, dry_run: false)
    @db = db
    @dump_dates = dump_dates
    @dry_run = dry_run
    @enums = Enums.new(db)
    @existing = ExistingDates.new(db)
    @string_type_column = db[:structured_date_label].columns.include?(:date_type_structured)
    @results = []
    @touched_agents = []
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
    @results.each { |line| counts[line.status] += 1 }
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

  # The candidate to restore, or nil after recording why the orphan is skipped
  def candidate(orphan, dump_row)
    return skip(orphan, 'not in backup') unless dump_row

    rel = AGENT_COLUMNS.find { |column| dump_row[column] }
    return skip(orphan, 'no agent link in backup') unless rel

    owner = Owner.new(rel, dump_row[rel])
    changed = COMPARED_COLUMNS.reject { |column| orphan[column] == dump_row[column] }
    return skip(orphan, "#{changed.join(', ')} differ from backup", owner) unless changed.empty?

    agents = owner.agents(@db)
    return skip(orphan, "#{owner} no longer exists", owner) unless agents
    # An id freed by a deletion can be reused after a MySQL 5.7 restart
    return skip(orphan, "#{owner} belongs to another agent than in the backup", owner) unless owner.agent? || owner.agents(dump_db) == agents
    return skip(orphan, "#{owner} already has a date", owner) if @existing.relationship_dated?(owner)

    date = StructuredDate.from(orphan, @enums, @string_type_column)
    return skip(orphan, "#{owner} already has this date", owner) if @existing.copy?(owner, date)

    @existing.claim(owner)
    Candidate.new(orphan, owner, agents, date, describe(orphan, owner))
  end

  def skip(orphan, reason, owner = nil)
    @results << line(orphan, 'skipped', reason, describe(orphan, owner))
    nil
  end

  # Enough for a skipped date to be re-entered by hand
  def describe(orphan, owner)
    (owner ? owner.describe(@db, dump_db) : {}).merge(:values => Report.values(orphan, @enums))
  end

  def line(orphan, status, reason, description)
    Report::Line.new(orphan[:id], status, reason, description[:agents], description[:date_of], description[:values])
  end

  # Candidates that share an agent end up in one group, so each agent is restored in one transaction
  def agent_groups(candidates)
    groups = {}

    candidates.each do |candidate|
      merged = candidate.agents.map { |agent| groups[agent] }.compact.uniq
      group = merged.reduce([candidate]) { |all, other| all + other }
      group.flat_map(&:agents).each { |agent| groups[agent] = group }
    end

    groups.values.uniq(&:object_id)
  end

  def restore_group(group)
    agents = group.flat_map(&:agents).uniq

    @db.transaction(:rollback => (@dry_run ? :always : nil)) do
      group.each { |candidate| restore(candidate) }
      touch_agents(agents)
    end

    @touched_agents.concat(agents) unless @dry_run
    status = @dry_run ? 'would restore' : 'restored'
    group.each { |c| @results << line(c.orphan, status, "#{c.owner.rel} #{c.owner.id}", c.description) }
  rescue StandardError => e
    reason = "#{e.class}: #{e.message.lines.first.to_s.strip} (agent rolled back)"
    group.each { |c| @results << line(c.orphan, 'failed', reason, c.description) }
  end

  def restore(candidate)
    candidate.date.insert(@db, candidate.owner, Time.now)
    @db[:date].where(:id => candidate.orphan[:id]).delete
  end

  # New system_mtime gets the agent reindexed, new lock_version makes open edit forms conflict instead of dropping the date
  def touch_agents(agents)
    agents.each do |table, id|
      @db[table].where(:id => id).update(:system_mtime => Time.now, :lock_version => Sequel.expr(:lock_version) + 1)
    end
  end
end
