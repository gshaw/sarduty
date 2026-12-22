# Production access

People and agents reach production one way: [bin/prod](../bin/prod). It runs a task from
[lib/app/ops/](../lib/app/ops) inside the running app, and the app records each run as a
`prod_task` event on `/admin/events`: who ran it, the agent if one did, the task, its
arguments, why, the rows, and the outcome. It's kept two years and backed up with the
database. The output is never kept, since it can name members, and nothing goes into
GitHub. The design and its reasons are #517.

```sh
bin/prod list                                       # the tasks, one line each
bin/prod query "select count(*) from teams" --why "#970 who signs"
bin/prod jobs RenewLetterCodes --minutes 15 --why "#970 backfill after v491"
bin/prod fix make-admin someone@example.org --why "new admin"
bin/prod console --why "app won't boot"
```

- **`--why` is required**: an issue number or a sentence. It's what makes the record
  readable later.
- **Who you are** is the SAR Duty admin with your `git config sarduty.email`, or
  `user.email` when that isn't set. It's self-declared, as with any shell.
- **What holds** is the rules and [the hook](#the-hook), and they aren't a lock.
  `sarduty-ops` uses a deploy key of its own, which works at any time for any person or
  agent on Gerry's Mac. The rules: production only through `bin/prod`, and a deploy only
  when Gerry asks.
- **Reads run any time a question needs production.** A task that changes data runs as
  `bin/prod fix TASK`, and only when asked.
- **Transport:** the `bin/rpc` of a `sarduty-ops` checkout, the private repo that runs the
  servers, at `~/Developer/sarduty-ops` or `$SARDUTY_OPS`. It reaches a server through AWS
  and calls `App.Ops.main/1` with the request as base64 JSON.
  `SARDUTY_PLACE=trial` runs a task on the trial instead. `bin/prod` prints only what's
  between `App.Ops`'s markers, and exits 1 when the task failed and 3 when the app didn't
  answer.

## query

`query` runs one SQL statement on its own read-only connection, so a write fails however
it's written. It stops at 10 s and prints at most 50 rows. A heavy query competes with
every page and the D4H sync for the database's CPU, and on 2026-10-25 one slowed every
page for 7 minutes. Aggregate in SQL and return a few rows. Analysis that needs
every row runs on a decrypted copy of a nightly backup, which `sarduty-ops` gets.

A query's SQL is kept in its event. Find rows by id, not by a person's name or email,
where you can.

## Adding a task

A question asked twice, or any write, becomes a task: a module in `lib/app/ops/` that
does `use App.Ops.Task` and defines `run/1`, plus a line in `App.Ops`'s list. It's
reviewed in its PR like any code, before it ever runs.

- A task never reads or prints a secret.
- It prints the fewest fields that answer the question.
- A task that changes data says `write: true`, so it runs only through `bin/prod fix`.
- A one-off fix is a task deleted after it ran; git keeps it.

## console

`console` records that a shell opened, then opens one in the running app's container. It's for people,
when no task does the job: rolling back a migration, or letting
an admin back in when D4H drops both admins. It opens even when the app doesn't answer,
since that's when it's needed. What's done in the shell isn't recorded, so say it on the
issue. Anything done there twice becomes a task.

## The hook

[.claude/hooks/prod-guard](../.claude/hooks/prod-guard) runs before every Bash command an
agent runs in this repo. It refuses `sarduty-ops`'s own ways into production
(`bin/rpc`, `bin/psql`, `bin/exec`, `bin/server`, and Kamal's `app exec`),
`aws ssm start-session`, reading its deploy key (`fnox get` of either half, or running
`lib/deploy-key`), and `bin/prod console`. It asks you before `bin/prod fix`,
naming the task and why. The hook checks the command's text, so it stops habits, not a
determined person. It and the rules are all that hold, and they aren't a lock.

An agent runs `bin/prod` as one plain command, with nothing chained before or after it,
so a prompt shows only that command. The hook reads the whole command text, so a commit
message or heredoc that names a refused command is refused too: write that text with a
file tool and pass the file.

Records gets the same shape in its own repo.
