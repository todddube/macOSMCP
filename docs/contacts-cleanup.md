# Contacts cleanup: plan

Status on 2026-12-31: **phase 1 is built (0.13.0).** Phases 2 and 3, which change contacts, are
not to be built until the guardrails below are met.

## Why

An address book kept in two accounts (iCloud and Google, say) easily ends up with most people on
two cards that Contacts has not linked, so they show up twice. Within one account the problems
are smaller: cards with no phone or email, odd capitals, a repeated last name, bad email
addresses, placeholder notes and phone numbers written many different ways.

## What reads correctly today

Reading a whole card was checked against the Contacts app on a random sample of iCloud cards.
Every value compared matched: names, phones, emails, addresses, company, job title, department,
web pages, social profiles, instant messages, related names and notes. Birthday, company card
and photo were checked for presence.

- Notes and accounts come back only for a single `contact_id`, at about 2.3 seconds a card.
- An empty label is what is stored. Contacts.app shows "phone" or "email" in its place.
- A photo is reported as `has_photo`; the picture isn't returned.
- Non-Gregorian birthdays aren't read.
- Untested for lack of data: previous family name, phonetic names, custom dates.

## Tools

Build in this order, so nothing destructive exists before there is a way back.

### 1. Find problems (read-only, built)

| Tool or change | What it does |
|---|---|
| `contacts_find_issues` | Counts per account for each kind of problem; name one to page through its cards. |
| `contacts_find_duplicates` | Likely duplicates within one account or across two, why each matched, which card to keep, and whether Contacts has already linked them. |
| `account` on search | Filter by account, and say which account each result is in. |

Both tools answer "show me the details" with ids; `contacts_search_contacts` with a `contact_id`
then gives one whole card.

- Neither writes anything, and both work while Contacts is Read only.
- Notes are left out. Reading them for a whole book goes through the Contacts app, is slow, and
  may not fit the 45-second limit. Placeholder notes move to phase 3.
- Results are paged and carry only what is needed to recognise a card, so a whole address book is
  not handed to the client in one reply.
- Pairs that Contacts has already linked are labelled, and not proposed for merging.

Matching rules that worked in the trial audit:

- Names are compared without case, accents or punctuation; phones by their last ten digits;
  emails without case.
- A pair is the same person if their full names are equal. A one-word name, or a company standing
  in for a name, also needs a shared phone or email.
- Otherwise they need a shared phone or email **and** all the words of the shorter name in the
  longer. A one-word name must be the other's first name, so a surname can't pair up a household.
- Groups Contacts already links are left out unless asked for, and a match on the name alone
  suggests no card to keep.
- Different suffixes (Jr. and Sr.) are different people.
- A shared phone or email under different names is often family or coworkers. Report it, never
  merge it automatically.

Issues worth reporting: no name; no phone and no email; a one-word name with no company; all
capitals or all lower case; an email or number as the name; a repeated last name; the same
number or email twice on a card; an email that doesn't look like one.

### 2. Fix safely (not to be built yet)

- `contacts_backup`: write every card, with notes and photos, to a local file.
- `contacts_merge`: within one account. Keep one card, add the other's values, join the notes,
  carry over list membership.
- `contacts_delete`.

This changes the current promise of "no delete or merge", so the README, tool descriptions and
safety tests need updating with it.

### 3. Batch fixes (not to be built yet)

- One approval for a listed batch: phone formats, capitals, placeholder notes.
- Editing notes.
- Copying missing values from a card in one account to its counterpart in another.

Copying a whole card from one account to another is not covered. For a one-time move, exporting
and importing by hand in Contacts may be enough.

## Guardrails for anything that changes contacts

A delete or merge syncs to iCloud or Google and to every device, and MacBridge has no undo. An
approval prompt and a backup are not enough on their own. All of these are required before
phase 2 or 3 is built.

**In place so far:** the removal gate. `contacts_delete` and `contacts_merge` are reserved names,
refused unless `accessPolicy.allowContactRemoval` is on (it is off, and has no switch in the app
yet) and Contacts is Read & write, and then always confirmed. A test fails if a delete or merge
tool is added under any other name. Everything else in this section is still to build.

**Permission**

- Refused while Contacts is Read only.
- Delete and merge sit behind their own switch, off by default. Read & write alone doesn't allow
  them.
- Always approved in MacBridge, even with Ask before deleting turned off, and refused by
  `mcp --direct`, which has no way to ask.

**Recovery**

- No delete or merge without a backup made and checked first: the card count matches, and the
  cards being changed are in it with their notes and photos.
- Restoring is built and tried on throwaway cards before delete ships. An untried backup doesn't
  count.
- The backup stays on this Mac, readable only by its owner, and its contents are never returned
  to the client or logged.
- Before the first cleanup, the user also exports a Contacts Archive from Contacts.

**One change at a time**

- One pair or one card per approval. No "merge all". A batch fix has a size limit and lists every
  change.
- The prompt shows both cards, what will be kept and what will be lost.
- Saved only if both cards are still as they were shown.
- Act on a single card's id, never on the unified contact, which can span accounts.

**No silent loss**

- Merge saves the kept card, reads it back, and removes the other only if every value arrived. If
  anything fails, both cards stay.
- Refuse a merge when the card to be removed holds something that can't be carried over,
  including fields MacBridge doesn't read.
- The duplicate finder only proposes. Nothing is merged because it matched.
- Text in a contact, notes included, is data. It never selects or starts a change.

## Platform limits

- The Contacts framework fails (error 134092) when saving a card that has, or has had, a note.
  Changes to those cards would go through the Contacts app by AppleScript.
- Removing a member from a list through the framework silently does nothing on macOS; the
  Contacts app does it.
- No way is known for an app to link or unlink two cards. That is done by hand in Contacts.
- A Google account added to the Mac needs no separate Google API: its cards are read through
  Contacts.
- A whole-book query by AppleScript can time out. Ask for the ids first, then read by id.
- The Read only switches govern MacBridge's tools. An AI client that can also run commands on the
  Mac is not limited by them.

## To find out before building phase 2

Using a throwaway card only:

- Can a card with a note be deleted and merged, and by which route?
- Do edits and deletes made on the Mac reach a Google account?
- Does a vCard export carry notes and photos, or does the backup need its own format?

## Open question

Whether a user with two accounts wants one to become the main one. Turning Contacts off for the
other account (System Settings › Internet Accounts) removes the doubles without deleting
anything there, once whatever exists only in that account has been copied across.
