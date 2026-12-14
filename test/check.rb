# Runs the plugin's three job modes through the backend API and checks the results.
# Expects the data from seed.rb, upgraded with an unfixed migration 143 (313 lost dates).
require 'net/http'
require 'json'

BACKEND = URI(ENV.fetch('BACKEND_URL', 'http://localhost:8089'))
REPO = 2
LOST = Integer(ENV.fetch('LOST', '313'))

def call(method, path, body = nil)
  req = Net::HTTP.const_get(method).new(path, 'Content-Type' => 'application/json')
  req['X-ArchivesSpace-Session'] = @session if @session
  req.body = body.to_json if body
  res = Net::HTTP.start(BACKEND.host, BACKEND.port, read_timeout: 300) { |http| http.request(req) }
  raise "#{method} #{path}: #{res.code} #{res.body[0, 300]}" unless res.is_a?(Net::HTTPSuccess)
  res.body
end

def json(method, path, body = nil)
  JSON.parse(call(method, path, body))
end

def check(label, ok, detail = nil)
  @failures += 1 unless ok
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? ": #{detail}" : ''}"
end

# Runs a job to the end, returns [status, log, csv lines of the first output file]
def run_job(mode)
  job = {'jsonmodel_type' => 'job', 'job' => {'jsonmodel_type' => 'restore_agent_dates_job', 'mode' => mode}}
  id = json(:Post, "/repositories/#{REPO}/jobs", job)['id']
  status = nil
  300.times do
    status = json(:Get, "/repositories/#{REPO}/jobs/#{id}")['status']
    break if %w[completed failed canceled].include?(status)

    sleep 2
  end
  log = call(:Get, "/repositories/#{REPO}/jobs/#{id}/log")
  files = json(:Get, "/repositories/#{REPO}/jobs/#{id}/output_files")
  csv = files.empty? ? [] : call(:Get, "/repositories/#{REPO}/jobs/#{id}/output_files/#{files.first}").lines.map(&:chomp)
  modified = json(:Get, "/repositories/#{REPO}/jobs/#{id}/records?page=1")['total'] rescue nil
  puts "  #{mode} job #{id}: #{status} | #{log.lines.map(&:strip).reject(&:empty?).last(2).join(' | ')}"
  [status, log, csv, modified]
end

def dates(path)
  agent = json(:Get, path)
  desc = lambda do |d|
    next nil unless d
    if d['structured_date_single']
      "single #{d['structured_date_single']['date_role']} #{d['structured_date_single']['date_expression']}"
    else
      "range #{d['structured_date_range']['begin_date_expression']}-#{d['structured_date_range']['end_date_expression']}"
    end
  end
  {existence: agent['dates_of_existence'].map(&desc),
   use: agent['names'].flat_map { |n| n['use_dates'] || [] }.map(&desc),
   rel: Array(agent['related_agents']).map { |r| desc.call(r['dates']) }}
end

@failures = 0
@session = JSON.parse(Net::HTTP.post_form(URI("#{BACKEND}/users/admin/login"), password: 'admin').body)['session']
puts "ArchivesSpace #{json(:Get, '/')['archivesSpaceVersion']}"

check('job type registered', json(:Get, '/job_types').key?('restore_agent_dates_job'))

status, log, csv = run_job('count')
check('count: completed', status == 'completed', status)
check("count: #{LOST} unlinked", log.include?("Unlinked date rows: #{LOST}"))
check('count: CSV lists them', csv.length == LOST + 1, "#{csv.length - 1} rows")
check('count: CSV columns', csv.first == 'date_id,date_type,label,certainty,expression,begin,end', csv.first)
check('count: CSV labels', csv.drop(1).all? { |l| l.split(',')[2] =~ /\A(existence|usage)\z/ }, csv[1])

# Edited before the dry run, which must then report exactly what the restore does.
# Saving an agent recreates its names, so the lost use dates of their names can't be restored.
def add_existence_date(path, date)
  agent = json(:Get, path)
  agent['dates_of_existence'] << {'jsonmodel_type' => 'structured_date_label', 'date_label' => 'existence'}.merge(date)
  call(:Post, path, agent)
