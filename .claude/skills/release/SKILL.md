---
name: release
description: Draft the notes for a prod API release (a `v*` tag) — the compatibility note CLAUDE.md requires, the developer-facing changelog for the /me, MCP and OAuth surfaces, from the diff since the last tag, into release_notes/v<version>.md, which becomes the tag message and the GitHub release — and the pre-tag checklist, which goes in the notes PR's description and never in that file. Triggers: "release", "cut a release", "tag", "prod deploy", "release notes", "compatibility note", "what's in this release".
---

# Releasing the API

A prod release is a `v*` tag on `main`: `deploy-api-prod.yml` deploys it, then publishes
`release_notes/<tag>.md` as the GitHub release. The file is the one record of the release. It is
committed to `main` **before** the tag and reused as the tag's message, so nothing is written twice.

The file is public: it is the GitHub release. It has two readers, so it has two sections:

| Section           | Reader                                 | Question it answers                                   |
|-------------------|----------------------------------------|-------------------------------------------------------|
| **Compatibility** | installed app builds (CLAUDE.md floor) | what changed in any contract, and who is still served |
| **Developers**    | people on `/me`, MCP and OAuth         | what they can now do, and what behaves differently    |

**Nothing for the person shipping it goes in the file**: no "Before tagging", no "After the
deploy", no checklist, no boxes, no step that says what to apply, deploy, load or check, however
it is worded. That is a runbook, and a runbook published is our operations read by strangers. It
goes in the description of the PR that adds the notes (section 4). Notes up to v0.19.0 carry such
a section; don't copy it.

`release_notes/v0.8.0.md` predates the sections (it is the v0.8.0 tag message, backfilled); the
files after it show the two sections.

## 1. Find the range

```sh
git fetch --tags
git describe --tags --abbrev=0 --match 'v*' origin/main   # the last thing prod got
git log --oneline <tag>..origin/main
```

The range is always tag to `origin/main`, since the tag ships `main`, not your branch.

## 2. Read the diff, not the log

Commit subjects describe how the work went: a fix inside the range for something introduced
inside the range never shipped, and a feature added then removed (an event, a route) is nothing.
Read what changed between the two trees:

```sh
git diff --stat <tag>..origin/main -- api/lib/routes api/lib/core api/lib/models api/lib/inputs \
  api/lib/mcp api/lib/oauth shared/heart_models/lib database/migrations
git diff <tag>..origin/main -- api/lib/routes/index.dart api/lib/core/app.dart   # routes added or gone
git diff <tag>..origin/main -- shared/heart_models/CHANGELOG.md                  # what the app's pull gets
git diff --name-only <tag>..origin/main -- database/migrations                   # what the deploy applies
git diff <tag>..origin/main -- infrastructure/app/environments/prod infrastructure/app/stacks infrastructure/global
```

Where a change landed tells you its reader:

- `api/lib/routes/**`, `api/lib/core/*router*`, `api/lib/inputs/**`, `toMap` in `api/lib/models/**`,
  `api/lib/core/handler.dart` (status codes, error `code`s) — **contracts**. Every one goes in
  Compatibility, classified.
- `/me`, `/mcp`, `/oauth`, `api/lib/mcp/tools.dart` — also **Developers**.
- `shared/heart_models/lib/**` — Compatibility, by its CHANGELOG version range.
- `database/migrations/**` — the PR's checklist (the API deploy applies them). In Compatibility only
  if a response changes because of it.
- `infrastructure/**` — the PR's checklist, when prod or global changed. A gateway setting that
  changes a status code (a throttle, a gateway response) is also a contract.
- `site/**` — the site deploys from `main` on its own; mention it only when the release depends on
  a page being live (the OAuth consent page, the issuer metadata).
- tests, docs, CI, `.claude/**`, style-only commits — nowhere.

## 3. Write the sections

### Compatibility

The CLAUDE.md compatibility note, as a table: every contract change since the last tag, one row
each, classified as one of:

