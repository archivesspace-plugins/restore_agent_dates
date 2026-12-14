# Trying the plugin by hand

```bash
test/run.sh try 3.0.0
```

This takes 5 to 15 minutes, longer the first time (it creates the 2.8.1 data). It upgrades a fresh copy of the 2.8.1 test data with that release and starts it with the plugin at http://localhost:8080 (admin / admin). The backup URL is already configured. Run `test/run.sh try` with the next version (3.0.2, 3.5.1, 4.2.1, 5.0.0-RC1) to start over on another release, and `test/run.sh down` to delete everything.

## The data

ArchivesSpace 2.8.1 data, upgraded by the release, so migration 143 lost 313 agent dates:

- 500 people named `Seed, Person N (single|range[, relationship])`: a single or range date of existence, a use date on the name, and every 4th one a relationship date to the previous person. Person N is agent N + 1, for example Person 369 is `/agents/agent_person/370`.
- `Seed, End role` (agent person 502), with the existence date `-1950`.
- `Seed family`, `Seed corporation`, `Seed software`, each with a date of existence and a use date.

## Steps

Select the repository **ANW3179**. The job is under **Create > Background Job > Restore Agent Dates**.

1. **Lost dates.** Open Person 369 (single) (`/agents/agent_person/370`): no dates of existence, and the name has no use date.
2. **Count.** Run the job with mode *Count unlinked dates*. The log says 313, and the attached CSV lists them.
3. **Edge cases**, optional, before the dry run:
   - Edit Person 369 (single) and add the date of existence it lost (single, begin, expression and standardized `1869`), then save. Saving also recreates the agent's name.
   - Delete one of the people, for example Person 400.
4. **Dry run.** Run the job with mode *Dry run*. The attached CSV has one line per lost date: `would restore`, or `skipped` with a reason (`already has this date`, `name_person ... no longer exists`, `agent_person 401 no longer exists` for the edge cases above), plus the agent and the date values. The agents still have no dates.
5. **Stale form.** Open the edit form of Person 372 (range, relationship) (`/agents/agent_person/373/edit`) in a second tab and leave it open.
6. **Restore.** Run the job with mode *Restore*. The report matches the dry run, with `restored` in place of `would restore`. *New & Modified Records* lists the changed agents.
7. **Restored dates.**
   - Person 369 (single): the date of existence, and no second copy if you added one in step 3.
   - Person 370 (range) (`/agents/agent_person/371`): a range date of existence, 1870 to 1930, and a use date on the name.
   - Person 372 (range, relationship): a relationship date, 1890.
   - End role: a single date with role *end*.
   - The family, corporation and software agents have their dates back.
8. **Conflict.** Save the stale form from step 5: ArchivesSpace reports that the record was changed, instead of overwriting the restored dates.
9. **Search.** After the indexer catches up (a minute or so), the restored agents are reindexed: search for one and open it from the results. Published agents show the dates on the public interface (http://localhost:8081).
10. **Rerun.** Run *Count* again: only the skipped dates are left. Run *Restore* again: only `skipped` lines, nothing changes.
11. **Permissions**, optional: a user who is not a system administrator does not see the job type.