end
# Same as the lost date 1014: skipped as a duplicate
add_existence_date('/agents/people/370', 'date_type_structured' => 'single',
                   'structured_date_single' => {'jsonmodel_type' => 'structured_date_single', 'date_role' => 'begin',
                                                'date_expression' => '1869', 'date_standardized' => '1869'})
# Like the lost date 1016 but approximate: not a duplicate
add_existence_date('/agents/people/371', 'date_type_structured' => 'range', 'date_certainty' => 'approximate',
                   'structured_date_range' => {'jsonmodel_type' => 'structured_date_range',
                                               'begin_date_expression' => '1870', 'end_date_expression' => '1930',
                                               'begin_date_standardized' => '1870', 'end_date_standardized' => '1930'})
SKIPPED = 3 # 1013 + 1015 (names recreated), 1014 (duplicate)

status, log, csv = run_job('dry_run')
dry_run_csv = csv
check('dry run: completed', status == 'completed', status)
check("dry run: would restore #{LOST - SKIPPED}", log.include?("would restore: #{LOST - SKIPPED}") && log.include?("skipped: #{SKIPPED}"))
check('dry run: CSV', csv.first == 'date_id,status,reason,agent,date_of,date_type,label,certainty,expression,begin,end' && csv.length == LOST + 1, "#{csv.length - 1} rows")
check('dry run: nothing written', run_job('count')[1].include?("Unlinked date rows: #{LOST}"))

status, log, csv, modified = run_job('restore')
check('restore: completed', status == 'completed', status)
check("restore: restored #{LOST - SKIPPED}, skipped #{SKIPPED}", log.include?("restored: #{LOST - SKIPPED}") && log.include?("skipped: #{SKIPPED}"))
check('restore: CSV', csv.length == LOST + 1 && csv.count { |l| l.include?(',restored,') } == LOST - SKIPPED, "#{csv.length - 1} rows")
check('restore: report = dry run report, across batches', csv == dry_run_csv.map { |l| l.sub(',would restore,', ',restored,') },
      (csv - dry_run_csv.map { |l| l.sub(',would restore,', ',restored,') }).first(2).inspect)
row = ->(id) { csv.find { |l| l.start_with?("#{id},") }.to_s }
check('restore: skipped name date has agent, name and values',
      row.(1013).match?(%r{,skipped,name_person \d+ no longer exists,/agents/people/370,"?use dates of name Seed, Person 369 \(single\)"?,single,usage,,1889,1889,$}), row.(1013))
check('restore: same date added by hand is a duplicate', row.(1014).include?(',skipped,agent_person 370 already has this date,'), row.(1014))
check('restore: other certainty is no duplicate', row.(1016).end_with?(',restored,agent_person_id 371,/agents/people/371,dates of existence,inclusive,existence,,1870-1930,1870,1930'), row.(1016))
check('restore: modified agents listed', modified.to_i > 0, modified.inspect)

# Agent ids are the seed's person number + 1 (agent 1 is the admin user)
single = dates('/agents/people/370')
check('single date not doubled, name use date skipped', single[:existence] == ['single begin 1869'] && single[:use] == [], single.inspect)
range = dates('/agents/people/371')
check('range date next to the approximate one', range[:existence] == ['range 1870-1930', 'range 1870-1930'], range.inspect)
rel = dates('/agents/people/373')
check('relationship date', rel[:rel] == ['single begin 1890'], rel.inspect)
end_role = dates('/agents/people/502')
check('-1950 has role end', end_role[:existence] == ['single end -1950'], end_role.inspect)
{'/agents/families/1' => 'range 1800-1900', '/agents/corporate_entities/2' => 'range 1920-1990', '/agents/software/2' => 'single begin 1999'}.each do |path, expected|
  d = dates(path)
  check("#{path} restored", d[:existence] == [expected] && d[:use].length == 1, d.inspect)
end

status, log, csv = run_job('count')
check('count after restore: the skipped dates', log.include?("Unlinked date rows: #{SKIPPED}") && csv.length == SKIPPED + 1)
status, log, csv = run_job('restore')
check('second restore: only the skipped dates', status == 'completed' && csv.length == SKIPPED + 1 && csv[1..-1].all? { |l| l.include?(',skipped,') }, "#{csv.length - 1} rows")

puts @failures.zero? ? 'ALL PASSED' : "#{@failures} FAILED"
exit(@failures.zero? ? 0 : 1)
