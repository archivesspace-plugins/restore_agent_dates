#!/usr/bin/env ruby
# Seeds ArchivesSpace 2.8.1 (backend on :8089) with agents whose dates migration 143 loses:
# > 1000 date rows, agent dates interleaved with accession dates.
require 'net/http'
require 'json'

BACKEND = URI(ENV.fetch('BACKEND_URL', 'http://localhost:8089'))
AGENTS = Integer(ENV.fetch('AGENTS', '500'))

def call(method, path, body = nil)
  req = Net::HTTP.const_get(method).new(path, 'Content-Type' => 'application/json')
  req['X-ArchivesSpace-Session'] = @session if @session
  req.body = body.is_a?(String) ? body : body.to_json if body
  res = Net::HTTP.start(BACKEND.host, BACKEND.port) { |http| http.request(req) }
  raise "#{method} #{path}: #{res.code} #{res.body}" unless res.is_a?(Net::HTTPSuccess)
  JSON.parse(res.body)
end

def single(label, year, expression = year.to_s)
  {date_type: 'single', label: label, expression: expression, begin: year.to_s}
end

def range(label, from, to)
  {date_type: 'inclusive', label: label, expression: "#{from}-#{to}", begin: from.to_s, end: to.to_s}
end

@session = Net::HTTP.post_form(URI("#{BACKEND}/users/admin/login"), password: 'admin').then { |r| JSON.parse(r.body)['session'] }
repo = call(:Post, '/repositories', {repo_code: 'ANW3179', name: 'ANW-3179 test repository'})['id']

previous = nil
AGENTS.times do |i|
  n = i + 1
  year = 1800 + (n % 150)
  related = (n % 4).zero? && previous
  kind = [n.odd? ? 'single' : 'range', ('relationship' if related)].compact.join(', ')
  person = {
    names: [{primary_name: 'Seed', rest_of_name: "Person #{n} (#{kind})", name_order: 'inverted', source: 'local',
             sort_name_auto_generate: true, use_dates: [single('usage', year + 20)]}],
    dates_of_existence: [n.odd? ? single('existence', year) : range('existence', year, year + 60)]
  }
  if related
    person[:related_agents] = [{jsonmodel_type: 'agent_relationship_parentchild', relator: 'is_child_of',
                                ref: "/agents/people/#{previous}", dates: single('existence', year + 18)}]
  end
  previous = call(:Post, '/agents/people', person)['id']

  if n.even?
    call(:Post, "/repositories/#{repo}/accessions",
         {id_0: "ANW3179-#{n}", accession_date: '2020-01-01', dates: [single('creation', year + 100)]})
  end
  print '.' if (n % 50).zero?
end
puts

specials = {
  'end role' => ['/agents/people', {names: [{primary_name: 'Seed', rest_of_name: 'End role', name_order: 'inverted', source: 'local', sort_name_auto_generate: true}],
                                    dates_of_existence: [{date_type: 'single', label: 'existence', expression: '-1950', end: '1950'}]}],
  'family' => ['/agents/families', {names: [{family_name: 'Seed family', source: 'local', sort_name_auto_generate: true, use_dates: [single('usage', 1850)]}],
                                    dates_of_existence: [range('existence', 1800, 1900)]}],
  'corporate entity' => ['/agents/corporate_entities', {names: [{primary_name: 'Seed corporation', source: 'local', sort_name_auto_generate: true, use_dates: [single('usage', 1950)]}],
                                                        dates_of_existence: [range('existence', 1920, 1990)]}],
  'software' => ['/agents/software', {names: [{software_name: 'Seed software', source: 'local', sort_name_auto_generate: true, use_dates: [single('usage', 2001)]}],
                                      dates_of_existence: [single('existence', 1999)]}]
}
specials.each { |label, (path, json)| puts "#{label}: #{path}/#{call(:Post, path, json)['id']}" }
