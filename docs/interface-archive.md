# The archive as an interface

Other programs may read the archive that `mix ebox.archive` writes. This file
is what Ebox promises them. Ebox's tests hold it (`test/archive_test.exs`,
"the archive keeps its published contract"), and a change that breaks it is
announced here first.

Readers only read. They never write to the archive, and they do not depend on
Ebox's code or on `<archive>/.ebox/`, which is Ebox's own working state.

## Where it is

Wherever it was archived to (`mix ebox.archive DIR`). On a machine set up
with a `system.json` manifest, the path is the manifest's `provides.archive`.

## Layout

- `<archive>/<mailbox>/<system>/<folders…>/<name>.json`: one JSON file per
  letter, at any folder depth. `<system>` is `Post fra virksomheder` (e-Boks)
  or `Post fra det offentlige` (Digital Post).
- The letter's files sit in the **same directory** as its JSON, under the
  names in `files[].name`, the letter first, then attachments.
- File names are for people and are not part of the interface. Digital Post
  letters are named with a shortened id (`… [9d4f7e21].json`) while
  `message.id` is the full UUID. Find a letter by `(mailbox, message.id)`
  (or `(mailboxId, message.id)`), not by its name.

## Fields

| Field | Meaning | Always present |
|---|---|---|
| `source` | `e-boks` or `digitalpost` | yes |
| `mailbox` | The mailbox's display name (a person or a company) | yes |
| `mailboxId` | The service's id for the mailbox | yes |
| `message.id` | The service's id for the letter | yes |
| `folder` | The folder path below `<system>`, a list of strings | yes |
| `files[].name` | The letter's files, in order | yes |
| `files[].size` | A file's size in bytes, when the service gives it | no |
| `message.sender.name` (e-Boks) or `message.sender.label` (Digital Post) | Sender | no |
| `message.subject` (e-Boks) or `message.label` (Digital Post) | Subject | no |
| `message.received` (e-Boks, local time without zone) or `message.receivedDateTime` (Digital Post, UTC with `Z`) | When it arrived | no |
| `evaluation.summary`, `evaluation.important` (bool), `evaluation.respondBy` (`YYYY-MM-DD` or null) | Claude's reading, once `mix ebox.triage --evaluate` has run | no |

Everything else in `message` is the service's own data, passed through, and
may change when the service changes. New fields may appear at any time.

## What stays stable

1. **`message.id` never changes for a letter**, also when it is filed in
   another folder. `mailboxId` never changes for a mailbox.
2. **`mailbox` is a name.** It is the mailbox's display name as the service
   gives it, and it is also the directory name. If a company is renamed,
   letters archived afterwards come under the new name, and older ones stay
   under the old one. A reference that must outlive a rename should keep
   `mailboxId` as well.
3. A letter's JSON is not removed from the archive. Filing moves the JSON and
   its files together to another folder; nothing else moves them.
4. The fields above keep their names and meanings.

## Refs

A letter's ref, for other systems to store and to ask a host about, is

    ebox:message:<source>/<mailboxId>/<message.id>

for example `ebox:message:digitalpost/5b0e2c1a-…/9d4f7e21-…`. It is made
only of the stable fields above, so it survives filing and renamed
companies. `<source>` is part of it because e-Boks and Digital Post give out
ids independently. Split it on the first two `/` after `ebox:message:`;
`message.id` may in principle contain `/`.

When Ebox runs under a host (`lib/ebox/web/host.ex`, protocol version 2),
it draws, searches and hands over the files of letters by this ref, and
lets the owner file a letter, add a reminder or have Claude read it from
the host's page, through the same code as its own app (`Ebox.Actions`).
What its `attention` lists is decided in one place, `Ebox.Attention`
(`lib/ebox/attention.ex`).