- **additive** — a new route, optional field or key, vocabulary value, package member;
- **widening** — the server accepts more than before;
- **tightening** — the server accepts less; say why no installed build sends what is now refused;
- **a phase of a named plan** — a breaking change; link its plan (the `breaking-change` skill).

A breaking change outside a plan is not a row; it stops the release. Installed builds can't be
patched, so a breaking change ships only one of two ways, and its row names which:

- **The minimal supported version moves.** `MIN_APP_VERSION` rises and every build below it
  gets a 426 on every request. It is a product decision, announced ahead, and the row names the
  new floor.
- **A new `v<n>/` carries the change.** The old version keeps serving the old shape to the builds
  that read it, and the row says which version gets the change and which keeps serving. Its first use
  is infrastructure work; the plan covers it.

Then state the oldest app version served correctly, what older builds lose, and whether
`MIN_APP_VERSION` moves (it never moves as a side effect).

Database-only changes (a column no response carries) are one row marked "database only", so the
next reader doesn't have to re-check.

### Developers

Only what a person on the token, MCP or OAuth surfaces would notice, in their words: routes and
their purpose, MCP tool names, limits and the codes they return, auth changes. Link
`https://heart-of.me/developers.html` and the design docs on `main` for detail. No internal
names (no Dart symbols, no table names). Empty when nothing changed for them: say so in one line.

`developers.html` carries the generated reference for `/me` (`make openapi`), so link it rather
than repeat what a route's schema says. MCP tools and OAuth have none, so this section still names
every changed tool exactly. The site ships by hand (`scripts/site.sh`): a release that changes
`/me` also needs a site deploy before the reference is true.

## 4. Ship it

1. Commit `release_notes/v<version>.md` to a branch, open a PR, merge. The notes are reviewed
   like code. The user's call on wording wins. **The PR's description holds the checklist** for
   whoever tags, in order, a box per step:
   - Terraform the release depends on, one step per stack and account, each saying what the
     apply changes, and the ones already done with their date;
   - state the release needs in prod that no apply or deploy creates (a secret, a loaded table);
   - the migrations the deploy will apply, by filename;
   - anything the deploy does after the code lands, and anything broken between an apply and
     the tag;
   - after the deploy: what is seen when it worked, one line each.

   A procedure itself lives with the thing it operates (the script's docstring, the nearest
   README); the checklist points at it.
2. Tag the merge, with the file as the message. The message comes from `origin/main`, not the
   working tree, so the command works from any checkout, however far behind. `--cleanup=verbatim`
   keeps the lines starting with `#`, which git would otherwise strip as comments, title and
   headings included:

   ```sh
   git fetch && git show origin/main:release_notes/v<version>.md \
     | git tag -a v<version> --cleanup=verbatim -F - origin/main && git push origin v<version>
   ```

   Tags and prod are the user's: draft, never push a tag unasked.
3. `deploy-api-prod.yml` deploys, then creates the GitHub release from the same file (title from
   its first line). A missing file skips that job with a warning and the run stays green: the
   deploy is never failed for a shipped tag. Commit the notes, then create the release by hand:

   ```sh
   gh release create v<version> --verify-tag --title "$(head -n 1 release_notes/v<version>.md | sed 's/^# //')" \
     --notes-file <(tail -n +3 release_notes/v<version>.md)
   ```
4. Walk the checks in the PR's description and tick what was seen there. Something that went
   differently and changes what the release is (a contract, a limit) is corrected in the file on
   `main` and in the GitHub release; how the deploy went is not recorded in either.

## Rules

- **Versions.** Minor for a release with new surface, patch for fixes only. The API's pubspec
  version is inert. `heart_models` versions are reported, never chosen here.
- **No session links, no local paths, no secrets, no operator steps** in the file. It is public on GitHub.
- **Real names only**: route paths, tool names and error codes exactly as the code spells them.
  Copy them from the diff, never from memory.
