# Panel stage 2: people

Date: 2026-12-30. Status: approved by the owner on 2026-12-30.
Built the same day after the [plan](../plans/2026-12-30-panel-stage-2-people.md)
(platform 1.29.0, panel 0.3.0), on a dev server. See
[What differs](#what-differs-from-this-design).
Part of [the panel's design](2026-12-30-panel-design.md); its rules apply here
too.

## Why

Giving someone access today takes SSH, root and three commands. After this
stage it is one form. It is also the first time the panel can change
anything, so it builds the safe way to do that, which stages 3 and 4 reuse.

## What you can do

For the server chosen at the top. Dev and prod have different accounts.

- See people, search them, and see each one's roles in every app.
- Add someone: name, email, roles. They get an email to set a password.
- Send that email again.
- Give and take roles.
- Remove someone.
- See whether anyone can sign up by themselves, and switch it.
- See the history: who changed what, on which server, and when.

```text
┌──────────────────────────────────────────────────────────────────────┐
│ ◉ QualiSoft    Map  People  History     [ prod ● ] [ dev ● ]  alice ▾│
├──────────────────────────────────────────────────────────────────────┤
│ People on prod     [ search…          ]              [ Add a person ]│
│ Team 7   ·   Signed up through apps 120                              │
│                                                                      │
│ Alice Example   alice@qualisoft.example   Zitadel admin              │
│ Jane Doe        jane@qualisoft.example    n8n, Billing (admin)       │
│ Tom Example     tom@qualisoft.example     ▲ email not confirmed yet  │
└──────────────────────────────────────────────────────────────────────┘

┌ Jane Doe ─────────────────────── ✕ ┐
│ jane@qualisoft.example    on prod  │
│                                    │
│ Billing       [✓] access [✓] admin │
│ n8n           [✓] access [ ] admin │
│ Uptime Kuma   [ ] access [ ] admin │
│                                    │
│ New roles count from their next    │
│ sign-in.                           │
│                                    │
│ Remove from prod…                  │
└────────────────────────────────────┘
```

**Team** is everyone in the platform's own Zitadel organization. People in an
app's own organization (`zitadel_org`) are that app's customers. They get
their own tab, so thousands of them don't bury the team.

## Not in this stage

- Machine users: creating one writes a secret to git (stage 4).
- Setting passwords, changing names or emails, making Zitadel admins. The
  page links to the Zitadel Console.
- Removing an app's customers. The app holds their data and must do it.
- Creating new roles. The app's catalog entry defines them.
- Copying people between servers.

## How a change travels

```text
 page → panel → (agent asks "anything for me?") → agent → panel api → Zitadel
                                                      result comes back ←
```

The agent keeps one request open to each panel it joined and gets the next
operation as the answer. The server still opens no port.

**Approaches considered**

1. **Through the agent (chosen).** Works the same for every server, and the
   server itself has the last word.
2. **The panel calls each server's Zitadel directly.** Faster, but the panel
   would hold an all-powerful key for every server, prod included.
3. **Link to the Zitadel Console only.** Nothing to build, but it is the hard
   part people struggle with today.

A change takes a few seconds: each command measured 1 to 3.5 seconds on real
servers, because every call to Zitadel starts a small container. The page
shows it as working, and as done only after the server says so.

### Operations

`quarantine panel api` gets these, calling the same functions as the CLI:

| Operation | Changes |
|---|---|
| list people with their roles, by page and search | nothing |
| list apps with the roles they have | nothing |
| read sign-up | nothing |
| add a person and send the email | yes |
| send the email again | yes |
| give or take one role | yes |
| remove a person | yes |
| switch sign-up | yes |

- Each has an id and a deadline. The server remembers finished ids for a day,
  so a repeat returns the first answer. It ignores one that arrives late.
- One change at a time per server.
- If a change is cut off, its result is unknown. The page says "not
  confirmed" and reads the person again. It never guesses.
- A person is named by Zitadel id and email. If the two no longer match, the
  server refuses, so an old page can't change the wrong account.
- The list must hold more than 1,000 people. `quarantine user list` stops
  there with a warning today.

## Safety

These are checked **on the server**, whatever the panel asks:

1. **Off by default.** A server allows this only after
   `quarantine panel access people` was run on it. `people` is a new level
   between `view` and `manage`. Without it, `manage` would let stage 3 in too
   as soon as the server is upgraded. The level counts for every panel the
   server joined.
2. **`panel:admin` cannot be given or taken here.** Use the CLI. Someone who
   breaks into the panel then can't make themselves a lasting admin of it.
3. **Zitadel admins cannot be removed or re-invited here.** The CLI's
   `user remove` has no such check today: it would delete the last admin and
   lock everyone out.
4. **Someone with `panel:admin` cannot be removed here.** This covers
   removing yourself, or the last panel admin.

And in the panel:

5. **The role is checked again before each change.** The panel reads it from
   the login today, which can be up to 12 hours old. That is fine for looking,
   not for changing. If Zitadel can't confirm the role, the change is refused.
6. **Removing someone, and opening sign-up on prod,** need the email or `prod`
   typed. Removing can't be undone, and the page says so.
7. **Codes never reach the browser.** When the server can't send email, the
   CLI prints an invite code. The panel instead says "added, but no email
   went out" and shows the command to run.

**What remains:** someone who takes over the panel can, on a server at
`people`, add accounts and give them any role except `panel:admin`, such as
the VPN's or the file storage's admin role. That is what managing people
means. It is the reason for the switch in rule 1, and for the second log
below.

### History

The panel records who, what, which server, when and the result, refusals
included. The server writes its own line to the system log, so a broken-into
panel can't hide what it did. In that line the admin's name is what the panel
claimed; the server can't check it.

People's names and emails are personal data. The panel asks for the list when
the page opens and does not store it. The history keeps the email of the
person changed, for 12 months.

## Cases the page must get right

- **Sign-up has three answers, not two.** The switch sets the default for the
  whole Zitadel. An organization with its own login policy ignores it. The
  page then shows what really applies and links to the Console, with no
  switch.
- **An app that lets in anyone with an account** (`zitadel_role_check:
  false`) says so, so nobody thinks a missing role keeps people out.
- **An app with its own access list** also needs a place on that list. A new
  optional catalog text, `access_note`, is shown next to the app's roles and
  when removing someone.
- **Two accounts with one email** are both shown, without actions, with the
  explanation the CLI gives.
- **A server at `view`** shows people, without buttons, and the command that
  allows changes.
- **A server that can't be reached** shows no list rather than an old one.
- **An older core** has none of these operations. The page says which release
  is needed.

## What gets built

| Where | What |
|---|---|
| core | the operations, the `people` level, rules 1 to 4, ids and deadlines, the server's log line, `access_note`, docs |
| panel | People and History pages, the queue of operations, rules 5 to 7 |
| agent | waiting for operations next to sending status; a slow change must not delay the status |

Order: core first, then the panel, both on dev. Prod comes later, with the
owner's OK, and stays at `view` until the owner runs the command there.

## Done when

- on dev, someone is added, gets the email, signs in, is given a role, opens
  the app, loses the role and is removed, all from the page;
- the same change sent twice happens once;
- a server at `view` refuses every change, also when asked directly;
- the server refuses rules 2 to 4, also when asked directly;
- someone whose `panel:admin` was just taken away can't change anything;
- the map still updates every 10 seconds while a change runs;
- no code, password or token is in the browser, the panel's database or a log.

## Checked while planning

The four open questions are answered in the plan: one request reads
everyone's roles, Zitadel confirms a role live, the email can be sent again
until the person has a password, and the open request lasts 25 seconds.

## What differs from this design

- The page asks for people with a POST. The search holds names and emails,
  and addresses end up in logs.
- A change that breaks off is always "can't tell", also when Zitadel was
  probably never reached. The server can't know which of the two it was.
- The journal has two lines per change: when it starts and how it ended.
- After a change, someone who can't be read again shows no roles, instead of
  the old ones.

Still to be tried by a signed-in person: the first and fifth points of "Done
when".

## Calls made while writing (the owner can overrule any)

- A new level `people`, instead of using `manage` now.
- Making another panel admin stays in the CLI.
- An app's customers can be seen and given roles, but not removed.
- History is kept for 12 months.
- "Pause" for an account, which can be undone, is left out. The CLI doesn't
  have it either. It could come later as the gentler choice next to removing.
