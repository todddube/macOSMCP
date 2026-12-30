# Contacts cleanup: plan

Status on 2026-12-30: **proposed, nothing built.** This is the plan for tools that help tidy an
address book, and what was learned while testing against a real one.

## Why

An address book kept in two accounts (iCloud and Google, say) easily ends up with most people on
two cards that Contacts has not linked, so they show up twice. Within one account the problems
are smaller: cards with no phone or email, odd capitals, a repeated last name, bad email
addresses, placeholder notes and phone numbers written many different ways.

## What works today (0.12.0)

Reading a whole card was checked against the Contacts app on a random sample of iCloud cards.
Every value compared matched: names, phones, emails, addresses, company, job title, department,
web pages, social profiles, instant messages, related names and notes. Birthday, company card
and photo were checked for presence.

- Notes and accounts come back only for a single `contact_id`, at about 2.3 seconds a card.
- An empty label is what is stored. Contacts.app shows "phone" or "email" in its place.
- A photo is reported as `has_photo`; the picture isn't returned.
- Non-Gregorian birthdays aren't read.
- Untested for lack of data: previous family name, phonetic names, custom dates.

## Proposed tools

Build in this order, so nothing destructive exists before there is a way back.

### 1. Find problems (read-only)

| Tool or change | What it does |
|---|---|
| `contacts_audit` | Counts per account for each kind of problem. |
| `contacts_find_issues` | The cards with one kind of problem, paged. |
| `contacts_find_duplicates` | Likely duplicates within one account or across two, why each matched, and which card to keep. |
| `account` on search | Filter by account, and say which account each result is in. |

Matching rules that worked in the trial audit:

- Names are compared without case, accents or punctuation; phones by their last ten digits;
  emails without case.
- A pair is the same person if the names are equal, or they share a phone or email **and** a
  word of the name.
- A shared phone or email under different names is often family or coworkers. Report it, never
  merge it automatically.

Issues worth reporting: no name; no phone and no email; a one-word name with no company; all
capitals or all lower case; an email or number as the name; a repeated last name; the same
number or email twice on a card; an email that doesn't look like one; a note that is only
"[Attachments could not be synced]".

### 2. Fix safely

- `contacts_backup`: write every card, notes included, to a local file.
- `contacts_merge`: within one account. Keep one card, add the other's values, join the notes,
  carry over list membership.
- `contacts_delete`.

Every change is approved in MacBridge, showing what will change, and refused while Contacts is
Read only. Merge and delete take a backup first. This changes the current promise of "no delete
or merge", so the README, tool descriptions and safety tests need updating with it.

### 3. Batch fixes

- One approval for a listed batch: phone formats, capitals, placeholder notes.
- Editing notes.
- Copying missing values from a card in one account to its counterpart in another.

## Platform limits

- The Contacts framework fails (error 134092) when saving a card that has, or has had, a note.
  Changes to those cards would go through the Contacts app by AppleScript.
- Removing a member from a list through the framework silently does nothing on macOS; the
  Contacts app does it.
- No way is known for an app to link or unlink two cards. That is done by hand in Contacts.
- A Google account added to the Mac needs no separate Google API: its cards are read through
  Contacts.
- A whole-book query by AppleScript can time out. Ask for the ids first, then read by id.

## To find out before building phase 2

Using a throwaway card only:

- Can a card with a note be deleted and merged, and by which route?
- Do edits and deletes made on the Mac reach a Google account?
- Does a vCard export carry notes and photos, or does the backup need its own format?

## Open question

Whether a user with two accounts wants one to become the main one. Turning Contacts off for the
other account (System Settings › Internet Accounts) removes the doubles without deleting
anything there, once whatever exists only in that account has been copied across.
