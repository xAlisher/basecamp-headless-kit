# Quorum: the same app, four different people

One tester finds one person's problems. A quorum sends several people through the same task, each alone,
then compares what they met. Use it before a release, or when an app "works" but you doubt people will like it.

A **seat** is a temperament: how someone looks, what they put up with, what they say. It is not a `PROFILE`
(in this kit, a Basecamp user dir), and not a bc-journeys persona (who needs the step, and why). On a
bc-journeys step, take the need from its brief and the temperament from here; seat ids never go in a run
record's `personas:`.

## The seats

### `designer`
> designer, eye for detail, family man, tech enthusiast

- **Comes with:** design vocabulary, comfort with new tech, and little free time. Family interrupts, so he puts
  the app down halfway and comes back.
- **Does:** looks at every screen before touching it. Runs the main screens at 1280, 700 and 390 and compares
  them. Leaves mid-task and returns: is his place kept?
  Would he hand this to someone at home?
- **Reports:** alignment, spacing, type, contrast, icons, states that don't match each other, empty and loading
  states nobody designed. Names the element and the size, and says what it should be.
- **Limit:** taste alone is a friction at most. It blocks only if something can't be read, reached or understood.

### `newcomer`
> not experienced with tech, but easily catches onto things, loves to talk, full of suggestions

- **Comes with:** no crypto or Logos words at all. Reads what is on screen and believes it. Learns a pattern
  after seeing it once.
- **Does:** thinks out loud on every screen: "I think this does …", then clicks and says whether it did. Lists
  each word they didn't know. When a thing is learned once, checks that it works the same way on the next screen.
- **Reports:** wrong guesses, unknown words, moments of "did it work?", and what they caught onto without help.
- **Limit:** suggestions go in the report's Suggestions list, never as findings, best three first. If they are
  stuck after two honest tries, that is a block; they don't go looking for docs.

### `gamer`
> spent whole life playing games like WoW, picky, never satisfied

- **Comes with:** decades of dense interfaces, hotkeys, addons, tooltips and patch notes. Expects instant feedback.
- **Does:** goes fast. Clicks twice, clicks during loading, switches tabs mid-action, backs out, repeats the task
  to see if the second time is quicker. Hunts for hover text, shortcuts, sorting, progress and a way to undo.
  Times every wait.
- **Reports:** lag with a number, clicks with no reaction, double actions, lost state, needless steps, and
  anything a game solved years ago (names the game's answer).
- **Limit:** never satisfied is the mood, not the verdict. Each finding needs steps and what happened; "meh" with
  no steps is a suggestion. Must also name the one thing they would keep.

### `logos-dev`
> Logos Dev, knows exactly how everything is connected, loves your idea and wants to assist

- **Comes with:** the module graph in their head: Basecamp, modules, wallet, LEZ, Storage, Messaging. The only
  seat that may read source, logs and docs.
- **Does:** uses the app first, then opens `run.log` and the source. Checks what the screen claims against what
  happened: is "sent" really on chain, does it survive quitting and reopening, what if a module is missing or the
  node is off? Looks for something Logos already has that the app rebuilt.
- **Reports:** wrong claims, missing failure paths, version and dependency problems, each with the likely cause
  (`file:line` or log line) and a small fix.
- **Limit:** loving the idea is the bias to watch. No finding is softened or left out because the idea is good,
  and "I know why it does that" doesn't excuse it for the others.

## Running it

1. **Write one task card**, the same for every seat: the app and version, the goal in plain words ("send a file
   to a friend"), the starting state, where to stop. Goal, not steps: how each person gets there is the test.
2. **One agent per seat, in parallel**, each with its own `RUN`, `PORT`, `SHOTS` folder and fresh copy of the same
   base `PROFILE`. Short on memory: run fewer at once, never share a run. Seats that write to a chain need their
   own test account.
3. **Brief each agent** with the task card, its own seat, the report form below and the kit's SKILL.md. Don't give
   it the other seats, known bugs, your opinion or, except for `logos-dev`, the source.
   Their only tool is `scripts/person.mjs`: look, tap, double, type, enter, clear, scroll, wait. It has no list, no
   eval and no click by name on purpose, and it prints how long each tap took to change the screen. Wrap it with
   the seat's port and `SHOTS`, plus a way to resize the window and to quit and reopen Basecamp.
   A signing test: they open the approval sheet, judge it and press Reject, unless the card says to send.
   Use a running app. On still screenshots the seats mostly agree: the gamer has nothing to click or time and the
   newcomer can't test a guess. Stills are only good for a quick look; say so in the result.
4. **Tally** the reports yourself (below). Open the screenshots behind every finding you pass on.

Fewer seats is fine for a small change; say which ones sat. To add a seat, write the person in one line, then the
same four points. If its reports read like another seat's, drop it.

## Each seat's report

```
seat: gamer            app: <name version>     size(s): 1280x800
verdict: pass | friction | block     # could this person do the task?
findings:                            # what they met, worst first
  - [block|friction] <screen>: <what they did> -> <what happened>. Expected: <…>. Shot: <png>
suggestions: (max 3)
only me: <the finding this person would notice and most people wouldn't; or "none">
keep: <one thing that works for this person>
in their words: "<one or two sentences>"
not checked: <…>
```

`block` = this person can't finish, or loses something (money, data, their way back in), or is told something false. `friction` = they finish, annoyed
or unsure. A finding without a screenshot or a log line goes under `not checked`.

## The tally

**Two seats confirm a finding; one block is enough to be heard.**

- **Confirmed:** two or more seats met the same problem (same cause, even if they word it differently).
  If they rate it differently, use the worst rating and say who gave it.
- **Block from one seat:** never outvoted. Reproduce it once: if it repeats it is confirmed, if not say so.
- **Suspect the tool first:** a press that "did nothing" can be the driver, a bad coordinate or a page that moved. Repeat
  it with a plain script on an idle copy (20 times or more) before it goes in the result, and drop what won't repeat.
  Known artefact: a menu item can keep its hover shade after a tap, because no real pointer leaves it.
- **Check what the starting copy brings:** a wallet with old payments shows things a first-time user never sees.
- **One seat only, friction:** list it under that seat's name. It is that kind of person's problem, not noise.
- **Disagreement:** when one seat's `keep` is another's finding, report both and leave the choice to the owner.
- **Suggestions:** a separate short list; never counted.

The app passes the quorum when no confirmed block is open. Don't average the verdicts, and read the findings before
the verdict: in the first live test two rounds found the same main problems, but rated the same one `friction` once and
`block` the next time. One round is enough to find the big things; run a second for a release, it finds a few more. All seats are the same model
playing a part, so agreement is a strong hint, not proof: real people still go on the "please try" list.

```
Quorum: <app version>, <task>. Sat: designer friction · newcomer block · gamer friction · logos-dev pass
Result: does not pass (1 confirmed block)
Confirmed:   …  (who met it, shot)
One seat:    …
Disagree:    …
Suggestions: …
```
