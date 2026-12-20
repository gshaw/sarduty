# Files

Files go in the file store, never the database (#1067): a photo in a row slows every
backup and every restore, and costs more to keep.
[App.Adapter.FileStore](../lib/app/adapter/file_store.ex) is the store: the only module
that knows where files are, and the only one that makes a key.

## Where

| Server     | Store                                                            |
| ---------- | ---------------------------------------------------------------- |
| Production | S3 bucket `sarduty-files` in Calgary (`ca-west-1`)               |
| Dev        | `db/files/`, or `sarduty-files-dev` when `FILES_BUCKET` is set   |
| Tests      | A scratch folder per run; `App.FileStoreOff` switches it for one |

The buckets, their IAM users, and the keys are in the private `sarduty-ops` repo
(`tofu/aws/files.tf`, `runbooks/files-keys.md`). Each server reads `FILES_BUCKET`,
`FILES_ACCESS_KEY_ID`, and `FILES_SECRET_ACCESS_KEY` (config/runtime.exs). Calls are
signed with Req's `aws_sigv4`; there's no AWS library.

## The key

```text
{owner}/{id}/{kind}/{token}/{variant}.{ext}
orgs/4/logo/logo.png
site/integration-test/k3f9a2b1c0d4e5f6/check.txt
```

- **owner** is `teams`, `orgs`, or `site`. `site` is SAR Duty's own and has no id.
  Owner first, so deleting a team or an organization is one prefix:
  `FileStore.delete_all(:teams, 12)`.
- **kind** is one of the kinds below, from the fixed list in `FileStore`.
- **token** is random (`FileStore.new_token/0`), and the row that owns the files keeps
  it. Keys never show names or D4H ids, and deleting the row deletes its folder. A kind
  with one file per owner, like a logo, has none.
- **variant** names each file of one thing: `original`, `show`, `tile`.

Only `FileStore.key/5` makes a key. A string that starts a key anywhere else fails
`App.Adapter.FileStoreKeysTest`.

## Kinds

| Kind               | Owner           | What                                                                                                                               | Lifecycle                                                                                            |
| ------------------ | --------------- | ---------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| `logo`             | `teams`, `orgs` | A team's or an organization's logo, `logo.png`                                                                                     | Kept; replaced by a new upload                                                                       |
| `integration-test` | `site`          | Adminland's Files test                                                                                                             | `expires=2d`; the test deletes it                                                                    |
| `form-draft`       | `teams`, `orgs` | A form draft's new PDFs, `{sha256}.pdf`                                                                                            | Go with the draft, saved or discarded                                                                |
| `safety-report`    | `teams`         | A waiting safety report's photos and PDFs, `{token}.jpg` or `.pdf`                                                                 | Go when it's accepted, declined, or deleted                                                          |
| `member-photo`     | `teams`         | A waiting member photo, `taken.jpg` and `cleaned.jpg`                                                                              | Go when it's accepted, declined, or replaced                                                         |
| `problem-photo`    | `teams`         | A Not in D4H problem's photo, from a contents check, `photo.jpg`                                                                   | Go with the problem, when its container is deleted                                                   |
| `batch-photo`      | `teams`         | A photo of a draft in an equipment batch (#1224), `original.jpeg`, `show.jpeg`, and `tile.jpeg`, whether or not the team has Files | Go once D4H has the photo, or when it's retaken, refused by the virus check, or its draft is deleted |
| `files`            | `teams`         | An activity's, an equipment item's, or a model's files: `original`, then `show` and `tile` for a photo, `tile.png` for a PDF       | Go when the file, its record, or its team is deleted                                                 |

Coming, each in its own PR: certificates, letters, forms,
imports and exports (`expires=7d`). The layout a year out is in #1067. Certificates,
letters, forms, and the Outbox's attachments still keep their bytes in the database until then,
and nothing new joins them: a new `:binary` schema field fails
`App.Adapter.FileStorePayloadTest`.

A team's logo is the bytes D4H or Records has, saved by the refresh and by Change logo
(`RefreshD4HData.save_logo/3`), so `logo.png` may hold a JPEG. Whether a team
has a logo is `Team.has_logo?/1`, which never asks the store.

## The buckets

Every bucket is the same: Block Public Access, no ACLs, SSE-S3, HTTPS only, and
versioning. A replaced or deleted file's old version is gone for good after 30 days,
which is the 30-day promise. Short-lived files are tagged, not put in a folder:
`expires=2d`, `7d`, or `14d` deletes the file that many days after it was put.
`FileStore.put/3` tags a file from its kind.

## The virus check

Every new file in `files` is checked for viruses before the team sees it (#1184).
GuardDuty Malware Protection for S3 scans each object put in `sarduty-files` and tags
it `GuardDutyMalwareScanStatus` with its answer; `FileStore.virus_check/1` reads it.
`App.Operation.CheckFile` waits for every variant of a file: clean shows it, a virus or
a file the check can't read deletes it and emails whoever added it, and no answer after
an hour refuses it and reaches Honeybadger.

The check must be on for the bucket, with tagging, before a release that reads it
deploys: production sets `FILES_VIRUS_CHECK=on`, and without the
check every new file is refused after an hour. Dev and tests have none, so a file is
clean at once. Files added before the check aren't checked.

## Adding files

Any member who opens an activity adds files to it, attended or not, a coming one too;
only a team admin adds to an equipment item or a model (`AddFiles.check/2`). An activity
with logged time, or one D4H deleted, takes none.

An activity's, an equipment item's, or a model's files are added on its Files tab
([Web.Components.FilesTab](../lib/web/components/files_tab.ex)), in place: Add files
opens the file picker, and files dropped or pasted anywhere on the page are added the
same way (/styles/file-drop). Each uploads into the grid with Cancel, is checked on
arrival (`Service.RecordFile.check/1`) so one SAR Duty can't keep is refused by name,
and goes in with `App.Operation.AddFiles` the moment it's up, one file at a time, under
`App.TaskSupervisor`, so leaving the page never loses one. Then the virus check above;
the tab shows the file once it's clean, with no reload, since every change to a file
tells the team's open pages (`RecordFile.changed/1`). Up to 20 at a time, 25 MB each.

A PDF's page shows it in a frame, the browser's own viewer, with the PDF's faded first
page over it until the viewer has the file (the PdfFrame hook). Chrome's frame fires
load as soon as its viewer starts, then sits dark while the file comes. So the page
reads the file first and gives the frame a `blob:` address for what it read: the frame
starts with the whole file, the file comes once, and the cover fades as the viewer draws.
Chrome's viewer then names a PDF with no title of its own by that address, not its file
name; the Download bar under the frame has the name. A phone shows no frame and
downloads none.

## Renaming a file

Rename file, in Actions on every file's page, is for whoever may delete the file
(`DeleteFile.may?/2`). `App.Operation.RenameFile` changes the row's `name` alone: the
ending stays, since the bytes are what they were, and the key and the address never held
the name. Its ETag does, so a browser with a copy downloads it under the new name. A
certificate's or a safety report's files have no Rename: they go to D4H under the name
they came with.

## Rules

- A file's bytes never go in a database column. The row keeps the token, and a time such
  as `logo_at` when it needs to say there is one.
- Put the file first, then save the row. A store that refuses the file leaves the row
  as it was.
- A file people see goes through the app, never a public bucket URL.
- Delete a file with `FileStore.delete_later(keys)`, never `FileStore.delete/1` inline,
  in the transaction that deletes its rows. It queues `App.Worker.DeleteFilesWorker`,
  which Oban tries 10 times with backoff while the store refuses; a job that runs out
  reaches Honeybadger (#1161). Only for a key nothing can put again before the job runs,
  such as one under a row's token: a logo's key is reused, so a new logo replaces the
  old with `put`. Form drafts keep their own worker, `DeleteDraftFilesWorker`, which
  keeps the row until its files are gone, and Adminland's Files test deletes inline,
  since the delete is what it tests.
- Deleting a team or an organization deletes its prefix. A team deleted with a snapshot
  keeps its files as long as the snapshot, 7 days, so a restore has them; they go when
  the snapshot does (`DeleteTeam.prune_snapshots/1`).

## Adding a kind

1. A line in `FileStore`'s `@kinds`: its folder, owner, whether it has a token, and its
   `expires` tag or nil.
2. A row in the table above. The test checks it names the owner and the tag.
3. An operation that puts the file and saves its row, and deletes them as Rules says:
   `FileStore.delete_later/1` in the row's transaction for a key under a token, `put`
   over the old file for a reused key like a logo's.

No bucket or IAM change: the IAM user may reach the whole bucket.
