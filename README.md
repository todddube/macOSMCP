<img src="docs/images/icon.png" width="128" align="right" alt="MacBridge app icon">

# MacBridge

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Platform: macOS 14+](https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey.svg)
![Swift](https://img.shields.io/badge/Swift-6-orange.svg)

**v0.13.0** (2026-12-31) — a free, open-source macOS **menu-bar app and MCP server** that gives Claude Code and Claude Desktop read
and write access to your **Calendar**, **Reminders** and **Contacts**, entirely on your Mac.

Swift package + Xcode app. No Python, no Node, and no network use except **Check for Updates…**,
when you click it. Requires macOS 14+. Free to use, modify and share under the
[MIT License](LICENSE). To build it yourself, see [BUILDING.md](BUILDING.md).

```
  Claude Code ───stdio──┐
  Claude Desktop ─stdio─┤   macbridge mcp        ← shim: no EventKit, no TCC of its own
  (any MCP client) ─────┘        │
                                 │ Unix socket, newline-delimited JSON
                                 ▼
                    MacBridge.app (menu bar)     ← the same binary, launched with no arguments
                    ├─ BridgeServer      one connection per client, kernel-verified identity
                    ├─ ToolRegistry      34 tools, name → handler table
                    ├─ ActivityLog       what the menu bar shows
                    └─ MacBridgeKit      EventKit and Contacts live here; TCC is granted once, to the app
```

<img src="docs/images/panel.png" width="380" align="right" alt="The MacBridge menu-bar panel with sample data: a graph of recent calls by app, the busiest tools, recent activity, clients and Mac access">

**What it's for:** ask Claude *"what's on my calendar tomorrow?"*, *"move my 3pm to Friday"*,
*"remind me to call the dentist on Monday at 9"* or *"what's overdue?"*, and it reads and writes
the same Calendar and Reminders you use on your Mac, iPhone and iPad (anything synced through
iCloud, Google, Exchange or other accounts set up in Calendar shows up too).

**Privacy and safety:**
- MacBridge talks to macOS on your Mac, and to the Contacts app to read a note or take a contact out of a
  list; it opens Contacts for that if it isn't running. It makes no network connections
  except **Check for Updates…** when you click it, and has no analytics. Your AI client does send
  what it reads to its own service, as it does with anything else you share with it.
- **Changing a contact asks you first**, every time, showing the old and new values. MacBridge can
  add contacts and edit them, but can't delete or merge them, and never writes notes.
  Contacts is optional: skip the permission and everything else works.
- Access to each app's data is granted once, to the app, through macOS's own permission
  prompts, and can be revoked in System Settings › Privacy & Security.
- **Ask before deleting** (on by default) shows a prompt you must approve before any event,
  reminder or list is deleted. Calendar, Reminders and Contacts can each be set to **Read only**.
- **You can always see which mode it's in.** The menu-bar icon carries a corner badge: an orange
  ✎ pencil while clients may change anything, a 🔒 lock when all three are Read only. Switch each from the panel,
  the icon's right-click menu, or Settings › Safety.
- Only your user account can reach the bridge, and the app checks which program is calling
  rather than trusting what the client says about itself.
- Signed with a Developer ID and notarized by Apple. MIT-licensed; every line is here to read.

<br clear="right">

## Features

- **Calendar:** search, create, move and cancel events, including repeating ones; find free time,
  check conflicts, add up busy hours, and create, recolour or delete calendars.
- **Reminders:** search by date, list, priority or text; create, complete and change them, up to 100
  at once; repeats, several alerts, start dates and lists.
- **Contacts** (optional): look people up and read the whole card, birthdays and lists; add and edit
  contacts with your approval; find problem cards and likely duplicates.
- **In your menu bar:** what each client is doing, one-click client setup, and a Read only switch
  each for Calendar, Reminders and Contacts.
- **For clients:** three ready-made prompts and four read-only resources.

What's planned is under [Coming next](#coming-next).

## Tools

| | Calendar (13) | Reminders (11) | Contacts (10) |
|---|---|---|---|
| Read | `calendar_list_calendars`, `calendar_search_events`, `calendar_find_available_times`, `calendar_check_conflicts`, `calendar_summarize_time` | `reminders_list_lists`, `reminders_search_reminders` | `contacts_search_contacts`, `contacts_count`, `contacts_list_groups`, `contacts_list_birthdays`, `contacts_find_issues`, `contacts_find_duplicates` |
| Write | `calendar_create_event`, `calendar_update_event`, `calendar_reschedule_event`, `calendar_open_event`, `calendar_create_calendar`, `calendar_update_calendar` | `reminders_create_reminder`, `reminders_update_reminder`, `reminders_bulk_update`, `reminders_complete_reminder`, `reminders_open_reminder`, `reminders_create_list`, `reminders_update_list` | `contacts_create_contact`, `contacts_update_contact`, `contacts_add_to_group`, `contacts_remove_from_group` |
| Destructive | `calendar_cancel_event`, `calendar_delete_calendar` | `reminders_delete_reminder`, `reminders_delete_list` | none |

One search tool per domain rather than several narrow ones: today's schedule, a text search,
overdue items and upcoming items are all parameters of `reminders_search_reminders` and
`calendar_search_events`. A model picks parameters more reliably than it picks between five
near-identical tools.

Highlights of what the two search tools answer:

- **"What did I get done this week?"** `reminders_search_reminders` with `completed_after` (and
  optionally `completed_before`) returns reminders finished in that window, newest first.
- **"What's high priority?"** Filter by `priority` (`high`, `medium`, `low`, `none`) or order by
  `sort_by: "priority"`.
- **"Meetings with Sarah."** `calendar_search_events`' `query` matches attendee and organizer
  names and addresses as well as title, location and notes.
- **Long results page.** Both searches take `offset`; `truncated` says there's more.
- **One reminder in full.** `reminder_id` looks up just that reminder, alerts included.

- **"What changed since yesterday?"** Both searches take `changed_after`, and results then say when
  each item was `modified_at`.

`contacts_create_contact` adds a person or company and refuses a name that already exists unless
told otherwise. `contacts_update_contact` changes names, company, job title and birthday, and adds or
removes phones, emails and addresses one at a time, so nothing is lost by being left out. A contact
kept in two accounts is changed one account at a time. macOS won't let MacBridge save a card that
has a note, or has had one, so edit those in Contacts.

Looking a contact up by id gives the whole card, including middle and phonetic names, social and
messaging accounts, related people and the note. Notes are read through the Contacts app, so macOS
asks once to let MacBridge control it, and the Contacts app opens if it isn't running. Whatever is in a note goes to the AI client that asked. `contacts_add_to_group` and
`contacts_remove_from_group` manage lists. Changes sync to iCloud, Google or wherever the card lives.

`calendar_summarize_time` answers "how much of my week is meetings?" with busy hours per day and per
calendar. Overlapping events count once and all-day events are counted apart, which a model adding
up events itself tends to get wrong.

`reminders_bulk_update` makes one change to up to 100 reminders ("push everything overdue to
Monday"): a due date, list, priority or completion. A new date without a time keeps each reminder's
own time of day, and any that couldn't be changed are listed with the reason. Reminders also take a
`start` date and several alerts before they're due (`alarms_minutes_before`, as events do); moving a
reminder moves its early alerts with it.

`contacts_search_contacts` finds people by name, company, job title, email, phone number or group,
`contacts_list_birthdays` says whose birthday is coming up, and `contacts_count` how many contacts
there are, in all and per account. A search needs something to look for, such as a name, a list or
an account: the whole address book is never returned in one reply.

`contacts_find_issues` counts the cards that need tidying, such as no phone or email, odd capitals
or a bad email address, and lists them a page at a time. `contacts_find_duplicates` suggests cards
that look like one person, within an account or across two, leaves out ones Contacts has already linked unless asked,
and says which card is fullest. Both only report, work while Contacts is Read only, and don't read notes.

Dates accept `YYYY-MM-DD`, `YYYY-MM-DDTHH:MM[:SS]`, full ISO-8601, or relative values: `today`,
`tomorrow`, `now`, `+7d`, `-3d`, `+2w`, `+1mo`, `+2h`, `+30min`. Output is always one canonical form, so a client never has
to guess. Times are in the Mac's local time zone, unless an event is given a `time_zone` (an IANA
name such as `America/New_York`): its times without an offset are then wall-clock times there.

`calendar_find_available_times` exists so a model proposing a meeting slot does not have to read
events and reason about the gaps itself. Events marked *free*, cancelled events and invitations
you declined do not block;
all-day events block their whole span. Birthdays, and all-day events on subscribed calendars such
as public holidays, don't block unless `include_subscribed` is set or `calendars` names them; timed
events on subscribed calendars still do. The result says what was left out.

`calendar_check_conflicts` answers "is 2pm Thursday free?" for a time the user named, by the same
rules, and lists what it overlaps. Back-to-back isn't a clash, and `ignore_event_id` leaves out the
event being moved.

Calendars can be created, renamed, recoloured and deleted (`calendar_create_calendar`,
`calendar_update_calendar`, `calendar_delete_calendar`), as reminder lists already could. Deleting
a calendar takes its events with it (and its reminders, on accounts that keep both in one
calendar) and goes through **Ask before deleting**, whose prompt names the account; the default
calendar for new events can't be deleted, and a name two accounts share must be given by id. Calendars and lists report their `color` as `#RRGGBB`, and take
one on create and update (a hex value or a name such as `blue` or `teal`).

Search results stay short: each event says how it repeats and, for an invitation, how you
replied. Pass `event_id` to `calendar_search_events` for one event in full: who is invited and
how each replied, its alerts, and whether it shows as busy. Pass `include_details` to get that
for every event. `calendar_update_event` changes alerts, availability, time zone and how an event
repeats; `reminders_update_reminder` changes how a reminder repeats.

Repeats can fall on chosen weekdays (`recurrence_days: ["mon", "wed", "fri"]`), on the nth
weekday of a month or year (`"2nd tuesday"`, `"last friday"`), on a position among weekdays
(days Monday to Friday with `recurrence_position: -1` is the last weekday of the month), or on
days of the month (`recurrence_month_days: [15, -1]`). Events take up to five alerts with
`alarms_minutes_before`; changing them keeps alerts at a fixed time or place.

### Prompts

Three ready-made requests, listed as slash commands in Claude Code
(`/mcp__macbridge__daily-agenda`) and in Claude Desktop's attachment menu. Each tells the model
which tools to call and how to lay out the answer; every argument is optional.

| Prompt | Arguments | What you get |
|---|---|---|
| `daily-agenda` | `date` (default today) | the day's events and reminders in time order, gaps and overlaps called out |
| `plan-my-week` | `start` (default today), `focus` | seven days of busy and free time, deadlines, and where things could fit |
| `review-overdue` | `list` (default every list) | overdue reminders by list, each with "do, reschedule or drop" |

Prompts only read until you answer. The changes they suggest go through the same Read-only and
Ask before deleting settings as any other call, and none of them deletes anything.

### Resources

Read-only views a client can attach as context: an @-mention in Claude Code
(`@macbridge:macbridge://agenda/today`), the attachment menu in Claude Desktop. Each is JSON
gathered from the read tools, so it gets the same access checks and shows in Recent Activity.

| URI | Contents |
|---|---|
| `macbridge://agenda/today` | today's events, reminders due today, and overdue reminders |
| `macbridge://agenda/week` | events and reminders due over the seven days starting today |
| `macbridge://reminders/overdue` | every overdue reminder, on every list |
| `macbridge://reminders/list/{list_id}` | one list's incomplete reminders; ids come from `reminders_list_lists` |

Listing resources reads nothing, so connecting a client never asks for Reminders access.

## Install

Requires **macOS 14 or later**.

> **No signed download is published yet.** Until the first release, [build from
> source](#build-from-source), then carry on from step 3. The pre-releases on GitHub are unsigned
> test builds.

1. **Download** `MacBridge-<version>.dmg` from the
   [latest release](https://github.com/todddube/macOSMCP/releases/latest).
2. **Open it and drag MacBridge onto Applications**, then open MacBridge from Applications. (If you
   open it from somewhere else, it offers to move itself.) A bridge icon appears in the menu bar;
   there's no Dock icon.
3. **Click the bridge icon, then Grant** next to Calendars and Reminders. Contacts is optional.
4. **Click Connect** next to Claude Desktop or Claude Code. For Claude Desktop, quit and reopen it
   afterwards.

That's it. Ask Claude something like *"what's on my calendar tomorrow?"* to try it. The dots under
the menu-bar icon turn green when a client is connected.

To remove MacBridge, click **Disconnect** next to each client in the panel, quit MacBridge from the
right-click menu, and drag it from Applications to the Trash.

### Build from source

```bash
git clone https://github.com/todddube/macOSMCP.git && cd macOSMCP
make install     # build, install to /Applications, launch
```

Needs Xcode 26 or later. Then **Grant** and **Connect** as above. [BUILDING.md](BUILDING.md) covers
the rest: tests, Xcode, signing so permissions survive rebuilds, and making a release.

## First run

MacBridge does nothing on its own — a client has to be told to run `macbridge mcp`. The menu-bar
panel states where you are:

```
  ● MacBridge                                34 tools
    Listening — 12 calls, 1 failed

  Activity                          65 calls in 15 min
    ▂ ▅ ▃   ▇ ▂ ▃ ▅ ▁ ▇ ▆ ▅ ▃ ▆             bars: calls by app
    ──────╱╲__╱──╲__╱──────                 line: changes made, ✕ failures
    ■ Calendars 35  ■ Reminders 24  ■ Contacts 6
    Search Events      ▇▇▇▇▇▇▇▇▇▇  18       the busiest tools
    Search Reminders   ▇▇▇▇▇▇▇     12
    Searched events            14 events   2:02 PM
    Updated several reminders  updated 6   2:01 PM

  ✎ Clients can
    Calendars            [ Read only | Read & write ]
    Reminders            [ Read only | Read & write ]
    Contacts             [ Read only | Read & write ]

  Clients                                 Check Again
    ● Claude Code                           Connected
    ● Claude Desktop                       Not set up
        [Connect Claude Desktop]       Manual Setup ▾

  Mac Access
    ✓ Calendars   ✓ Reminders
    ⊕ Contacts    optional                   [Grant…]

  [Settings…] [About]                          [Quit]
```

**Settings** (⌘, or **Settings…**) has three tabs: **Safety** (Read only or Read & write for each, Ask before deleting),
**General** (Open MacBridge at login, Show splash screen at launch) and **Diagnostics** (Open
Log, Copy Diagnostics, Restart Bridge, Relaunch App). Opening MacBridge from Finder also opens
Settings, so hiding the menu-bar icon never strands you.

When you open MacBridge yourself, a short splash shows its card and then flies the icon into the
menu bar, so it's clear where a menu-bar-only app went. It doesn't show when a client starts
MacBridge in the background, only fades with Reduce Motion on, and can be switched off in
Settings → General.

If another copy of MacBridge is the one your clients point at, a warning appears at the top with its
path — the failure that is otherwise invisible.

It reads both clients' config files and compares the command they name against this app's own
binary — so a config left over from a `DerivedData` build shows as **wrong path** rather than
looking fine and failing later. `macbridge doctor` prints the same information.

**Connect** does the setup for you. For Claude Desktop it adds MacBridge to
`claude_desktop_config.json`, keeping everything else in the file and its permissions. It saves the
original beside it as `claude_desktop_config.json.macbridge-backup` the first time, and the file as it
was just before each later change as `claude_desktop_config.json.macbridge-previous`. A file that is
already correct isn't touched. For Claude Code it runs
`claude mcp add --scope user`. **Manual setup** still copies the command or the JSON, for anyone
who would rather make the change themselves.

**Safety** controls what every connected client may do. Calendar, Reminders and Contacts each
have their own **Read only** or **Read & write** switch, in the panel and the menu-bar icon's
right-click menu as well as in Settings. The icon's corner badge is a 🔒 lock only when all three
are Read only. Switching one to Read only while a change to it is waiting for you refuses it
even if you then press Allow.

**Ask before deleting** (on by default, in Settings › Safety) shows an alert before any event,
reminder or list is deleted, and before a repeating event's repeat is changed, which removes the occurrences that no
longer fit. Nobody answering within a minute counts as Don't Allow.

## Logs and diagnostics

| Source | Where | Contains |
|---|---|---|
| **The app** | `~/Library/Logs/MacBridge/macbridge.log` | connects, disconnects, every tool call and failure. Capped at 512 KB, one generation kept. |
| The app, live | `log stream --predicate 'subsystem == "com.thedubes.macbridge"'` | the same via the unified log, with categories `bridge`, `tools`, `permissions`, `app`, `cli` |
| Claude Desktop | `~/Library/Logs/Claude/mcp-server-macbridge.log` | the shim's stderr plus full JSON-RPC traffic |
| Claude Code | `~/Library/Caches/claude-cli-nodejs/<project>/mcp-logs-macbridge/` | the same, per project |

Settings → Diagnostics has **Open Log** and **Copy Diagnostics** — the latter puts version, bundle path, socket,
permissions, client setup, connection counts and the last 30 log lines on the clipboard in one
block.

**Restart Bridge** rebinds the socket without quitting; connected clients reconnect on their next
call, so it is safe to use mid-conversation. **Relaunch App** restarts the process, which is what
picks up a permission change that EventKit will not show to already-running stores.

## Two copies, two sockets

Each `.app` listens on its own socket, named from a digest of its bundle path:

```
~/Library/Application Support/MacBridge/bridge-ab550ba7.sock   ← /Applications/MacBridge.app
~/Library/Application Support/MacBridge/bridge-8e71cfd3.sock   ← an Xcode DerivedData build
```

This is not tidiness. A DerivedData build and the copy in `/Applications` are, to macOS, **different
apps with different TCC identities**. When they shared one socket, whichever started first served
every client — so requests could land on a copy that had no Calendar or Reminders permission and
fail with "not yet requested", while the copy you had granted sat idle. Restarting appeared to fix
it because it shuffled which copy held the socket.

A shim derives the same socket name as the app in its own bundle, so it can only ever reach its own
copy, and the handshake also carries the bundle path as a second check. The panel warns when your
clients are configured for a different copy than the one running.

## Connect a client

**Claude Code**

```bash
claude mcp add --scope user macbridge -- /Applications/MacBridge.app/Contents/MacOS/macbridge mcp
```

**Claude Desktop** — in `~/Library/Application Support/Claude/claude_desktop_config.json`:

```json
{ "mcpServers": { "macbridge": {
    "command": "/Applications/MacBridge.app/Contents/MacOS/macbridge", "args": ["mcp"] } } }
```

**Cursor** (`~/.cursor/mcp.json`) and **Windsurf** (`~/.codeium/windsurf/mcp_config.json`) use
the same `mcpServers` block as Claude Desktop. **VS Code** (**MCP: Open User Configuration**):

```json
{ "servers": { "macbridge": { "type": "stdio",
    "command": "/Applications/MacBridge.app/Contents/MacOS/macbridge", "args": ["mcp"] } } }
```

Any other MCP client that runs a local stdio server works the same way: the command is
`/Applications/MacBridge.app/Contents/MacOS/macbridge` with the argument `mcp`.

For Claude Code and Claude Desktop you can instead click **Connect** in the menu-bar panel, which does this for you. This repo's `.mcp.json` already points at
that path, so Claude Code picks it up when you open the project here.

You do not need to start the app first: if a client spawns the shim while the app is closed, the
shim launches it and waits for the socket.

## One binary, two faces

`MacBridge.app/Contents/MacOS/macbridge` is **both** the menu-bar app and the CLI that MCP clients
spawn. Launched by LaunchServices there are no arguments, so the SwiftUI app runs; invoked as
`macbridge mcp` it connects to the running app over the socket and never touches AppKit or EventKit.

It has to be one binary rather than an app plus an embedded tool: macOS filesystems are
case-insensitive by default, so `Contents/MacOS/MacBridge` and `Contents/MacOS/macbridge` are the
same path, and copying the second destroys the first.

The socket protocol is deliberately **not** MCP. The shim already speaks MCP to the client, so the
app only has to answer *what tools exist* and *run this one*. That keeps the app a tool server —
the thing that owns TCC, the activity log and eventually consent — and keeps MCP version churn on
the shim side. Both ship in the same bundle, so they always update together.

## Command line

The app's binary is also a command-line tool:

```bash
M=/Applications/MacBridge.app/Contents/MacOS/macbridge
$M doctor             # permissions, bridge status, client setup, tool inventory
$M doctor --request   # the same, asking macOS for any permission not yet decided
$M tools              # list the tools
$M mcp                # what clients run: MCP over stdio, through the app
$M mcp --direct       # MCP with EventKit in this process, no app needed
$M --version
```

`mcp --direct` is a fallback for anyone who doesn't want the menu-bar app. It follows Read-only,
refuses deletes while Ask before deleting is on (it has nowhere to ask), and asks macOS for
permission itself. If that request can't show a prompt, the call gives up after a minute and says
to run `doctor --request` once.

`doctor` run from Terminal reports **Terminal's** permissions, not the app's: macOS attributes a
command-line tool's access to the app that launched it. The menu-bar panel shows what the app holds.

## Coming next

Planned, in no promised order:

- **A first signed, notarized release**, so installing needs no build.
- **Contacts cleanup.** Finding problems and duplicates works today. A backup, then merging and
  deleting one approved change at a time, and later batch fixes, come only once the safeguards in
  the [plan](docs/contacts-cleanup.md) are built.
- **Fuller contact editing:** middle names, prefixes, suffixes and web pages.
- **Connect for Cursor, Windsurf and VS Code.** One-click setup covers Claude Code and Claude
  Desktop today; other clients take the command from **Manual setup**
  ([#2](https://github.com/todddube/macOSMCP/issues/2)).
- **Location reminders** ("remind me when I get home").
- **Undo for deletes**, and batch changes to events.
- **Per-client consent**: allowing or blocking one client, or limiting clients to some calendars
  and lists.

## Not yet done

- **Deleting or merging contacts**, and writing notes. Do these in Contacts.
- **Saving a card that has, or has had, a note.** macOS refuses it.
- **Automatic updates.** **Check for Updates…** (right-click menu, or About) says whether a newer
  release is out and opens its page; installing it is still a download. MacBridge never checks on
  its own.
- **Inviting people.** Attendees can be read but not added: EventKit has no way to send
  invitations.

Things left to check by hand and what EventKit can't do are tracked in [ROADMAP.md](ROADMAP.md).

## Feedback

Found a bug or have an idea? [Open an issue](https://github.com/todddube/macOSMCP/issues/new/choose).
The app links there too, from the menu-bar icon's right-click menu (**Report an Issue…** and
**Request a Feature…**) and from **About MacBridge**.

## Acknowledgements

MacBridge builds on these open-source packages, compiled into the binary:

| Package | Author | License |
|---|---|---|
| [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk) | Model Context Protocol project | MIT / Apache-2.0 |
| [EventSource](https://github.com/mattt/eventsource) | Mattt | MIT |
| [SwiftLog](https://github.com/apple/swift-log) | Apple Inc. | Apache-2.0 |
| [Swift System](https://github.com/apple/swift-system) | Apple Inc. | Apache-2.0 |

Their full license texts are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), which also ships
inside the app. **About MacBridge** lists these credits, and its **Third-Party Licenses** button
opens that file. `macbridge --help` shows them too. Builds use
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (MIT), which is a build tool only and is not
shipped in the app.

MacBridge is an independent project. It is not affiliated with or endorsed by Apple or Anthropic.
Claude, Claude Code and Claude Desktop are trademarks of Anthropic, PBC. Mac, macOS, Calendar and
Reminders are trademarks of Apple Inc.

## License

Copyright © 2026 Todd Dube. Released under the [MIT License](LICENSE): free to use, copy, modify
and distribute, with no warranty. Every source file carries the copyright notice in its header.

## Version history

**0.13.0** · 2026-12-31 — Find contacts to tidy.
Two read-only tools, 34 in all: `contacts_find_issues` and `contacts_find_duplicates`. Search can be
limited to one account and says which accounts each result is in. Deleting and merging contacts are
still not possible, and are now held behind their own switch, off, for when they are.

**0.12.0** · 2026-12-26 — A Read only switch for each.
Calendar, Reminders and Contacts are each set to Read only or Read & write on their own, in the
panel, Settings and the icon's right-click menu. If you had Read-only on, all three stay on.

**0.11.1** · 2026-12-25 — Removing from a list works.
When macOS ignores the removal, MacBridge has the Contacts app do it. A change to a card with a note
is now refused before you are asked to approve it.

**0.11.0** · 2026-12-25 — The whole contact card.
Looking a contact up by id now returns notes, middle, phonetic and previous names, social and
messaging accounts, and which accounts it is kept in.

**0.10.0** · 2026-12-25 — Add and edit contacts.
Four new tools, 32 in all: `contacts_create_contact`, `contacts_update_contact`,
`contacts_add_to_group` and `contacts_remove_from_group`. Every change to an existing contact waits
for your approval in MacBridge, showing old and new values, even with Ask before deleting off.
Read-only refuses them all. There is no delete or merge, and notes are never touched.

**0.9.9** · 2026-12-25 — How many contacts you have.
`contacts_count` gives the number of people and companies, with linked cards counted once, and how
many cards each account holds. 28 tools in all.

**0.9.8** · 2026-12-25 — A graph instead of a bridge in the panel.
The panel's animated bridge is replaced by a graph of the last 15 minutes: a bar per minute stacked
by app (Calendar, Reminders, Contacts), a line over it for how many calls changed something, and a
red ✕ over any minute with a failure. Point at a minute to read its numbers. Below it are the
busiest tools and the latest calls, in the same colours. The bridge stays in the menu-bar icon, whose
animation now runs at 10 frames a second and only while a call is crossing.

**0.9.7** · 2026-12-25 — Contacts (read-only), a redesigned panel, bulk reminder changes.
MacBridge can now look people up in your Contacts: `contacts_search_contacts`,
`contacts_list_groups` and `contacts_list_birthdays`. Nothing can change a contact, notes are never
read, and the permission is optional, so leaving it out doesn't turn the icon to a warning.

The panel is rebuilt around the live bridge. Calendar, Reminders and Contacts each light up as
they're used, a chart shows the last 15 minutes of calls (blue reads, orange changes, red deletes and
failures), and recent activity reads "Searched events" rather than a tool name. Client setup and
connections are one list, permissions shrink to a line of ticks once granted, the access setting
names both modes, and buttons use Liquid Glass on macOS 26 and later.

In the menu bar, the access badge no longer covers the bridge's right tower, the red "needs
attention" disc no longer touches the client dots, and the strokes no longer darken where they cross.

Two more tools and several additions, 27 tools in all. `calendar_summarize_time` adds up how busy a
range is. `reminders_bulk_update` changes up to 100 reminders at once. Reminders take a `start` date
and several alerts before they're due; moving a reminder carries its early alerts along. Both
searches take `changed_after`, and detailed results include created and modified dates.

**0.9.6** · 2026-12-22 — A bolder menu-bar icon in Read & write.
The bridge is drawn 1.5× heavier while clients may make changes, so the orange no longer
disappears into a translucent bar. The pencil badge now matches the bridge's orange (the deeper
one on a light bar, for contrast), the client dots are slightly smaller so they don't outweigh
the bridge, and the red "needs attention" disc scales with the thicker deck. Read-only and the
panel look as before.

**0.9.5** · 2026-12-13 — See and switch what clients may do; calendars, conflicts and build numbers.
Renumbered: MacBridge now counts up to 1.0 from here. The 1.9.0 and 1.8.0 entries below were
internal versions and were never published.
The menu-bar icon now shows the access mode at a glance: an orange pencil badge while clients
can make changes, a lock in Read-only. Read-only can be switched from a new row at the top of
the panel and from the icon's right-click menu, not only from Settings, so the message a model
gets when it's refused ("turn off Read-only in the MacBridge menu-bar panel") is now true.
Turning on Read-only while a delete confirmation is up refuses that delete even if Allow is
pressed afterwards. `calendar_find_available_times` no longer counts invitations you declined
as busy time. VoiceOver reads the mode as part of the icon's label.

Every build carries a **build number** (the git commit count, so it rises with every commit),
**one date** (when it was built and installed) and its **commit**, shown the same way in the
panel header, About and the right-click menu, e.g. *Build 23 · Dec 13, 2026 at 6:40 PM ·
39f8520*, and in Copy Diagnostics and `macbridge --version`. `macbridge status` (and `make
status`) says whether the running app is that exact build, and `make install` runs it, so an
old copy left running can't pass for the new one. Every green push to main is tagged
`v<version>-build.<n>` and published as a GitHub **pre-release** with the zipped app (ad-hoc
signed, not notarized; the notarized DMG stays the real download).

Four new calendar tools, 22 in all. `calendar_check_conflicts` says whether a proposed time clashes
and with what. `calendar_create_calendar`, `calendar_update_calendar` and
`calendar_delete_calendar` manage calendars the way the list tools manage reminder lists; deleting
one asks first. Calendars and lists now show and accept a colour. `reminders_search_reminders`
finds what was completed in a date range (`completed_after`, `completed_before`), filters and sorts
by priority, and looks up a single `reminder_id` directly with its alerts.
`calendar_search_events` matches attendees and the organizer in `query` and pages with `offset`.

**1.9.0** (internal, unpublished) · 2026-11-25 — macOS 26/27 polish, safer confirmations, and richer tool metadata.
Requires macOS 14 or later. The delete confirmation now floats above whatever app you're in
without taking the keyboard, has no default button (Escape cancels), counts down to its
deadline, and closes by itself if the client that asked quits; while it waits, other tool calls keep working, and a second request queues behind it
with its own deadline. A new **Settings** window (⌘, or **Settings…**) with toolbar tabs holds
Safety, General and Diagnostics, and opens when you open MacBridge from Finder, so hiding the
menu-bar icon never strands you. A launch splash shows the app's card and flies its icon into
the menu bar; it is skipped when a client starts the app, respects Reduce Motion, and can be
turned off in Settings. The menu-bar icon follows the menu bar's colors, with a dot under it per
client: green when connected or ready, yellow when something needs a look (Calendar or Reminders
not granted, or the last call failed), red when calls can't work; the panel scrolls on small screens, uses no text
below 10 points, and shows Claude Desktop's two connections as one client with 2 sessions. Three MCP prompts (`daily-agenda`, `plan-my-week`, `review-overdue`) show up as slash
commands in Claude Code, and four resources (`macbridge://agenda/today`, `…/agenda/week`,
`…/reminders/overdue`, one per list) can be attached as context. Every tool has a readable title for client UIs; the three destructive tools tell
Claude Code to always ask; and the read tools publish an output schema. Client names are now
worked out by MacBridge from the process tree rather than taken on the client's word, and error
details that could contain titles no longer reach the log. `find_available_times` caps its range
like search does, and a non-text `due` is refused instead of clearing the date. The app icon is
redrawn as a bridge at dusk (an indigo-to-coral sky, a low sun behind the span, a current Mac
mini), as a layered Icon Composer icon that adapts to dark, tinted and clear appearances. About and
`macbridge --version` show the release date. The menu-bar animation is far lighter: one call used to keep the app at
about 44% CPU for 11 seconds, and now costs about a second (a call every 3 seconds averages
about 5%; idle is 0%), because the icon animates real calls only, at 10 fps, and the panel no
longer redraws while closed. The bridge keeps listening if it runs short of file descriptors,
accepts a burst of connections at once, and closes a connection that never sends its handshake.
Events and reminders can now be written with richer repeats (chosen weekdays, "2nd Tuesday",
"last weekday of the month", days of the month), and events with several alerts and their own
time zone.

**1.8.0** (internal, unpublished) — Open-source release, one-click setup, and safer edits.
Released under the MIT License, with a copyright notice in every source file. Added
`THIRD_PARTY_NOTICES.md` with the full license text of every package compiled into the binary,
and bundled it and `LICENSE` into the app. The About window now shows the license, credits for
each package with links, and a **Third-Party Licenses** button. The right-click menu and the
About window link to GitHub issue forms for bug reports and feature requests. `macbridge --help` ends with the
same credits.

A download for people who won't build from source: `make release` produces a signed, notarized and
stapled DMG, and `make publish` uploads it as a draft GitHub release. The panel's **Connect** button
sets up Claude Desktop (merging its config file, with a backup) or Claude Code (`claude mcp add
--scope user`) in one click. The Claude Code command the app suggested used to lack
`--scope user`, so it registered MacBridge for one folder only. A copy launched from Downloads or
the disk image offers to move itself to Applications. The README starts with a four-step install.

The menu-bar bridge is now drawn live, with coloured cars, and the status dots say more by how
they move: green breathes while connected and flashes quickly while traffic is crossing, and stays
steady while a client is closed or not yet set up. Yellow or red flashes brightly with a glow only
for a real problem with Claude Code or Claude Desktop. The template menu-bar image assets are gone.

Removed the Apple Events entitlement and usage string, which were held in reserve for Mail and
Messages support that is no longer planned. MacBridge now asks for Calendar and Reminders access and
nothing else. Removed a calendar filter that matched "Scheduled Reminders" by its English title.
EventKit never returns that virtual calendar, so the filter did nothing, and it would have failed
on a non-English Mac anyway.

An **Open MacBridge at login** checkbox at the bottom of the panel registers the app as a login
item (`SMAppService`), so the bridge is ready after a restart. It reads its state back from macOS,
so turning it off in System Settings → Login Items unticks it too, and it's offered only for a copy
in Applications. The Xcode project is now checked in, with ad-hoc signing by default, so a fresh
clone builds in Xcode with no xcodegen and no certificate; `make signing` writes the local override.

Fixed **Grant** appearing to do nothing. After the prompt is allowed, EventKit in the running app
could keep reporting "not yet requested" though macOS had recorded the grant, so the panel kept its
Grant button and tool calls failed until a relaunch. The panel now trusts the request's own answer,
and each tool call asks again on its own store while EventKit still lags. The panel also re-reads
permissions each time it opens. `make signing` warns when the signing
identity changes, since macOS then asks for Calendar and Reminders again.

Edits to a repeating event now reach the occurrence you meant. Every occurrence shares one id, so
"cancel next Tuesday's standup" used to act on the series' first occurrence instead. Search now
returns an `occurrence_date` with each occurrence, the update, reschedule and cancel tools take it,
and a new `span: all_events` changes the whole series. A write to a repeating event without one is
refused rather than guessed. An occurrence moved on its own can still be found afterwards.

A write is no longer sent twice when the connection drops mid-call: if the app may already have
saved it, the model is told to check before retrying, instead of the shim resending it and making a
duplicate. Misspelt argument names are refused with a suggestion (`due_date` → `due`) instead of
being ignored, which had created undated reminders that reported success. Dates accept the shapes
models actually write (`T14:00`, `2026-10-18 9:00`, fractional seconds) and `+2h`, `+30min` and
`+1mo`; `+1m` is refused as ambiguous. A timed `start_date` in a calendar search is kept rather
than rounded to midnight, free-time search no longer offers slots that have already passed, and
output follows the Mac's time zone after travel. Moving a reminder's due date replaces only the
alarm at the old time, keeping location alarms and extra alerts.

**Connect** no longer loosens a private config file's permissions, keeps flags you added after
`mcp` (such as `--direct`), leaves alone other MacBridge entries you set up with flags of their
own, skips the write when the file is already correct, and saves the file as it was before each
change as `.macbridge-previous`. Event and reminder titles no longer go into the log file or the
unified log, failures are logged without the values involved, the log is readable by you only, and
**Copy Diagnostics** blanks titles left in logs by older versions. **Grant** no longer leaves a Dock
icon when pressed for both permissions at once, the panel stops claiming access after a
`tccutil reset`, a permission managed by your organization says so instead of offering Grant, and
write-only Calendar access can be upgraded from the panel. A not-found error now points at the tool
that finds the thing that's missing, a URL that isn't one is refused instead of dropped, switching
an event between all-day and timed no longer leaves odd times, and the default search window is
seven days, not eight. `macbridge --version` prints the version; an unknown `--flag` is an error
rather than a second copy of the app.

A **Safety** section in the panel. **Read-only** lets clients read your calendars and reminders but
refuses every change, telling the model why. **Ask before deleting**, on by default, holds a delete
or cancel until you allow it, in an alert that names the client and exactly what would go — the
event and which occurrences, the reminder, or the list and how many reminders are on it. Don't
Allow is the default button, and the alert declines by itself after a minute so a client is never
left waiting. `macbridge mcp --direct` follows Read-only too and, with no app to ask, refuses
deletes while Ask before deleting is on.

**Disconnect** next to a connected client removes MacBridge from its settings, the reverse of
Connect. `macbridge mcp` now answers the client at once and connects to the app in the background,
so a cold start (launching MacBridge first) no longer delays the client's startup, and an app that
can't be reached is reported on the first tool call instead of the server failing outright.
**Restart Bridge** now really ends open connections; before, a stuck one survived it. A call the
app doesn't answer within two minutes reports that plainly rather than as `errno 35`, and a shim
talking to an older running copy of the app says so in the client's log. The app refuses bridge
connections from other users and keeps its socket folder private on every start. A failed call in
**Recent Activity** shows why, with the whole message on hover.

Events in more detail. Search results say how an event repeats and how you replied to an
invitation; `event_id` returns one event in full, with attendees and their replies, alerts and
availability. Event updates can change alerts, availability (busy, free, tentative or away) and
how the event repeats, from one occurrence on or for the whole series; reminder updates can
change how a reminder repeats. A repeat change that would remove occurrences asks first, like a
delete, and changing a repeat keeps its days, so a Monday, Wednesday and Friday meeting stays one.
A requested alert no longer comes with Calendar's default alert as well, a repeat that ends on a
date now includes that date, and a repeating reminder without a due date is refused with the
reason rather than failing to save. Free-time search ignores birthdays and all-day events on
subscribed calendars, so a public holiday no longer blocks the whole day.

**Check for Updates…**, in the right-click menu and the About window, asks GitHub for the newest
release and offers its page; nothing is checked unless you ask. A permission request that macOS
never answers, as when `macbridge mcp --direct` can't show its prompt, now gives up after a minute
with a message saying what to do, instead of leaving the client waiting forever. VoiceOver reads
the panel's section titles as headings and its status dots and failed calls in words, not by
colour alone. CI builds and tests every push on GitHub, the MCP Swift SDK is pinned to 0.12.x so an
update can't change its API unannounced, and [BUILDING.md](BUILDING.md) collects everything
needed to build, test and release MacBridge yourself.

**0.7.0** — About window, right-click menu, client status dots, and traffic in the menu bar.
Two dots under the bridge glyph show Claude Code (left) and Claude Desktop (right):
green means connected and working, yellow means something needs a look (set up but not
connected, not set up, one permission missing, or the last call failed), and red means
calls can't succeed (the bridge is down, no permissions, or the config points at
another copy). The dots pulse slowly unless Reduce Motion is on. Hover over them, or
open the panel, to see the reason.

Right-click (or Control-click) the icon for a menu with each client's status, About,
diagnostics, restart and quit. The About window covers what MacBridge is for, the
author, and links to the GitHub profile and this repository. Tool calls now animate as
traffic across the bridge in the menu bar and the panel, and the separate activity
window from 0.6.0 is gone.

**0.6.0** — Calendar permissions, and an activity window.
Calendar access could never be granted: clicking Grant did nothing, with no prompt, no
error and nothing in the logs. `tccd` gave the reason — under the hardened runtime,
`kTCCServiceCalendar` requires the `com.apple.security.personal-information.calendars`
entitlement, which had been omitted on the incorrect assumption that it was sandbox-only.
Without it TCC sets `promptPolicy = 0`, meaning it will never prompt. Reminders was
unaffected only because it had been granted before the hardened runtime was enabled.

Recent Activity moved out of the menu-bar panel into a floating window that dismisses on
focus loss, with filters for failures and connections. Calls now carry a result summary
and a duration, writes and destructive calls are marked, and repeats collapse. Debug
builds use their own bundle identifier, so DerivedData copies can no longer collide with
the installed app in Launch Services or TCC.

**0.5.0** — Icons.
An app icon (Mac mini beneath a suspension bridge, full colour) and a matching menu-bar template
glyph with a broken-span alert variant, both generated by `Tools/generate-icons.swift`. Replaces the
SF Symbol in the menu bar and the generic placeholder in Finder.

**0.4.0** — Signing, entitlements, and fixes found by reading the logs.
Deleted the archived Python implementation. Added a file header to every Swift source.
`App/MacBridge.entitlements` had been generated empty by xcodegen and shipped that way, so the app
carried no entitlements at all. Declared them in `project.yml` (sandbox off, Apple Events on), added
`NSAppleEventsUsageDescription` — without which macOS denies the request with no prompt — stripped
`get-task-allow` from Release builds, and added `make notarize` with its prerequisites checked up
front. Deleted the archived `uv.lock`, the sole source of a dozen Dependabot alerts, and began
tracking `Package.resolved` so the dependency graph covers the Swift packages the app actually links.

The Claude Desktop log then showed `Server disconnected` after every install: `make stop`'s `pkill`
pattern was unanchored, so it matched `…/macbridge mcp` and killed every connected client's shim, not
just the app. Anchored it. Also made the reconnect wait properly for the app to relaunch instead of
making one attempt after 750ms, swept stale socket files that a killed instance leaves behind
(including the orphaned pre-per-bundle `bridge.sock`), and fixed client identification: the server
can only see the socket's peer — which is our own shim — so the shim now reports the client's
executable, and versioned interpreters like `python3.13` are walked past rather than reported as the
client.

**0.3.0** — Diagnosis and recovery.
Two copies of the app shared one socket path, and because a DerivedData build and `/Applications`
have different TCC identities, whichever grabbed the socket first served every client — including
when it held no permissions. Sockets are now derived per bundle. Added logging to
`~/Library/Logs/MacBridge/` and `os_log`, Restart Bridge and Relaunch App, Open Log and Copy
Diagnostics, shim reconnection so a restart no longer strands clients, a warning when the running
copy is not the configured one, process-tree client naming, and signing via a generated
`Signing.xcconfig` so permission grants survive rebuilds.

**0.2.0** — The app.
Menu-bar app owning EventKit and the bridge, with the CLI reduced to a shim. One binary serves as
both, because a case-insensitive filesystem cannot hold `MacBridge` and `macbridge` in the same
directory. Added the Xcode project generated from `project.yml`, a native test target for ⌘U, and
client-setup detection.

**0.1.0** — The tools.
18 MCP tools over Calendar and Reminders through EventKit, replacing a Python `fastmcp` server whose
Reminders support was read-only. Consolidated five narrow read tools per domain into one
parameterised search.
