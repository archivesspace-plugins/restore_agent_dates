# restore_agent_dates

An ArchivesSpace plugin that finds and restores agent dates lost when a database was upgraded from a version before 3.0 ([archivesspace/archivesspace#4458](https://github.com/archivesspace/archivesspace/issues/4458)). Works with ArchivesSpace 3.0.0 and later.

## The problem

Migration 143 runs when a database is upgraded from a version before 3.0 to 3.0 or later. It converts agent dates into structured dates. In databases with more than 1,000 rows in the `date` table, it skipped part of the agent dates. Those dates are still in the `date` table, but they lost the link to their agent, name or agent relationship, so they no longer show up anywhere in ArchivesSpace.

ArchivesSpace v5.0.0 and later include the fix for the migration. v5.0.0-RC1 does not.

## Who does not need this

You don't need the plugin if any of these applies:

- Your installation started on 3.0 or later. Migration 143 only converted data that existed before 3.0.
- Your `date` table had 1,000 rows or fewer when you upgraded to 3.0. The migration lost dates only after its first 1,000 rows.
- You upgraded from a version before 3.0 directly to v5.0.0 or later.

If you are unsure, install the plugin and run the count (below). It needs no backup and changes nothing.

## Installing

1. Stop ArchivesSpace.
2. Put this plugin in the `plugins` directory, as `plugins/restore_agent_dates`, with `git clone https://github.com/archivesspace-plugins/restore_agent_dates.git`, or from Code > Download ZIP on GitHub (rename the unzipped `restore_agent_dates-main` directory to `restore_agent_dates`).
3. Add it to `AppConfig[:plugins]` in `config/config.rb`, for example `AppConfig[:plugins] = ['local', 'restore_agent_dates']`.
4. Start ArchivesSpace.

The plugin adds a **Restore Agent Dates** background job (Create > Background Job). Only system administrators can run it. It has three modes.

## 1. Count unlinked dates

Run the job with mode **Count unlinked dates**. It needs no backup and changes nothing. The job log shows how many date rows belong to no record, and the job attaches them as a CSV file (`date_id, expression, begin, end`).

- 0: your database is not affected. You can remove the plugin.
- More than 0: these are almost certainly lost agent dates. Read on.

The same count in SQL:

```sql
SELECT COUNT(*) FROM date
WHERE accession_id IS NULL AND deaccession_id IS NULL AND archival_object_id IS NULL AND resource_id IS NULL
  AND event_id IS NULL AND digital_object_id IS NULL AND digital_object_component_id IS NULL;
```

## 2. Prepare the backup

- **A backup taken before the upgrade to 3.0.** The upgrade removed the link between each lost date and its agent, so only a backup from before the upgrade still has it. Restore it as a separate database, for example on the same MySQL server:

  ```bash
  mysql -u root -p -e "CREATE DATABASE aspace_pre_upgrade; GRANT SELECT ON aspace_pre_upgrade.* TO 'as'@'%';"
  mysql -u root -p aspace_pre_upgrade < archivesspace-backup-before-upgrade.sql
  ```

  The plugin only reads from this database.
- **Its JDBC URL in `config/config.rb`**, then restart ArchivesSpace:

  ```ruby
  AppConfig[:restore_agent_dates_dump_db_url] = "jdbc:mysql://localhost:3306/aspace_pre_upgrade?user=as&password=as123&useSSL=false"
  ```

  It lives in the configuration, not in the job form, so the password does not end up in the job record.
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
date_id,status,reason
1003,restored,agent_person_id 366
1011,restored,related_agents_rlshp_id 92
1020,skipped,agent_person 373 no longer exists
```

The `reason` of a restored date names what it was restored to. A date is skipped, and left untouched, in these cases:

| Reason | Meaning |
|---|---|
| `not in backup` | The backup has no date with this id. The backup is probably not from before the upgrade, or the date was added later. |
| `no agent link in backup` | The date belonged to no agent in the backup either. |
| `expression, begin differ from backup` | The date's values differ from the backup, so it can't be matched safely. |
| `agent_person 373 no longer exists` | The agent, name or relationship was deleted after the upgrade. |
| `... already has this date` | The same date was added again by hand. |

A `failed` line means an unexpected error. All dates of that agent are then rolled back and the other agents are processed.

Restored dates are converted exactly as the fixed migration 143 converts them: a single date becomes a single structured date (role "end" for expressions like `-1950`, otherwise "begin"), any other date a range.

## Known limit

Editing and saving an agent in ArchivesSpace recreates its names and relationships with new ids. Use dates of names and dates of relationships that belonged to an agent saved after the upgrade therefore show up as `name_person ... no longer exists` (or similar) and can't be restored. Re-enter those dates by hand, using the expression, begin and end values from the backup's `date` table.

## Testing

`test/run.sh` needs Docker. It creates data in ArchivesSpace 2.8.1, backs it up, upgrades a copy with each release (3.0.0, 3.0.2, 3.5.1, 4.2.1, 5.0.0-RC1 by default), and runs the three job modes against it through the API. `test/run.sh 3.5.1` tests one release, `test/run.sh down` deletes the test containers and data.
