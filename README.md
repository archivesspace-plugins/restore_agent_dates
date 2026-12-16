# restore_agent_dates

An ArchivesSpace plugin that finds and restores agent dates lost when a database was upgraded from a version before 3.0 ([archivesspace/archivesspace#4458](https://github.com/archivesspace/archivesspace/issues/4458)). Works with ArchivesSpace 3.0.0 and later.

## The problem

See also report in [ANW-3179](https://archivesspace.atlassian.net/jira/browse/ANW-3179).

Migration 143 runs when a database is upgraded from a version before 3.0 to 3.0 or later. It converts agent dates into structured dates. In databases with more than 1,000 rows in the `date` table (dates of all kinds of records, not only agents), it skipped part of the agent dates: dates of existence of agents, use dates of agent names, and dates of relationships between agents. Those dates are still in the `date` table, but they lost the link to their agent, name or agent relationship, so they no longer show up anywhere in ArchivesSpace.

Migration 143 first appeared in v3.0.0-RC1, which converted all agent dates and lost none. From v3.0.0-RC2 on, the migration reads the `date` table in batches of 1,000 rows ([the change](https://github.com/archivesspace/archivesspace/commit/0e89dbf77d1966c172680340cbe32314f89c57e8)), and that is what skips dates. Every release from v3.0.0-RC2 up to and including v5.0.0-RC1 has the problem. v3.0.0 was withdrawn and replaced by v3.0.1 because of an unrelated problem with agent contact notes. Both have the same migration 143, so most affected installations were upgraded to v3.0.1 or later, but an upgrade to v3.0.0 lost dates too. ArchivesSpace v5.0.0 and later include the fix.

## Who does not need this

You don't need the plugin if any of these applies:

- Your installation started on v3.0.0-RC1 or later. Migration 143 only converts data from v2.8.1 or earlier.
- You upgraded from v2.8.1 or earlier to v3.0.0-RC1, which lost no dates, or directly to v5.0.0 or later, which include the fix.
- Your `date` table had 1,000 rows or fewer when you upgraded from v2.8.1 or earlier to a release from v3.0.0-RC2 to v5.0.0-RC1. The migration lost dates only after its first 1,000 rows.
- Your database had no agent dates (dates of existence, use dates of names, or dates of relationships between agents) before that upgrade.

If you are unsure, install the plugin and run the count (below). It needs no backup and changes nothing.

## Still on v2.8.1 or earlier

Upgrade directly to v5.0.0 or later. It includes the fix for the migration, so no agent dates are lost and there is nothing to restore.

If you have to upgrade to a release before v5.0.0, plan for a cleanup afterwards that takes time, care and attention:

1. Take a database backup right before the upgrade, and keep it. Only this backup still knows which agent each lost date belonged to.
2. After the upgrade, install this plugin, count the unlinked dates and restore them with the backup, as described below.

Neither the plugin nor the SQL check can be used before the upgrade. The plugin needs v3.0.0 or later, and on a v2.8.1 database the SQL check counts every agent date as unlinked, because agent dates are still linked through columns it doesn't check.

## Installing

1. Stop ArchivesSpace.
2. Put this plugin in the `plugins` directory, as `plugins/restore_agent_dates`, with `git clone https://github.com/archivesspace-plugins/restore_agent_dates.git`, or from Code > Download ZIP on GitHub (rename the unzipped `restore_agent_dates-main` directory to `restore_agent_dates`).
3. Add it to `AppConfig[:plugins]` in `config/config.rb`, for example `AppConfig[:plugins] = ['local', 'restore_agent_dates']`.
4. Start ArchivesSpace.

The plugin adds a **Restore Agent Dates** background job (Create > Background Job). Only system administrators can run it. It has three modes.

## 1. Count unlinked dates

Run the job with mode **Count unlinked dates**. It needs no backup and changes nothing. The job log shows how many date rows belong to no record, and the job attaches them as a CSV file (`date_id, date_type, label, certainty, expression, begin, end`). A label of `existence` or `usage` marks a lost agent date.

- 0: your database is not affected. You can remove the plugin.
- More than 0: these are almost certainly lost agent dates. Read on.

The same count in SQL:

```sql
SELECT COUNT(*) FROM date
WHERE accession_id IS NULL AND deaccession_id IS NULL AND archival_object_id IS NULL AND resource_id IS NULL
  AND event_id IS NULL AND digital_object_id IS NULL AND digital_object_component_id IS NULL;
```

### Without a backup from before the upgrade

The plugin can't reattach the dates without such a backup: only the backup knows which agent each date belonged to.

- Keep the count CSV. It documents what was lost and is the starting point for re-entering dates by hand.
- Leave the unlinked dates in the database, don't delete them. They do no harm there, and if a backup turns up later, the plugin can still restore them. It can only restore dates that are still in the `date` table.

## 2. Prepare the backup

- **A backup taken before the upgrade to 3.0.** The upgrade removed the link between each lost date and its agent, so only a backup from before the upgrade still has it. Restore it as a separate database, for example on the same MySQL server:

  ```bash
  mysql -u root -p -e "CREATE DATABASE aspace_pre_upgrade; GRANT SELECT ON aspace_pre_upgrade.* TO 'as'@'%';"
  mysql -u root -p aspace_pre_upgrade < archivesspace-backup-before-upgrade.sql
  ```

  Grant to the same user and host as in your `AppConfig[:db_url]`: MySQL 8 doesn't create users with `GRANT`, so the command fails with ERROR 1410 if `'as'@'%'` doesn't exist. The plugin only reads from this database.
- **Its JDBC URL in `config/config.rb`.** The plugin doesn't add this setting: open `config/config.rb` in your ArchivesSpace directory, add the line below with your database name, user and password, and restart ArchivesSpace:

  ```ruby
  AppConfig[:restore_agent_dates_dump_db_url] = "jdbc:mysql://localhost:3306/aspace_pre_upgrade?user=as&password=as123&useUnicode=true&characterEncoding=UTF-8&useSSL=false"
  ```

- **A fresh backup of your current database**, taken just before the restore.

## 3. Dry run, then restore

Run the job with mode **Dry run**. It writes nothing. The job attaches a CSV report with one line per unlinked date and what would happen to it. If it looks right, run the job again with mode **Restore**.

ArchivesSpace can keep running meanwhile.

- Changed agents are reindexed, so the restored dates show up in search after the next indexer run. The job lists them under New & Modified Records.
- Staff who have one of those agents open for editing get a conflict error when they save, instead of overwriting the restored dates.

Keep the report of the restore job. It is the record of which dates were changed. A second run can't produce it again, because restored dates are no longer unlinked. The job is safe to run again: a second run only repeats the skipped lines.

When everything is restored, remove the plugin and the `restore_agent_dates_dump_db_url` setting.

## The report

```
date_id,status,reason,agent,date_of,date_type,label,certainty,expression,begin,end
1003,restored,agent_person_id 366,/agents/people/366,dates of existence,single,existence,,1869,1869,
1011,restored,related_agents_rlshp_id 92,/agents/people/370 /agents/people/371,relationship,single,existence,,1890,1890,
1020,skipped,name_person 371 no longer exists,/agents/people/372,"use dates of name Smith, Jane",inclusive,usage,approximate,1871-1931,1871,1931
```

The `reason` of a restored date names what it was restored to. The other columns describe the date:

| Column | Content |
|---|---|
| `agent` | The agent's URI in the staff interface. A relationship date lists both agents. `(deleted)` follows an agent that no longer exists. |
| `date_of` | `dates of existence`, `use dates of name ...` or `relationship`. |
| `date_type` to `end` | The date's values. |

A date is skipped, and left untouched, in these cases:

| Reason | Meaning |
|---|---|
| `not in backup` | The backup has no date with this id. The backup is probably not from before the upgrade, or the date was added later. |
| `no agent link in backup` | The date belonged to no agent in the backup either. |
| `expression, begin differ from backup` | The date's values differ from the backup, so it can't be matched safely. |
| `agent_person 373 no longer exists` | The agent, name or relationship was deleted after the upgrade. |
| `name_person 371 belongs to another agent than in the backup` | The name or relationship was deleted and its id reused by another agent. |
| `related_agents_rlshp 92 already has a date` | A relationship has at most one date, and this one already has one. |
| `... already has this date` | The same date, with the same label, certainty, era and calendar, was added again by hand. Each such copy stands in for one lost date. |

A `failed` line means an unexpected error. All dates of that agent are then rolled back and the other agents are processed.

Restored dates are converted exactly as the [fixed migration 143](https://github.com/archivesspace/archivesspace/pull/4468) converts them: a single date becomes a single structured date (role "end" for expressions like `-1950`, otherwise "begin"), any other date a range.

## Known limit

Some dates of names and relationships can't be restored, and have to be re-entered by hand.

Each lost date belonged to a database row: an agent, one of the agent's names, or one of its relationships. The backup records the id of that row, and the plugin uses the id to attach the date back. An agent keeps its id for good. Names and relationships don't: every time an agent is edited and saved in the staff interface, ArchivesSpace deletes the agent's names and relationships and creates them again, with the same content but new ids.

For example:

1. Before the upgrade, the agent "Seed, Person 369" has one name, stored as name row 370, with the use date 1889.
2. The upgrade loses the date. The backup still says it belongs to name row 370.
3. After the upgrade, someone edits the agent and saves it. The name is now stored as name row 512, and row 370 no longer exists.
4. The plugin can't find name row 370, so it skips the date with the reason `name_person 370 no longer exists`. An agent can have several names, so the plugin doesn't guess which new row the date belongs to.

This affects only use dates of names and dates of relationships, and only for agents that were saved at least once after the upgrade. Dates of existence belong to the agent itself and are always restored, and so are all dates of agents nobody has saved since the upgrade.

To re-enter a skipped date, use its report line. It names the agent, what the date belonged to (for example `use dates of name Seed, Person 369`) and the date's values.

## Testing

`test/run.sh` needs Docker. Run the commands below from the plugin directory. The ArchivesSpace images are amd64 only, so on Apple silicon Macs Docker runs them emulated, which is slower. The script creates data in ArchivesSpace 2.8.1, so that the upgrade really loses agent dates, backs it up as the pre-upgrade backup, and upgrades a fresh copy with each release.

| Command | What it does |
|---|---|
| `test/run.sh` | Runs the three job modes through the API on 3.0.0, 3.0.2, 3.5.1, 4.2.1 and 5.0.0-RC1, and checks the results. |
| `test/run.sh 3.5.1 4.2.1` | The same, for the given releases. |
| `test/run.sh try 3.5.1` | Upgrades a fresh copy with the release and leaves it running with the plugin, to try by hand at http://localhost:8080 (admin / admin). The backup URL is already configured. Run it again with another release to switch. Steps: [test/MANUAL_TESTING.md](test/MANUAL_TESTING.md). |
| `test/run.sh down` | Stops everything and deletes the test data. |
