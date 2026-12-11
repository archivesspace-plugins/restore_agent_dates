require 'tempfile'
require_relative '../lib/restore_agent_dates'

class RestoreAgentDatesRunner < JobRunner

  register_for_job_type('restore_agent_dates_job',
                        :create_permissions => :administer_system,
                        :cancel_permissions => :administer_system)

  DUMP_DB_URL = :restore_agent_dates_dump_db_url

  def run
    mode = @json.job['mode']

    DB.open(false) do |db|
      if mode == 'count'
        count(db)
      else
        restore(db, mode == 'dry_run')
      end
    end

    self.success!
  rescue StandardError => e
    log("Error: #{e.class}: #{e.message}")
    raise e
  end

  private

  def count(db)
    total = RestoreAgentDates.orphans(db).count
    log("Unlinked date rows: #{total}")
    log(total.zero? ? 'This database is not affected.' : 'These are most likely agent dates lost by migration 143. The attached CSV lists them.')
    attach_csv('unlinked_dates') { |io| RestoreAgentDates::Report.write_orphans(io, db) } unless total.zero?
  end

  def restore(db, dry_run)
    url = AppConfig.has_key?(DUMP_DB_URL) ? AppConfig[DUMP_DB_URL].to_s : ''
    raise "AppConfig[:#{DUMP_DB_URL}] is not set. Add the JDBC URL of the restored pre-upgrade backup to config.rb and restart." if url.empty?

    Sequel.connect(url) do |dump_db|
      restorer = RestoreAgentDates.new(db, dump_db[:date], dry_run: dry_run)
      restorer.run

      log("#{dry_run ? 'Dry run, nothing written. ' : ''}#{restorer.summary.map { |status, n| "#{status}: #{n}" }.join(', ')}")
      attach_csv(dry_run ? 'restore_agent_dates_dry_run' : 'restore_agent_dates') { |io| RestoreAgentDates::Report.write(io, restorer.results) }
      # The staff interface lists only created URIs, under "New & Modified Records"
      @job.record_created_uris(restorer.touched_agent_uris)
    end
  end

  def attach_csv(name)
    file = Tempfile.new([name, '.csv'])
    yield file
    file.flush
    file.rewind
    @job.add_file(file)
  ensure
    file.close! if file
  end

  def log(message)
    Log.info("restore_agent_dates: #{message}")
    @job.write_output(message)
  end
end
